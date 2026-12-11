# Keeps the JDSN sign-in (tmp/browser_sessions/jdsn.json, the one that passed Deere's SMS check) from going idle: every
# 20 minutes (config/schedule.yml) it loads the saved session, opens Engineering Standards (a Deere sign-in check for
# the JDSN apps, Quote Search included) and saves the refreshed cookies. It never types a password and never asks for an
# SMS code: when Deere shows its sign-in or code page the session has expired, and the people who look after the Deere
# sync are alerted once (PortalAlerts) to renew it with bin/jdsn_otp_session. Skipped while another Deere run holds the
# lock (PortalSync): the JDSN runs refresh the session themselves, and a long run that does not use JDSN (the price job)
# calls .refresh_if_due while it holds the lock. Each check's result is in the Sidekiq log ([jdsn_keepalive]) and in
# Redis (STATUS_KEY): last_ok and expired_at show how long Deere keeps a sign-in.
class JdsnKeepAliveJob < ApplicationJob
  sidekiq_options retry: false

  STATUS_KEY = "jdsn_keepalive:status".freeze
  CHECK_URL = "https://jdsn.deere.com/engineering-standards".freeze
  SSO_HOST = "sso.johndeere.com".freeze
  # .refresh_if_due checks again once the last good check is this old (the cron checks every 20 minutes).
  REFRESH_AFTER = 18.minutes

  # For a run that holds the PortalSync lock for long without using JDSN (RfqShopPriceJob): the check, when the last
  # good one is REFRESH_AFTER old. Never raises: a failed check must not stop that run.
  def self.refresh_if_due
    job = new
    status = job.send(:read_status)
    last_ok = status["last_ok"] && Time.zone.parse(status["last_ok"])
    return if last_ok && last_ok > REFRESH_AFTER.ago

    job.send(:check, from: "during another Deere run")
  rescue StandardError => e
    Rails.logger.warn("[jdsn_keepalive] check during another Deere run failed: #{e.class}: #{e.message.lines.first&.strip}")
  end

  def perform
    return log("session expired at #{read_status['expired_at']}: waiting for bin/jdsn_otp_session") if read_status["expired_at"]

    token = SecureRandom.hex(8)
    return log("another Deere run is going: skipped") unless PortalSync.lock(token)

    begin
      check
    ensure
      PortalSync.unlock(token)
    end
  end

  private

  # The check itself; the caller holds the PortalSync lock.
  def check(from: nil)
    unless File.exist?(BrowserSessionStore::SESSIONS_DIR.join("jdsn.json"))
      return log("no JDSN session saved yet (bin/jdsn_otp_session)")
    end

    status = read_status
    return log("session expired at #{status['expired_at']}: waiting for bin/jdsn_otp_session") if status["expired_at"]

    begin
      # The RFQ browser's own Chrome profile when there is one (AppConfig.jdsn_chrome_profile_dir), so it stays in step.
      setup = WebdriverSetup.new("secure_portal", user_data_dir: AppConfig.jdsn_chrome_profile_dir)
      driver = setup.driver
      store = BrowserSessionStore.new("jdsn")
      store.restore(driver)
      driver.get(CHECK_URL)
      sleep 8
      if URI.parse(driver.current_url).host.to_s.end_with?(SSO_HOST)
        expired(status, driver.title)
      else
        store.capture_storage(driver)
        store.save(driver)
        write_status(status.merge("last_ok" => Time.current.iso8601))
        log("ok (#{driver.title})#{" #{from}" if from}")
      end
    ensure
      driver&.quit
    end
  end

  def expired(status, title)
    write_status(status.merge("expired_at" => Time.current.iso8601))
    message = "The saved JDSN sign-in has expired (Deere shows \"#{title}\"; last good check #{status['last_ok'] || 'never'}). " \
              "The RFQ sync and the standards download stop until it is renewed with bin/jdsn_otp_session (one SMS)."
    log(message)
    PortalAlerts.failed(error: message)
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
