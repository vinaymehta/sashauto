require "json"

# Lock and status of the Deere portal sync (SecurePortalSyncJob), in Redis. The lock keeps two runs (the schedule and
# "Run sync now" in Admin Settings) from signing in to Deere at the same time; the status (the current or last run and
# each business's result) is what Admin Settings → Deere portal shows.
module PortalSync
  LOCK_KEY = "portal_sync:lock".freeze
  STATUS_KEY = "portal_sync:status".freeze
  # A run can wait up to 8 minutes for an SMS OTP; a worker that dies mid-run frees the lock after this at the latest.
  LOCK_TTL = 1.hour.to_i

  module_function

  # The current or last run: state ("never", "queued", "running", "done", "failed"), trigger ("manual", "schedule"),
  # who asked (manual), times, results ([{ business, status, upload_id, file, message }]), error, and `attention`: a run
  # failed and none has succeeded since (the John Deere sync popup shows on each visit then).
  def status
    raw = REDIS_POOL.with { |r| r.get(STATUS_KEY) }
    (raw && JSON.parse(raw)) || { "state" => "never" }
  end

  def running?
    REDIS_POOL.with { |r| r.exists?(LOCK_KEY) }
  end

  # Takes the lock for a run; false when another run holds it.
  def lock(token)
    REDIS_POOL.with { |r| r.set(LOCK_KEY, token, nx: true, ex: LOCK_TTL) }
  end

  def unlock(token)
    REDIS_POOL.with { |r| r.del(LOCK_KEY) if r.get(LOCK_KEY) == token }
  end

  # Keeps a long run's lock (the online prices of every open RFQ: hours) from lapsing after LOCK_TTL.
  def self.refresh(token)
    REDIS_POOL.with { |r| r.expire(LOCK_KEY, LOCK_TTL) if r.get(LOCK_KEY) == token }
  end

  # For a run that may hold the lock longer than LOCK_TTL (the RFQ sync: up to 2 hours of RFQs, then the prices; the
  # standards; the order sync): a thread renewing the lock every 10 minutes, so no other Deere run (the keep-alive
  # cron) starts in the middle of it. Kill it when the run ends: `keeper = PortalSync.keeper(token) … ensure keeper.kill`.
  def self.keeper(token)
    Thread.new do
      loop do
        sleep 10.minutes
        refresh(token)
      end
    end
  end

  def write(attrs)
    REDIS_POOL.with { |r| r.set(STATUS_KEY, attrs.to_json) }
  end
end
