module Api
  # Suppliers of an RFQ's parts (client feedback 22 Dec 2026, point 11), on the working sheet:
  #   GET  /api/rfqs/:id/suppliers           each part's top 3 suggested suppliers (Rfqs::SupplierSuggestions), the
  #                                           suppliers it was sent to (RfqSupplierSend) and every vendor (add any);
  #                                           ?only=vendors: the vendors alone
  #   POST /api/rfqs/:id/suppliers/preview   { picks: [{ vendor_id, line_ids, subject?, intro?, closing?, cc?, to?, reply_to?, removed_drawing_ids?,
  #                                                       eau?: { line id => EAU to send } }] }
  #                                           each supplier's email exactly as it would go ("Review and send", point 4):
  #                                           From (the RFQ sender, point 8), To, CC, Reply-to, subject, the rendered HTML
  #                                           and text, the drawings attached (name, size) and left out, each part's EAU
  #                                           sent, whether the company introduction is in (first email to the supplier);
  #                                           and why it cannot go (Rfqs::SupplierSend#problems). Rendered only: nothing is
  #                                           delivered or saved.
  #   POST /api/rfqs/:id/suppliers/send      the same: one email per supplier with the user's changes, deliver_later;
  #                                           recorded (RfqSupplierSend) and audited
  # Users with RFQ access only (as RfqsController).
  class RfqSuppliersController < ApplicationController
    before_action { render_error("Not found.", :not_found) unless current_user&.rfq_access? }

    def show
      rfq = Rfq.find(params[:id])
      # ?only=vendors: just the vendor list (the working sheet's quoted supplier, point 12).
      return render(json: { data: { lines: [], vendors: Vendor.order(:name).map { |v| vendor_json(v) } } }) if params[:only] == "vendors"

      refresh_sash_numbers(rfq)
      lines = rfq.lines.listed.includes(:rfq, supplier_sends: %i[vendor sent_by]).order(:quote_number).to_a
      suggestions = Rfqs::SupplierSuggestions.new(lines)
      names = RfqCommodity.pluck(:letter, :name).to_h
      blocked = Rfqs::SupplierSend.blocked(rfq, lines)
      render json: { data: {
        lines: lines.map { |l| line_json(l, suggestions, names, blocked[l.id]) },
        vendors: Vendor.order(:name).map { |v| vendor_json(v) }
      } }
    end

    def preview
      rfq = Rfq.find(params[:id])
      refresh_sash_numbers(rfq)
      sender = Rfqs::SupplierSend.new(rfq, picks, user: current_user)
      sizes = drawing_sizes(sender.batches)
      render json: { data: { problems: sender.problems, batches: sender.previews.map { |p| email_json(p[:batch], p[:message], sizes) } } }
    end

    def deliver
      rfq = Rfq.find(params[:id])
      refresh_sash_numbers(rfq)
      sender = Rfqs::SupplierSend.new(rfq, picks, user: current_user)
      records = sender.call
      sender.batches.each do |batch|
        audit("rfq.sent_to_supplier", subject: rfq, rfq_number: rfq.rfq_number, vendor_id: batch[:vendor].id, vendor: batch[:vendor].name,
                                      recipients: batch[:recipients], batch: batch[:batch],
                                      email_subject: batch[:subject] || batch[:defaults][:subject], subject_edited: batch[:subject].present?,
                                      text_edited: batch[:intro].present? || batch[:closing].present?, cc: batch[:cc],
                                      to_edited: batch[:to_edited], reply_to: batch[:reply_to], from: AppConfig.mail_from,
                                      company_intro: batch[:first_mail],
                                      removed_files: batch[:parts].flat_map { |p| p[:removed].map(&:last) },
                                      parts: batch[:parts].map { |p| audit_part(p) })
      end
      render json: { data: { sent: sender.batches.map { |b| { vendor: b[:vendor].name, parts: b[:parts].size } }, records: records.size } }
    rescue Rfqs::SupplierSend::Blocked => e
      render_error e.message, :unprocessable_content, details: { problems: e.problems }
    end

    private

    def picks
      list = params[:picks]
      return [] unless list.is_a?(Array)

      list.first(Rfqs::SupplierSend::MAX_VENDORS).filter_map do |pick|
        pick.permit(:vendor_id, :subject, :intro, :closing, :reply_to, line_ids: [], cc: [], to: [], removed_drawing_ids: [], eau: {}).to_h.symbolize_keys if pick.respond_to?(:permit)
      end
    end

    # One part of an email as audited: what went, the EAU sent and the part's own when the user changed it.
    def audit_part(part)
      line = part[:line]
      { quote_number: line.quote_number, part_number: line.part_number, sash_pn: line.sash_pn, eau: Serializers.qty(part[:eau]),
        eau_default: Serializers.qty(line.eau), eau_edited: part[:eau_edited], files: part[:files].map(&:last), removed_files: part[:removed].map(&:last) }
    end

    def refresh_sash_numbers(rfq)
      Rfqs::SashNumbers.call(RfqLine.listed.where(rfq_id: rfq.id).to_a)
    end

    # blocked: why the part cannot go yet (Rfqs::SupplierSend.blocked); its suppliers cannot be ticked until then.
    def line_json(line, suggestions, names, blocked)
      { id: line.id, blocked: blocked || [], quote_number: line.quote_number, part_number: line.part_number, sash_pn: line.sash_pn, decision: line.decision,
        commodity_letter: line.commodity_letter, commodity_name: names[line.commodity_letter],
        tagged: suggestions.tagged_count(line.commodity_letter),
        suggestions: suggestions.for(line).map { |s| { vendor_id: s[:vendor].id, reasons: s[:reasons] } },
        sends: line.supplier_sends.sort_by(&:sent_at).reverse.map { |s| send_json(s) } }
    end

    def send_json(send)
      { vendor_id: send.vendor_id, vendor_name: send.vendor.name, sent_at: send.sent_at, sent_by: send.sent_by&.name, files: send.file_names }
    end

    def vendor_json(vendor)
      { id: vendor.id, name: vendor.name, code: vendor.code, has_email: vendor.email_list.any?,
        commodity_tags: vendor.commodity_tags, process_tags: vendor.process_tags }
    end

    # One supplier's email as RfqSupplierMailer renders it (Rfqs::SupplierSend#previews), with what the user may change:
    # the texts as they are now and as they would be by default, the CC, each part's drawings (attached or left out).
    def email_json(batch, message, sizes)
      { vendor_id: batch[:vendor].id, vendor_name: batch[:vendor].name,
        from: message[:from].to_s, to: batch[:recipients], cc: batch[:cc], reply_to: Array(message.reply_to),
        subject: message.subject.to_s, intro: batch[:intro] || batch[:defaults][:intro], closing: batch[:closing] || batch[:defaults][:closing],
        defaults: batch[:defaults], subject_edited: batch[:subject].present?, text_edited: batch[:intro].present? || batch[:closing].present?,
        to_edited: batch[:to_edited], reply_to_edited: batch[:reply_to].present?, first_mail: batch[:first_mail],
        html: email_html(message), text: message.text_part&.decoded.to_s,
        parts: batch[:parts].map do |p|
          files = p[:files].map { |d, name| file_json(d, name, sizes, true) } + p[:removed].map { |d, name| file_json(d, name, sizes, false) }
          { line_id: p[:line].id, quote_number: p[:line].quote_number, sash_pn: p[:line].sash_pn, category: p[:category],
            eau: Serializers.qty(p[:eau]), default_eau: Serializers.qty(p[:line].eau), eau_edited: p[:eau_edited], eau_error: p[:eau_error],
            files: files }
        end }
    end

    def file_json(drawing, name, sizes, attached)
      { drawing_id: drawing.id, name: name, size: sizes[drawing.id], attached: attached }
    end

    # The HTML part, with the embedded logo (cid:…) as a data URL so the review window shows it.
    def email_html(message)
      html = message.html_part&.decoded.to_s
      message.attachments.select(&:inline?).each do |file|
        html = html.gsub("cid:#{file.cid}", "data:#{file.mime_type};base64,#{Base64.strict_encode64(file.decoded)}")
      end
      html
    end

    # { drawing id => bytes } of the sanitised copies in these emails (no file is downloaded).
    def drawing_sizes(batches)
      ids = batches.flat_map { |b| b[:parts].flat_map { |p| p[:all_files].map { |d, _name| d.id } } }.uniq
      ActiveStorage::Attachment.where(record_type: "RfqDrawing", record_id: ids, name: "sanitised_file").includes(:blob)
                               .to_h { |a| [ a.record_id, a.blob.byte_size ] }
    end
  end
end
