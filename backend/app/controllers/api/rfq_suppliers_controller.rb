module Api
  # Suppliers of an RFQ's parts (client feedback 22 Dec 2026, point 11), on the working sheet:
  #   GET  /api/rfqs/:id/suppliers           each part's top 3 suggested suppliers (Rfqs::SupplierSuggestions), the
  #                                           suppliers it was sent to (RfqSupplierSend) and every vendor (add any);
  #                                           ?only=vendors: the vendors alone
  #   POST /api/rfqs/:id/suppliers/preview   { picks: [{ vendor_id, line_ids }] } what each supplier would get, and why
  #                                           it cannot go (Rfqs::SupplierSend#problems)
  #   POST /api/rfqs/:id/suppliers/send      the same: one email per supplier, deliver_later; recorded and audited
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
      render json: { data: {
        lines: lines.map { |l| line_json(l, suggestions, names) },
        vendors: Vendor.order(:name).map { |v| vendor_json(v) }
      } }
    end

    def preview
      rfq = Rfq.find(params[:id])
      refresh_sash_numbers(rfq)
      sender = Rfqs::SupplierSend.new(rfq, picks, user: current_user)
      render json: { data: { problems: sender.problems, batches: sender.batches.map { |b| batch_json(b) } } }
    end

    def deliver
      rfq = Rfq.find(params[:id])
      refresh_sash_numbers(rfq)
      sender = Rfqs::SupplierSend.new(rfq, picks, user: current_user)
      records = sender.call
      sender.batches.each do |batch|
        audit("rfq.sent_to_supplier", subject: rfq, rfq_number: rfq.rfq_number, vendor_id: batch[:vendor].id, vendor: batch[:vendor].name,
                                      recipients: batch[:recipients], batch: batch[:batch],
                                      parts: batch[:parts].map { |p| { quote_number: p[:line].quote_number, part_number: p[:line].part_number, sash_pn: p[:line].sash_pn, files: p[:files].map(&:last) } })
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
        pick.permit(:vendor_id, line_ids: []).to_h.symbolize_keys if pick.respond_to?(:permit)
      end
    end

    def refresh_sash_numbers(rfq)
      Rfqs::SashNumbers.call(RfqLine.listed.where(rfq_id: rfq.id).to_a)
    end

    def line_json(line, suggestions, names)
      { id: line.id, quote_number: line.quote_number, part_number: line.part_number, sash_pn: line.sash_pn, decision: line.decision,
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

    def batch_json(batch)
      { vendor_id: batch[:vendor].id, vendor_name: batch[:vendor].name, recipients: batch[:recipients],
        parts: batch[:parts].map { |p| { line_id: p[:line].id, quote_number: p[:line].quote_number, sash_pn: p[:line].sash_pn, category: p[:category],
                                         eau: p[:line].eau && Serializers.qty(p[:line].eau), files: p[:files].map(&:last) } } }
    end
  end
end
