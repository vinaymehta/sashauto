# The online price of an RFQ's parts from the Deere shop (Rfqs::ShopPrice), for its working sheet (SOP Part D). Only by
# hand: "Look up prices" on the working sheet (`all`: re-price every part, else only parts without a price yet). A headless
# browser sets the SOP dealer (zip 60191, first dealer) and reads each part's price; a public page, no Deere sign-in.
# Through the RFQ sync's VPN (the Deere shop blocks this server's own address), so one Deere run at a time (PortalSync
# lock): while another runs it waits and tries again, up to LOCK_RETRIES times. Not retried on failure: a retry would
# only load the shop again.
class RfqShopPriceJob < ApplicationJob
  queue_as :default
  sidekiq_options retry: false

  LOCK_RETRIES = 10
  LOCK_WAIT = 3.minutes

  # The parts of the open, not archived RFQs read from JDSN that have no online price yet, soonest due first (the run
  # with no RFQ: RFQs page, Actions, Look up online prices).
  def self.unpriced_lines
    RfqLine.listed.joins(:rfq).where(rfqs: { open: true, archived_at: nil }).where.not(rfqs: { details_synced_at: nil })
           .where(online_price: nil).order(Arel.sql("rfqs.due_date ASC NULLS LAST"), :quote_number)
  end

  # `rfq_id` nil: every part of every open RFQ that has no price yet (soonest due first, .unpriced_lines).
  def perform(rfq_id, all = false, attempt = 0)
    rfq = rfq_id && (Rfq.find_by(id: rfq_id) or return)
    token = SecureRandom.hex(8)
    unless PortalSync.lock(token)
      if attempt < LOCK_RETRIES
        self.class.set(wait: LOCK_WAIT).perform_later(rfq_id, all, attempt + 1)
      else
        Rails.logger.warn("[rfq_shop_price] #{rfq ? "RFQ #{rfq.rfq_number}" : "open RFQs"}: another Deere run kept going; prices not looked up")
      end
      return
    end

    # A run over every open RFQ takes hours (about a minute a part): the lock is renewed while it goes, and the JDSN
    # sign-in is kept alive (the keep-alive cron skips while this run holds the lock; idle for hours, Deere signs it out).
    keeper = Thread.new do
      loop do
        sleep 10.minutes
        PortalSync.refresh(token)
        Rails.application.executor.wrap { JdsnKeepAliveJob.refresh_if_due }
      end
    end
    begin
      VpnSplitRouter.with_vpn(config: RfqSyncJob::VPN_CONFIG) do
        lines = rfq ? rfq.lines.listed.order(:quote_number).to_a : self.class.unpriced_lines.to_a
        counts = Rfqs::ShopPrice.call(lines, all: all)
        Rails.logger.info("[rfq_shop_price] #{rfq ? "RFQ #{rfq.rfq_number}" : "open RFQs"}: #{counts.inspect}")
      end
    ensure
      keeper.kill
      PortalSync.unlock(token)
    end
  end
end
