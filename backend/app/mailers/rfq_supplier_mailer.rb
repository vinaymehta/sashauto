# A request for quotation to one supplier (client feedback 22 Dec 2026, point 11; Rfqs::SupplierSend): the parts of one
# send (RfqSupplierSend rows sharing `batch`) with their SASH PN, part category and annual quantity (EAU), and the sanitised drawings
# attached. Built only from what was recorded at the send, never from the Deere data: no Deere PN, Deere description,
# Deere RFQ number, Deere original or JD standard. Checked again here (Rfqs::SupplierSend.content_problems, each drawing
# still sanitised under the same SASH PN): anything wrong raises, so nothing goes.
class RfqSupplierMailer < ApplicationMailer
  class Unsafe < StandardError; end

  def request_quote
    @vendor = params.fetch(:vendor)
    @sends = RfqSupplierSend.where(vendor: @vendor, batch: params.fetch(:batch)).includes(:sent_by, rfq_line: :rfq).order(:id).to_a
    raise Unsafe, "No parts recorded for this send" if @sends.empty?

    @sender = @sends.first.sent_by
    @company = Rfq::ENTITIES.dig(@sends.first.rfq_line.rfq.entity, :name) || "SASH"
    @sends.each { |send| check(send) }
    @sends.each do |send|
      send.files.each { |file| attach(send, file) }
    end
    count = @sends.size
    mail(to: @sends.first.recipients.split(/\s*,\s*/), reply_to: @sender&.email.presence,
         subject: "Request for quotation from #{@company}: #{count} part#{'s' unless count == 1} (#{@sends.first.sent_at.to_date.strftime('%-d %b %Y')})",
         options: { idempotency_key: "rfq-supplier-#{params.fetch(:batch)}-#{@vendor.id}" })
  end

  private

  def check(send)
    texts = [ send.sash_pn, send.category, *send.file_names ]
    problems = Rfqs::SupplierSend.content_problems(send.rfq_line, texts)
    raise Unsafe, "Supplier email #{send.batch} not sent: #{problems.join(' ')}" if problems.any?
  end

  # A sanitised drawing as recorded at the send, still sanitised under the same SASH PN (never a Deere original).
  def attach(send, file)
    drawing = RfqDrawing.find_by(id: file["drawing_id"], rfq_line_id: send.rfq_line_id)
    ok = drawing && Rfqs::SupplierPack::SANITISED.include?(drawing.sanitise_status) && drawing.sanitised_file.attached? &&
         SashPartNumber.bare(drawing.sanitised_filename).start_with?(SashPartNumber.bare(send.sash_pn))
    raise Unsafe, "Supplier email #{send.batch} not sent: the sanitised drawing #{file['name']} changed since; send again." unless ok

    attachments[file["name"]] = { mime_type: "application/pdf", content: drawing.sanitised_file.download }
  end
end
