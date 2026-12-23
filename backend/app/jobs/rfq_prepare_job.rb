# Prepares the RFQs already read from JDSN, end to end, without anyone pressing a button (SOP Parts D to F):
#
# 0. Part Category (tracker) for every open RFQ without one, from the descriptions (Rfqs::PartCategory).
# 1. SASH PN for every part (Rfqs::SashNumbers; a part no commodity letter fits gets none: it goes to Sajal, SOP Part E).
# 2. Deere shop photo, link and description of the parts not looked up yet (Rfqs::ShopLookup).
# 3. (Online prices: looked up by the RFQ sync through its VPN, RfqSyncJob#prices.)
# 4. Every PDF drawing of a part with a SASH PN, not sanitised yet, is sanitised and given the SOP's automatic checks
#    (Rfqs::SanitiseDrawing): it is ready for the RFQ pack straight away (no approval step).
#
# Run after the standards download (RfqStandardsJob), which runs after the RFQ sync (RfqSyncJob), so the requirement
# notes are there when the drawings are sanitised. Only Deere's public shop is opened (no JDSN sign-in, no lock).
# `rfq_ids`: only those RFQs; nil: every open RFQ read from JDSN.
class RfqPrepareJob < ApplicationJob
  queue_as :default
  sidekiq_options retry: false

  def perform(rfq_ids = nil)
    # Not an archived RFQ (past its due date, every part decided): nothing more to prepare for it.
    rfqs = Rfq.open.not_archived.where.not(details_synced_at: nil).where("details_error IS NULL OR details_error NOT LIKE ?", "#{Rfqs::DueDates::NO_QUOTE}%")
    rfqs = rfqs.where(id: rfq_ids) if rfq_ids
    lines = RfqLine.listed.where(rfq_id: rfqs.select(:id)).order(:rfq_id, :quote_number).to_a
    log("#{rfqs.count} RFQs, #{lines.size} parts")

    # The tracker's Part Category of every open RFQ without one (a person's own is kept).
    step("part category") { Rfqs::PartCategory.fill!(Rfq.open) }
    Rfqs::SashNumbers.call(lines)
    step("shop lookup") { Rfqs::ShopLookup.call(lines.select { |l| l.reload.shop_checked_at.nil? }) }
    # The online price is looked up by the RFQ sync, through its VPN (RfqSyncJob#prices): the Deere shop blocks this
    # server's own address.

    drawings = RfqDrawing.joins(:rfq_line).where(rfq_lines: { id: lines.map(&:id) }).where(sanitise_status: "none").where.not(rfq_lines: { sash_pn: nil })
    counts = Hash.new(0)
    drawings.find_each do |drawing|
      Rfqs::SanitiseDrawing.call(drawing, by: nil)
      counts[drawing.sanitise_status] += 1
    rescue Rfqs::SanitiseDrawing::Error, StandardError => e
      counts["skipped"] += 1
      log("drawing #{drawing.id} (#{drawing.filename}): #{e.message.lines.first&.strip}")
    end
    log("drawings: #{counts.inspect}")
  end

  private

  # A step that fails (the shop is down …) is logged and the rest still runs.
  def step(name)
    yield
  rescue StandardError => e
    log("#{name} failed: #{e.class}: #{e.message.lines.first&.strip}")
  end

  def log(message)
    Rails.logger.info("[rfq_prepare] #{message}")
    puts "[rfq_prepare] #{message}"
  end
end
