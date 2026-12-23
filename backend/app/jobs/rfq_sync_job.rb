# The RFQ sync, in one Deere sign-in (JdsnRfqPortal):
#
# 1. Part A: the RFQ dump of SASH India and SASH Inc into the RFQ list (Rfqs::DumpImport): new RFQs, RFQs no longer
#    listed; then each RFQ's quote due date from the By Part list (Rfqs::DueDates), the dump having none. Left out when only some RFQs were asked for (`only`).
# 2. Part B: the quote lines and drawings of the RFQs that need them (Rfqs::DetailsImport), all of them, within
#    DETAILS_BUDGET of time: first the RFQs with a queued "no drawing" comment to post, then open RFQs not read
#    yet (SOP: "Do this only for all open RFQs in the dump"). An RFQ already read is read again only when an RFQ user
#    asks (Read again from JDSN, `only`). With `only`: those RFQs (and any with a comment to post).
#
# Run by hand for now: Sync from JDSN on the RFQs page, Get details / Read again from JDSN on an RFQ (`only`), and
# a "no drawing" comment an RFQ user confirmed (Request drawing: never queued by the sync itself). No schedule of its own; with RFQ_IN_DAILY_SYNC=true (.env) it also runs
# right after the 08:00 order sync (SecurePortalSyncJob), on the session that sync just signed in with. One Deere
# sign-in at a time: it takes the order sync's lock (PortalSync); a run that finds it taken fails with a message to try
# again (a queued comment then waits for the next run). When Deere asks for the SMS OTP, the RFQs page and the John
# Deere sync popup show the OTP box (OtpHandoff). The Deere shop photos and links are not looked up here: only by
# "Look up images and links" on a working sheet (RfqShopLookupJob).
class RfqSyncJob < ApplicationJob
  # Not retried: each retry would sign in to Deere again (and could send another SMS). The next run tries again.
  sidekiq_options retry: false

  DETAILS_BUDGET = 2.hours

  # `only`: ids of the RFQs to read (no dumps).
  def perform(trigger = "schedule", user_id = nil, only = nil)
    by = user_id && User.find_by(id: user_id)&.name
    token = SecureRandom.hex(8)
    unless PortalSync.lock(token)
      RfqSync.write(trigger: trigger, by: by, state: "failed", finished_at: Time.current, results: [], details: [],
                    error: "Another Deere sync was running. Try again in a few minutes.")
      return
    end

    @run = { trigger: trigger, by: by, started_at: Time.current, scope: only ? "details" : "full" }
    @results = []
    @details = []
    RfqSync.write(@run.merge(state: "running"))
    error = nil
    failure = nil
    finished = false
    # The run can hold the lock past its hour (up to DETAILS_BUDGET of RFQs, then the prices): renewed while it goes.
    keeper = PortalSync.keeper(token)
    begin
      with_vpn do
        # Started by a person (Sync from JDSN, Read again from JDSN): Deere's SMS code, when it asks, is typed in the
        # RFQs page's OTP box. The daily run never asks for one.
        JdsnRfqPortal.session(otp: trigger == "manual") do |portal|
          dumps(portal) unless only
          details(portal, only)
          prices(portal)
        end
      end
      finished = true
    rescue OtpHandoff::TimedOut => e
      error = e.message
    rescue StandardError => e
      error = e.is_a?(SecurePortal::OtpRejected) ? e.message : "#{e.class}: #{e.message.lines.first&.strip}"
      failure = e
    ensure
      error ||= "Stopped before it finished." unless finished # Sidekiq shutting down
      RfqSync.write(@run.merge(state: error ? "failed" : "done", finished_at: Time.current, results: @results, details: @details, error: error))
      keeper.kill
      PortalSync.unlock(token)
    end
    raise failure if failure

    # Then, on its own: the standards the new drawings reference, then the rest of the preparation (RfqPrepareJob).
    RfqStandardsJob.set(wait: 30.seconds).perform_later(nil, true) if finished && @details.any? { |d| d[:status] == "read" }
  end

  private

  # Runs the Deere browser through the USA New York VPN (VpnSplitRouter: connect openvpn, keep SSH/web reachable via
  # split routing, then kill the tunnel), so Deere sees that exit IP instead of the server's own (jdsn-tcs returns 403
  # to the server address). One Deere session at a time (PortalSync), so one tunnel at a time.
  VPN_CONFIG = "my_expressvpn_usa_-_new_york_udp.ovpn".freeze

  def with_vpn(&block)
    VpnSplitRouter.with_vpn(config: VPN_CONFIG, &block)
  end

  def dumps(portal)
    files = portal.download_dumps(Rfq::ENTITY_KEYS)
    @results = Rfq::ENTITY_KEYS.map do |entity|
      files[entity] ? import(files[entity], entity) : { entity: entity, status: "failed", message: portal.errors[entity] || "Download failed." }
    end
    due_dates(portal)
    progress
  end

  # The quote due dates from the By Part list (the dump has none): a failure here only leaves the dates as they were.
  def due_dates(portal)
    portal.download_due_dates(Rfq::ENTITY_KEYS).each do |entity, path|
      counts = Rfqs::DueDates.call(path: path, entity: entity)
      result = @results.find { |r| r[:entity] == entity }
      result&.merge!(due_dates_set: counts[:set], due_changed: result[:due_changed].to_i + counts[:changed])
    rescue StandardError => e
      Rails.logger.warn("[jdsn_rfq] #{entity} due dates: #{e.class}: #{e.message.lines.first&.strip}")
    end
  end

  def details(portal, only)
    deadline = Time.current + DETAILS_BUDGET
    targets = targets(only)
    targets.each_with_index do |rfq, i|
      if Time.current > deadline
        @details << { rfq_number: rfq.rfq_number, entity: rfq.entity, status: "skipped", message: "Out of time: read at the next sync." }
        next
      end
      progress("Reading RFQ #{rfq.rfq_number} (#{i + 1} of #{targets.size})")
      portal.refresh_sign_in_if_due # the keep-alive cron skips while this run holds the lock
      read_rfq(portal, rfq)
    end
    post_comments(portal)
    progress
  end

  # The "no drawing" comments queued while reading (Rfqs::DetailsImport queues them for every part without a drawing):
  # each of those RFQs is opened once more and the comments posted. One pass: a posted or failed comment is no longer
  # queued, so nothing loops.
  def post_comments(portal)
    rfqs = Rfq.open.where(id: RfqLine.listed.where(comment_status: "queued").select(:rfq_id)).order(:id).to_a
    rfqs.each_with_index do |rfq, i|
      progress("Posting the no-drawing comments on RFQ #{rfq.rfq_number} (#{i + 1} of #{rfqs.size})")
      @details.reject! { |d| d[:rfq_number] == rfq.rfq_number && d[:entity] == rfq.entity }
      portal.refresh_sign_in_if_due
      read_rfq(portal, rfq)
    end
  end

  # Saves on the RFQ when it was tried (details_tried_at) and, when it could not be read, why (details_error): the Sync
  # problems tab lists every open RFQ not read yet with both (RfqSync.not_read), not only this run's.
  def read_rfq(portal, rfq)
    queued = rfq.lines.where(comment_status: "queued").pluck(:quote_number)
    rfq.update_columns(details_tried_at: Time.current)
    Rfqs::DetailsImport.call(rfq, portal.fetch_rfq(rfq.entity, rfq.rfq_number, comment_on: queued))
    lines = rfq.lines.listed
    @details << { rfq_number: rfq.rfq_number, entity: rfq.entity, status: "read", lines: lines.count,
                  drawings: RfqDrawing.where(rfq_line: lines).count, without_drawing: lines.where(drawing_status: "none").count,
                  comments_posted: rfq.lines.where(quote_number: queued, comment_status: "posted").count, message: rfq.details_error }
  rescue StandardError => e
    message = e.message.lines.first&.strip
    rfq.update_columns(details_error: message.to_s.presence&.first(2000) || e.class.name, updated_at: Time.current)
    @details << { rfq_number: rfq.rfq_number, entity: rfq.entity, status: "failed", message: message }
    Rails.logger.warn("[jdsn_rfq] RFQ #{rfq.rfq_number}: #{e.class}: #{message}")
  end

  # The RFQs to read this run, in order (see the class comment).
  def targets(only)
    with_comments = Rfq.where(id: RfqLine.where(comment_status: "queued").select(:rfq_id)).order(:due_date).to_a
    return (with_comments + Rfq.where(id: only).order(:due_date).to_a).uniq if only

    # Every open RFQ not read yet, past due or not, and also one whose Bulk Quote page had no quote line last time
    # (JdsnRfqPortal::EmptyGrid; it used to wait a day): the sync runs only by hand, so each run tries them all again.
    never = Rfq.open.where(details_synced_at: nil).order(Arel.sql("due_date ASC NULLS LAST"), :id).to_a
    # SASH answered No Quote on every line (Rfqs::DueDates, refreshed by every sync just before this): nothing to read.
    # Not silent: the Sync problems tab lists it with that reason (RfqSync.not_read).
    never.reject! { |rfq| rfq.details_error.to_s.start_with?(Rfqs::DueDates::NO_QUOTE) }
    (with_comments + never).uniq
  end

  # The online price of every part without one (Rfqs::ShopPrice: Deere shop, then RDO), through this run's VPN: the
  # Deere shop blocks the server's own address for good (CloudFront 403 since 8 Dec 2026). After the RFQs are read and
  # before the standards download (RfqStandardsJob). A failure here only leaves those prices empty.
  def prices(portal)
    lines = RfqLine.listed.joins(:rfq).where(rfqs: { open: true }).where.not(rfqs: { details_synced_at: nil })
                   .where(online_price: nil).order("rfqs.due_date ASC NULLS LAST", :quote_number).to_a
    return if lines.empty?

    progress("Online prices for #{lines.size} parts (Deere shop, through the VPN)")
    counts = Rfqs::ShopPrice.call(lines, tick: -> { portal.refresh_sign_in_if_due })
    Rails.logger.info("[jdsn_rfq] online prices: #{counts.inspect}")
  rescue StandardError => e
    Rails.logger.warn("[jdsn_rfq] online prices failed: #{e.class}: #{e.message.lines.first&.strip}")
  end

  def progress(step = nil)
    RfqSync.write(@run.merge(state: "running", step: step, results: @results, details: @details))
  end

  def import(path, entity)
    dump = Rfqs::DumpImport.call(path: path, filename: File.basename(path), entity: entity, source: "jdsn")
    { entity: entity, status: "imported", dump_id: dump.id, file: dump.original_filename, rfqs: dump.rfqs_count,
      new: dump.new_count, due_changed: dump.due_changed_count, closed: dump.closed_count }
  rescue Rfqs::DumpImport::InvalidFile, ActiveRecord::ActiveRecordError => e
    { entity: entity, status: "failed", file: File.basename(path), message: e.message.lines.first&.strip }
  end
end
