# Keeps the JDSN sign-in (tmp/browser_sessions/jdsn.json, the one that passed Deere's SMS check) from going idle: every
# 20 minutes (config/schedule.yml) it signs in the way the RFQ sync does (JdsnRfqPortal#start), through the same USA VPN
# (RfqSyncJob::VPN_CONFIG): the saved session, JDSN Collaboration, then Quote Search, whose own session is cleared first
# so every check passes through Deere's main sign-in (sso.johndeere.com) and keeps it in use. When Deere shows its
# sign-in page the password is typed (JdsnRfqPortal#sign_in_on_sso_page / SecurePortal#login); it never asks for an SMS
# code: when Deere wants one (JdsnRfqPortal::NeedsOtp) the session has expired, and the people who look after the Deere
# sync are alerted once (PortalAlerts): the next Sync from JDSN a person starts asks for the code on the RFQs page.
#
# It never stops for good: every run checks again, so a check that failed for another reason (the VPN, a slow page) or a
# session that works again is picked up at the next run, and expired_at is cleared once a check passes. Skipped while
# another Deere run holds the lock (PortalSync): the JDSN runs refresh the session themselves, and a long run that does
# not use JDSN (the price job, already on the VPN) calls .refresh_if_due while it holds the lock. Each check's result is
# in the Sidekiq log ([jdsn_keepalive]) and in Redis (STATUS_KEY): last_ok, expired_at and last_error.
class JdsnKeepAliveJob < ApplicationJob
  sidekiq_options retry: false

  STATUS_KEY = "jdsn_keepalive:status".freeze
  # A page behind the JDSN sign-in, opened by bin/jdsn_otp_session to check a renewed session.
  CHECK_URL = "https://jdsn.deere.com/engineering-standards".freeze
  # .refresh_if_due checks again once the last good check is this old (the cron checks every 20 minutes).
  REFRESH_AFTER = 18.minutes

  # For a run that holds the PortalSync lock for long without using JDSN (RfqShopPriceJob): the check, when the last
  # good one is REFRESH_AFTER old, on that run's VPN. Not while Deere wants an SMS code (the cron keeps checking).
  # Never raises: a failed check must not stop that run.
  def self.refresh_if_due
    job = new
    status = job.send(:read_status)
    return if status["expired_at"]

    last_ok = status["last_ok"] && Time.zone.parse(status["last_ok"])
    return if last_ok && last_ok > REFRESH_AFTER.ago

    job.send(:check, from: "during another Deere run")
  rescue StandardError => e
    Rails.logger.warn("[jdsn_keepalive] check during another Deere run failed: #{e.class}: #{e.message.lines.first&.strip}")
  end

  def perform
    # Off on a developer laptop: the schedule must not sign in to Deere from there. JDSN_KEEP_ALIVE=1 turns it on.
    if Rails.env.development? && ENV["JDSN_KEEP_ALIVE"] != "1"
      return Rails.logger.info("[jdsn_keepalive] off in development (JDSN_KEEP_ALIVE=1 turns it on): skipped")
    end

    token = SecureRandom.hex(8)
    return log("another Deere run is going: skipped") unless PortalSync.lock(token)

    begin
      VpnSplitRouter.with_vpn(config: RfqSyncJob::VPN_CONFIG) { check }
    rescue StandardError => e
      failed(e) # the VPN did not come up: tried again at the next run
    ensure
      PortalSync.unlock(token)
    end
  end

  private

  # The check itself; the caller holds the PortalSync lock and the VPN is up.
  def check(from: nil)
    unless File.exist?(BrowserSessionStore::SESSIONS_DIR.join("jdsn.json"))
      return log("no JDSN session saved yet (bin/jdsn_otp_session)")
    end

    JdsnRfqPortal.session(&:save_session)
    status = read_status
    log(status["expired_at"] ? "ok again: the sign-in works (marked expired at #{status['expired_at']})" : "ok#{" #{from}" if from}")
    write_status(status.except("expired_at", "last_error").merge("last_ok" => Time.current.iso8601))
  rescue JdsnRfqPortal::NeedsOtp
    expired
  rescue StandardError => e
    failed(e)
  end

  # A person typed Deere's SMS code in a sync (JdsnRfqPortal#verify_otp): the sign-in works again.
  def self.renewed!
    job = new
    status = job.send(:read_status)
    job.send(:write_status, status.except("expired_at", "last_error").merge("last_ok" => Time.current.iso8601, "renewed_at" => Time.current.iso8601))
  end

  # A long Deere run refreshed the sign-in in its own browser (JdsnRfqPortal#refresh_sign_in): a good check.
  def self.checked!(from)
    job = new
    job.send(:write_status, job.send(:read_status).except("expired_at", "last_error").merge("last_ok" => Time.current.iso8601))
    job.send(:log, "ok #{from}")
  end

  # When the saved sign-in expired (Deere wants an SMS code), or nil.
  def self.expired_at
    new.send(:read_status)["expired_at"]
  end

  # Deere wants an SMS code: alerted once, when it first happens; later runs only log it.
  def expired
    status = read_status
    return log("Deere still asks for an SMS code (since #{status['expired_at']}): waiting for a Sync from JDSN") if status["expired_at"]

    write_status(status.merge("expired_at" => Time.current.iso8601))
    message = "The saved JDSN sign-in has expired: Deere asks for an SMS code after the password (last good check " \
              "#{status['last_ok'] || 'never'}). No code was requested. Open RFQs and click Sync from JDSN: Deere sends " \
              "an SMS code and a box opens there to type it. The standards download waits until then."
    log(message)
    PortalAlerts.failed(error: message)
  end

  # Any other failure (VPN, a page that did not load): not an expiry, no alert; the next run checks again.
  def failed(error)
    message = "#{error.class}: #{error.message.lines.first&.strip}".first(500)
    write_status(read_status.merge("last_error" => message, "last_error_at" => Time.current.iso8601))
    log("check failed (#{message}): checking again at the next run")
  end

  def read_status
    raw = REDIS_POOL.with { |r| r.get(STATUS_KEY) }
    raw ? JSON.parse(raw) : {}
  end

  def write_status(status)
    REDIS_POOL.with { |r| r.set(STATUS_KEY, status.to_json) }
  end

  def log(message)
    Rails.logger.info("[jdsn_keepalive] #{message}")
    puts "[jdsn_keepalive] #{message}"
  end
end
