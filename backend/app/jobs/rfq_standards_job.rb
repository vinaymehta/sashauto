# SOP Part F, "Deere standards on the drawing": reads which Deere standards the RFQ drawings reference
# (Rfqs::StandardReferences) and downloads each one not downloaded yet from JDSN's Engineering Standards page
# (JdsnStandardsPortal) into the SOP's "02 JD Standards" (RfqStandard, internal: RFQ users only). Withdrawn or not on
# JDSN: kept with that status and nothing downloaded (the SOP says stop and ask SASH).
#
# Run by hand (no schedule of its own), for one RFQ's drawings or all: RfqStandardsJob.perform_later(rfq_id). The saved
# Deere session only: it never types the password and never asks for an SMS code (JdsnStandardsPortal::NeedsSignIn
# stops the run). One Deere sign-in at a time: it takes the order sync's lock (PortalSync).
class RfqStandardsJob < ApplicationJob
  sidekiq_options retry: false # a retry would sign in to Deere again

  # `prepare`: afterwards, prepare the RFQs (RfqPrepareJob: SASH PN, shop, price, sanitise), as after an RFQ sync.
  def perform(rfq_id = nil, prepare = false)
    download(rfq_id)
  ensure
    RfqPrepareJob.perform_later(rfq_id && [ rfq_id ]) if prepare
  end

  private

  def download(rfq_id)
    drawings = RfqDrawing.joins(:file_attachment)
    drawings = drawings.joins(:rfq_line).where(rfq_lines: { rfq_id: rfq_id }) if rfq_id
    drawings.find_each { |drawing| Rfqs::StandardReferences.link!(drawing) }

    # Every standard is downloaded, drawing-practice ones too (SOP Part F: "Every standard is downloaded from the
    # Engineering Standards page"); a drawing-practice one (JDS-G113) only gets no requirement note (StandardRequirement).

    standards = RfqStandard.to_fetch.where(id: RfqDrawingStandard.where(rfq_drawing_id: drawings.select(:id)).select(:rfq_standard_id)).order(:code).to_a
    return log("no standard to download") if standards.empty?

    token = SecureRandom.hex(8)
    return log("another Deere sync is running: try again in a few minutes") unless PortalSync.lock(token)

    keeper = PortalSync.keeper(token) # many standards can take longer than the lock's hour
    begin
      # Through the USA New York VPN, as the RFQ sync (RfqSyncJob::VPN_CONFIG).
      VpnSplitRouter.with_vpn(config: RfqSyncJob::VPN_CONFIG) do
        JdsnStandardsPortal.session do |portal|
          standards.each do |standard|
            portal.refresh_sign_in_if_due # the keep-alive cron skips while this run holds the lock
            fetch(portal, standard)
          end
        end
      end
      drop_ocr_misreads
    rescue JdsnStandardsPortal::NeedsSignIn => e
      log(e.message)
    ensure
      keeper.kill
      PortalSync.unlock(token)
    end
  end


  # A standard JDSN does not have, read only by OCR off scanned drawings ("JDS GTL3"): a misread, not a real reference.
  # It is removed with its links (a real one is on JDSN, or is on a text drawing too, and stays "Not on JDSN").
  def drop_ocr_misreads
    RfqStandard.where(status: "not_found").find_each do |standard|
      links = RfqDrawingStandard.where(rfq_standard_id: standard.id).includes(rfq_drawing: { file_attachment: :blob })
      next unless links.any? && links.all? { |ds| Rfqs::StandardReferences.scanned?(ds.rfq_drawing) }

      links.delete_all
      standard.destroy
      log("#{standard.code}: not on JDSN and only read by OCR off a scan: dropped as a misread")
    end
  end

  def fetch(portal, standard)
    found = portal.fetch(standard.code)
    if found[:path]
      standard.file.attach(io: File.open(found[:path], "rb"), filename: File.basename(found[:path]), content_type: "application/pdf")
      FileUtils.rm_f(found[:path])
    end
    standard.update!(status: found[:status], description: found[:description], published_on: found[:published_on],
                     fetched_at: Time.current, error: nil)
    # Read the requirement straight out of the downloaded standard and paste it onto the drawings that reference it, so
    # the sanitiser writes the note without anyone typing it (SOP Part F). Plain text only, never sent to any AI.
    Rfqs::StandardRequirement.apply!(standard) if standard.file.attached?
    log("#{standard.code}: #{found[:status]}")
  rescue JdsnStandardsPortal::NeedsSignIn
    raise
  rescue StandardError => e
    standard.update!(status: "failed", fetched_at: Time.current, error: e.message.lines.first&.strip.to_s.first(2000))
    log("#{standard.code}: failed (#{e.class})")
  end

  def log(message)
    Rails.logger.info("[jdsn_standards] #{message}")
    puts "[jdsn_standards] #{message}"
  end
end
