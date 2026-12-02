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
end
