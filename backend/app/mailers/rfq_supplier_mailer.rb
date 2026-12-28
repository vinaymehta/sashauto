# A request for quotation to one supplier (client feedback 22 Dec 2026, point 11; Rfqs::SupplierSend): the parts of one
# send (RfqSupplierSend rows sharing `batch`) with their SASH PN, part category and annual quantity (EAU), and the sanitised drawings
# attached. Built only from what was recorded at the send, never from the Deere data: no Deere PN, Deere description,
# Deere RFQ number, Deere original or JD standard. Checked twice with the same checks (.problems): by Rfqs::SupplierSend
# before anything is recorded (so a send that would be refused is never saved as sent), and here again when the email is
# built. If something changed in between (a drawing sanitised again, a SASH PN changed), no email goes: the send is taken
# back (its rows deleted, so the working sheet does not say "Sent") and audited, and the job is not retried.
#
# "Review and send" (point 4, 24 Dec 2026): the user may change the subject and the text above / below the parts table
# (the table itself, with the SASH PNs and drawings, is always built here), add CC addresses and leave drawings out; all
# kept on the sends (RfqSupplierSend) and checked again here. The review window shows this very email:
# `with(vendor:, sends: [unsaved RfqSupplierSend, …])` builds it from sends not saved (nothing recorded, no drawing
# downloaded, no check that would take a send back) and `.message` renders it without delivering anything.
#
# Sender and contents (point 8, 25 Dec 2026): sent from the app's sender (RESEND_FROM, set it to the SASH address); the
# annual quantity is the EAU the user chose at "Review and send" (kept on the send); the supplier
# is asked for production and sample lead time apart; the SASH company introduction is in the first email to a supplier
# only (RfqSupplierSend#company_intro, decided when the email was reviewed).
class RfqSupplierMailer < ApplicationMailer
  # Who SASH is, in the first email to a supplier (the client's words, 25 Dec 2026).
  COMPANY_INTRO = "%<company>s is a manufacturer and trader of tractor components, serving North America for 23 years."
  # The columns of the parts table left blank for the supplier to fill in when replying (and asked for in the text below).
  REPLY_COLUMNS = [ "Unit price (currency)", "MOQ", "Tooling cost", "Production lead time", "Sample lead time" ].freeze

  # The texts of the email when the user changes nothing at "Review and send".
  def self.company_of(rfq)
    Rfq::ENTITIES.dig(rfq.entity, :name) || "SASH"
  end

  def self.default_subject(company, count, date)
    "Request for quotation from #{company}: #{count} part#{'s' unless count == 1} (#{date.strftime('%-d %b %Y')})"
  end

  # `first`: the first email to this supplier, which introduces SASH; later ones go straight to the parts.
  def self.default_intro(vendor, company, first: false)
    about = "#{Kernel.format(COMPANY_INTRO, company: company)}\n\n" if first
    "Dear #{vendor.contact_name || vendor.name},\n\n#{about}Please quote for the parts below. The drawing of each part is attached, named by our part number."
  end

  def self.default_closing(sender, company)
    "For each part, please reply with the unit price (and currency), MOQ, tooling cost if any, production lead time and " \
      "sample lead time.\n\n" \
      "Regards,\n#{sender&.name.presence || company}\n#{company}"
  end

  def request_quote
    @vendor = params.fetch(:vendor)
    @preview = params.key?(:sends)
    @sends = @preview ? Array(params[:sends]) : RfqSupplierSend.where(vendor: @vendor, batch: params.fetch(:batch)).includes(:sent_by, rfq_line: :rfq).order(:id).to_a
    return if @sends.empty? # taken back already: nothing to send

    unless @preview
      problems = self.class.problems(@sends)
      return take_back(problems) if problems.any?
    end

    first = @sends.first
    @sender = first.sent_by
    @company = self.class.company_of(first.rfq_line.rfq)
    @date = first.sent_at.to_date
    @intro = first.intro.presence || self.class.default_intro(@vendor, @company, first: first.company_intro)
    @closing = first.closing.presence || self.class.default_closing(@sender, @company)
    unless @preview
      @sends.each do |send|
        send.files.each do |file|
          attachments[file["name"]] = { mime_type: "application/pdf", content: drawing_of(send, file).sanitised_file.download }
        end
      end
    end
    mail(to: first.recipients.split(/\s*,\s*/), cc: first.cc_list.presence, reply_to: first.reply_to.presence || @sender&.email.presence,
         subject: first.subject.presence || self.class.default_subject(@company, @sends.size, @date),
         options: { idempotency_key: "rfq-supplier-#{first.batch}-#{@vendor.id}" })
  end

  # Why these recorded sends (one supplier's email) cannot go: the text would carry a Deere number or name (the text the
  # user changed too), a CC address is not an email address, or a drawing recorded is no longer the clean copy under the
  # same SASH PN (never a Deere original). Empty when they can.
  def self.problems(sends)
    list = []
    if (first = sends.first)
      label = "Email to #{first.vendor.name}"
      list.concat(Rfqs::SupplierSend.text_problems(first.rfq_line.rfq, label, subject: first.subject, "text above the parts": first.intro,
                                                                                    "text below the parts": first.closing))
      list.concat(Rfqs::SupplierSend.cc_problems(label, first.cc_list))
      list.concat(Rfqs::SupplierSend.address_problems(label, "To", first.recipients.to_s.split(/\s*,\s*/)))
      list.concat(Rfqs::SupplierSend.reply_to_problems(label, first.reply_to))
    end
    sends.each do |send|
      list.concat(Rfqs::SupplierSend.content_problems(send.rfq_line, [ send.sash_pn, send.category, *send.file_names ]))
      send.files.each do |file|
        drawing = drawing_of(send, file)
        ok = drawing && Rfqs::SupplierPack::SANITISED.include?(drawing.sanitise_status) && drawing.sanitised_file.attached? &&
             send.rfq_line.sash_pn.to_s == send.sash_pn.to_s && Rfqs::SupplierPack.stale_reason(send.rfq_line, drawing).nil?
        list << "The sanitised drawing #{file['name']} changed since: send again." unless ok
      end
    end
    list.uniq
  end

  def self.drawing_of(send, file)
    RfqDrawing.find_by(id: file["drawing_id"], rfq_line_id: send.rfq_line_id)
  end

  private

  def drawing_of(send, file)
    self.class.drawing_of(send, file)
  end

  # No email (no `mail` call: nothing is delivered); the send's rows go, so nothing says it was sent.
  def take_back(problems)
    sends = RfqSupplierSend.where(id: @sends.map(&:id))
    AuditLog.record("rfq.supplier_send_taken_back", user: @sends.first.sent_by, subject: @sends.first.rfq_line.rfq,
                                                    vendor: @vendor.name, batch: @sends.first.batch, problems: problems)
    Rails.logger.warn("[rfq_supplier] email to #{@vendor.name} (#{@sends.first.batch}) not sent: #{problems.join(' ')}")
    sends.delete_all
  end
end
