require "json"

# Status of the RFQ sync (RfqSyncJob) in Redis: the current or last run, for the RFQs page. The run takes the Deere
# portal sync's lock (PortalSync), so the order sync and the RFQ sync never sign in to Deere at the same time.
module RfqSync
  STATUS_KEY = "rfq_sync:status".freeze

  module_function

  # state ("never", "queued", "running", "done", "failed"), trigger ("manual", "schedule"), by, times, results
  # ([{ entity, status: "imported" | "failed", dump_id, rfqs, new, due_changed, closed, file, message }]) and error.
  def status
    raw = REDIS_POOL.with { |r| r.get(STATUS_KEY) }
    (raw && JSON.parse(raw)) || { "state" => "never" }
  end

  def write(attrs)
    REDIS_POOL.with { |r| r.set(STATUS_KEY, attrs.to_json) }
  end

  # A run queued for confirmed "no drawing" comments that has not posted them yet: while there is one, another
  # confirmation queues no second run (it would be one more Deere sign-in for comments the first one posts: every queued
  # comment is posted by RfqSyncJob#post_comments). Kept at most the longest a run waits for the lock and reads first.
  COMMENT_RUN_KEY = "rfq_sync:comment_run".freeze
  COMMENT_RUN_TTL = 6.hours

  # True when no such run was waiting: the caller queues one.
  def claim_comment_run
    REDIS_POOL.with { |r| r.set(COMMENT_RUN_KEY, "1", nx: true, ex: COMMENT_RUN_TTL.to_i) }
  end

  # The run reached its comments (or ended without): a comment confirmed from now on needs a run of its own.
  def comment_run_over
    REDIS_POOL.with { |r| r.del(COMMENT_RUN_KEY) }
  end

  NOT_READ_LIMIT = 200

  # Every open RFQ whose parts and drawings are not read from JDSN yet, or not all of them (a quote line or a drawing
  # missing: Rfqs::DetailsImport::INCOMPLETE, kind "failed"), with why, for the Sync problems tab (whatever the
  # last run was: a run that read one RFQ only, or that failed before it read any, hides none of them):
  #   [{ id, rfq_number, entity, due_date, kind, message (Rfq#details_error), tried_at (Rfq#details_tried_at) }]
  # kind: "no_quote" (left out on purpose: SASH answered No Quote on every line, nothing to read), "skipped" (the last
  # run ran out of time before it), "empty_grid" (Deere's Bulk Quote page showed no quote line), "failed" (the read
  # failed), "not_tried" (no sync has tried it yet).
  def not_read(status = self.status)
    skipped = Array(status["details"]).select { |d| d["status"] == "skipped" }.to_set { |d| [ d["entity"], d["rfq_number"] ] }
    # A partly read RFQ in the archive is not read again (RfqSyncJob#targets): not listed.
    partly = Rfq.open.not_archived.where("details_error LIKE ?", "#{Rfqs::DetailsImport::INCOMPLETE}%")
    Rfq.open.where(details_synced_at: nil).or(partly).order(Arel.sql("due_date ASC NULLS LAST"), :rfq_number).limit(NOT_READ_LIMIT).map do |rfq|
      error = rfq.details_error.presence
      kind = if error&.start_with?(Rfqs::DueDates::NO_QUOTE) then "no_quote"
      elsif error&.start_with?(Rfqs::DetailsImport::INCOMPLETE) then "failed"
      elsif skipped.include?([ rfq.entity, rfq.rfq_number ]) then "skipped"
      elsif error&.include?("no quote lines") then "empty_grid"
      elsif error then "failed"
      else "not_tried"
      end
      { id: rfq.id, rfq_number: rfq.rfq_number, entity: rfq.entity, due_date: rfq.due_date, kind: kind, message: error,
        tried_at: rfq.details_tried_at }
    end
  end

  # When JDSN was last read, from the database (the Redis status above only keeps the last run, failed or not):
  # lists: each entity's newest RFQ list downloaded from JDSN (RfqDump source "jdsn", at the start of every full sync);
  # at: the older of those two, so one entity's failed download shows as stale (an entity with none: missing names it);
  # details_at: the last time an RFQ's parts and drawings were read (Rfq#details_synced_at).
  def last_synced
    lists = RfqDump.where(source: "jdsn").group(:entity).maximum(:created_at)
    { at: lists.values.min, lists: lists, missing: Rfq::ENTITY_KEYS - lists.keys, details_at: Rfq.maximum(:details_synced_at) }
  end
end
