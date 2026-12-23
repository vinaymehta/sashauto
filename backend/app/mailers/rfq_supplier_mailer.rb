# A request for quotation to one supplier (client feedback 22 Dec 2026, point 11; Rfqs::SupplierSend): the parts of one
# send (RfqSupplierSend rows sharing `batch`) with their SASH PN, part category and annual quantity (EAU), and the sanitised drawings
# attached. Built only from what was recorded at the send, never from the Deere data: no Deere PN, Deere description,
# Deere RFQ number, Deere original or JD standard. Checked twice with the same checks (.problems): by Rfqs::SupplierSend
# before anything is recorded (so a send that would be refused is never saved as sent), and here again when the email is
# built. If something changed in between (a drawing sanitised again, a SASH PN changed), no email goes: the send is taken
# back (its rows deleted, so the working sheet does not say "Sent") and audited, and the job is not retried.
class RfqSupplierMailer < ApplicationMailer
  def request_quote
    @vendor = params.fetch(:vendor)
    @sends = RfqSupplierSend.where(vendor: @vendor, batch: params.fetch(:batch)).includes(:sent_by, rfq_line: :rfq).order(:id).to_a
    return if @sends.empty? # taken back already: nothing to send

    problems = self.class.problems(@sends)
    return take_back(problems) if problems.any?

    @sender = @sends.first.sent_by
    @company = Rfq::ENTITIES.dig(@sends.first.rfq_line.rfq.entity, :name) || "SASH"
    @sends.each do |send|
      send.files.each do |file|
        attachments[file["name"]] = { mime_type: "application/pdf", content: drawing_of(send, file).sanitised_file.download }
      end
    end
    count = @sends.size
    mail(to: @sends.first.recipients.split(/\s*,\s*/), reply_to: @sender&.email.presence,
         subject: "Request for quotation from #{@company}: #{count} part#{'s' unless count == 1} (#{@sends.first.sent_at.to_date.strftime('%-d %b %Y')})",
         options: { idempotency_key: "rfq-supplier-#{params.fetch(:batch)}-#{@vendor.id}" })
  end

  # Why these recorded sends (one supplier's email) cannot go: the text would carry a Deere number or name, or a drawing
  # recorded is no longer the clean copy under the same SASH PN (never a Deere original). Empty when they can.
  def self.problems(sends)
    sends.flat_map do |send|
      list = Rfqs::SupplierSend.content_problems(send.rfq_line, [ send.sash_pn, send.category, *send.file_names ])
      send.files.each do |file|
        drawing = drawing_of(send, file)
        ok = drawing && Rfqs::SupplierPack::SANITISED.include?(drawing.sanitise_status) && drawing.sanitised_file.attached? &&
             send.rfq_line.sash_pn.to_s == send.sash_pn.to_s && Rfqs::SupplierPack.stale_reason(send.rfq_line, drawing).nil?
        list << "The sanitised drawing #{file['name']} changed since: send again." unless ok
      end
      list
    end.uniq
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
