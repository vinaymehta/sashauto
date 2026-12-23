require "digest"

# Signs in to the Deere supplier portal (SecurePortal), downloads the requirement report of each business (DTP: Wood
# Dale, GMBH: Faridabad; see AppConfig.portal_supplier) and uploads each to its business like a manual upload (Uploads::Intake,
# as the first active admin), so the usual checks and emails run. A file the same as the business's last upload is
# skipped. Started by sidekiq-cron at 08:00 IST (config/schedule.yml), or right away from Admin Settings →
# Deere portal or the John Deere sync popup ("Sync again"). One run at a time (PortalSync lock); its status and results
# are kept for those. When Deere asks for the SMS OTP the popup shows the OTP box (OtpHandoff). When the run fails
# (nobody entered the OTP in time, Deere rejected it, or anything else) the people who look after the sync are alerted
# (PortalAlerts) and the popup shows on each of their visits until a run succeeds (`attention`).
class SecurePortalSyncJob < ApplicationJob
  # A failed run is not retried: each retry would sign in to Deere again (and could lock the account or send another
  # SMS). The next scheduled run tries again.
  sidekiq_options retry: false

  # `trigger`: "schedule" (sidekiq-cron) or "manual" (Run sync now, by `user_id`).
  # `attempt`: a scheduled run that found another Deere run going (the keep-alive check, the RFQ sync) waits and tries
  # again, up to LOCK_RETRIES times, instead of skipping the day's sync (9 Dec 2026: the 08:00 run met the keep-alive in
  # the same second and was skipped).
  # A long RFQ run (reading RFQs for up to 2 hours, then prices) can hold the lock much longer than the keep-alive: the
  # first tries are quick, then every 10 minutes, for about 4 hours in all. A scheduled run that still cannot start is
  # not skipped in silence: the status says why and the people who look after the sync are alerted.
  LOCK_RETRIES = 28
  LOCK_WAIT = 2.minutes
  LOCK_WAIT_LONG = 10.minutes

  def perform(trigger = "schedule", user_id = nil, attempt = 0)
    token = SecureRandom.hex(8)
    unless PortalSync.lock(token)
      if trigger == "schedule" && attempt < LOCK_RETRIES
        wait = attempt < 5 ? LOCK_WAIT : LOCK_WAIT_LONG
        Rails.logger.info("[secure_portal] a Deere run is going; this scheduled run tries again in #{wait.inspect} (#{attempt + 1}/#{LOCK_RETRIES})")
        self.class.set(wait: wait).perform_later(trigger, user_id, attempt + 1)
      elsif trigger == "schedule"
        skipped_for_lock
      else
        Rails.logger.info("[secure_portal] a sync is already running; this #{trigger} run is skipped")
      end
      return
    end

    # `attention`: a run failed and none has succeeded since (kept while this one runs).
    run = { trigger: trigger, by: user_id && User.find_by(id: user_id)&.name, started_at: Time.current,
            attention: PortalSync.status["attention"] == true }
    PortalSync.write(run.merge(state: "running"))
    results = []
    error = nil
    failure = nil
    finished = false
    keeper = PortalSync.keeper(token) # a slow order download must not let another Deere run start in the middle
    begin
      suppliers = Business::KEYS.to_h { |business| [ business, AppConfig.portal_supplier(business) ] }
      portal = SecurePortal.new
      files = portal.call(suppliers)
      results = suppliers.keys.map do |business|
        files[business] ? upload(files[business], business) : { business: business, status: "failed", message: portal.errors[business] || "Download failed." }
      end
      finished = true
    rescue OtpHandoff::TimedOut => e
      error = e.message
      failure = e
    rescue StandardError => e
      # A rejected OTP reads as it is in the popup; any other error with its class, for whoever looks into it.
      error = e.is_a?(SecurePortal::OtpRejected) ? e.message : "#{e.class}: #{e.message.lines.first&.strip}"
      failure = e
    ensure
      # Neither finished nor failed: stopped from outside (Sidekiq shutting down; Sidekiq then queues the job again).
      error ||= "Stopped before it finished." unless finished
      failed = error.present? || results.any? { |r| r[:status] == "failed" }
      PortalSync.write(run.merge(state: error ? "failed" : "done", finished_at: Time.current, results: results, error: error, attention: failed))
      keeper.kill
      PortalSync.unlock(token)
    end

    # Alerted once the status is saved, so the popup already shows the result. No OTP in time is expected now and then:
    # alerted, not raised.
    if failure.is_a?(OtpHandoff::TimedOut)
      PortalAlerts.otp_timed_out
    elsif failure
      PortalAlerts.failed(error: error, results: results)
      raise failure
    elsif results.any? { |r| r[:status] == "failed" }
      PortalAlerts.failed(results: results)
    end

    # The RFQ list right after, on the session just signed in (no second password or OTP), when turned on
    # (RFQ_IN_DAILY_SYNC=true in .env; off: the RFQ sync is run by hand from the RFQs page). Not after a failed sign-in.
    RfqSyncJob.perform_now("schedule") if trigger == "schedule" && failure.nil? && AppConfig.rfq_in_daily_sync?
  end

  private

  # Uploads one business's file; returns its result for the status.
  def upload(path, business)
    result = { business: business, file: File.basename(path) }
    sha256 = Digest::SHA256.file(path).hexdigest
    if UploadBatch.where(business: business).where.not(status: "failed").order(:id).last&.file_sha256 == sha256
      Rails.logger.info("[secure_portal] #{File.basename(path)} is the same as the last upload; not uploaded")
      return result.merge(status: "same")
    end

    admin = User.active.admins.order(:id).first or raise "No active admin user to upload as."
    batch = File.open(path, "rb") do |io|
      file = ActionDispatch::Http::UploadedFile.new(tempfile: io, filename: File.basename(path), type: Uploads::Intake::XLSX_CONTENT_TYPE)
      Uploads::Intake.call(file: file, user: admin, business: business)
    end
    AuditLog.record("upload.received", user: admin, subject: batch, filename: batch.original_filename, sha256: batch.file_sha256,
                                       source: "deere_portal", business: business)
    Rails.logger.info("[secure_portal] uploaded #{batch.original_filename} as upload ##{batch.id}")
    result.merge(status: "uploaded", upload_id: batch.id)
  rescue StandardError => e
    result.merge(status: "failed", message: "Upload failed: #{e.message.lines.first&.strip}")
  end

  # The day's order download could not start: another Deere run held the sign-in all along.
  def skipped_for_lock
    error = "Today's order download did not run: another Deere run (an RFQ sync or price lookup) held the Deere sign-in " \
            "for about 4 hours. Run it from Admin Settings → Deere portal."
    Rails.logger.warn("[secure_portal] #{error}")
    PortalSync.write(PortalSync.status.merge("state" => "failed", "trigger" => "schedule", "finished_at" => Time.current,
                                             "results" => [], "error" => error, "attention" => true))
    PortalAlerts.failed(error: error)
  end
end
