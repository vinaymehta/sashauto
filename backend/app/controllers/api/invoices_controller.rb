module Api
  # SASH invoices uploaded on the Orders page (Actions → Upload SASH India invoice / Upload SASH Inc invoice, .pdf or
  # .xlsx, Invoices::Import): `preview` reads the file and shows which order rows its lines go to, `create` saves it
  # (SASH India: dispatched Qty; SASH Inc: outbound Qty). An admin (or an employee with Orders edit) uploads and removes both; the Warehouse Manager only
  # uploads SASH Inc invoices (delivered to Deere, as the Outbound mark is theirs) and removes none. Anyone with view of
  # the Orders lists the invoices (the Invoices page), opens one with its lines and downloads an invoice's file.
  class InvoicesController < ApplicationController
    EXTENSIONS = %w[.pdf .xlsx].freeze

    SORTS = { "invoice_date" => "invoices.invoice_date", "invoice_number" => "invoices.invoice_number",
              "total_qty" => "invoices.total_qty", "created_at" => "invoices.created_at" }.freeze

    before_action :require_uploader, except: %i[index show lookup download sheet]
    before_action :refuse_warehouse_manager, only: :destroy

    # Invoices page: the uploaded invoices of the view's businesses (or of no one business: lines of both), newest
    # Invoice Date first. `q`: invoice number, file name, or a PO / Part of its lines; `kind`: india / inc; `removed`
    # "1": the removed ones too. `meta.counts`: india / inc invoices found before `kind` (the page's tabs).
    def index
      scope = Invoice.with_attached_file.includes(:uploaded_by, :removed_by).where(business: [ *businesses, nil ])
      scope = scope.active unless params[:removed] == "1"
      if (q = params[:q].to_s.strip.first(100)).present?
        # A part number also without Deere's JX, spaces or dashes (PartNumberSearch).
        lines = PartNumberSearch.widen("line->>'part_number' ILIKE :t OR line->>'po_number' ILIKE :t", [ "line->>'part_number'" ], q)
        scope = scope.where(<<~SQL, t: "%#{Invoice.sanitize_sql_like(q)}%", **PartNumberSearch.binds(q))
          invoices.invoice_number ILIKE :t OR invoices.original_filename ILIKE :t OR EXISTS (
            SELECT 1 FROM jsonb_array_elements(invoices.lines) line
            WHERE #{lines}
          )
        SQL
      end
      counts = Invoice::KINDS.index_with(0).merge(scope.reorder(nil).group(:kind).count)
      scope = scope.where(kind: params[:kind]) if Invoice::KINDS.include?(params[:kind].to_s)
      scope, sort, direction = apply_sort(scope, SORTS, default: "invoice_date", default_direction: :desc)
      invoices, meta = paginate(scope)
      render json: { data: invoices.map { |i| invoice_json(i) }, meta: meta.merge(sort: sort, direction: direction, counts: counts) }
    end

    # An invoice to open from its number anywhere (InvoiceNumberLink): by `id`, or by `number` (and `kind`, as a SASH
    # India and a SASH Inc invoice can have the same number; without it the SASH India one first). Not uploaded: whether
    # the dispatched orders list names it (`from_list`: opens the list made again, Orders::DispatchSheet).
    def lookup
      scope = Invoice.active.with_attached_file
      number = params[:number].to_s.strip.first(64)
      invoice = if params[:id].present?
        scope.find_by(id: params[:id])
      elsif number.present?
        scope = scope.where(kind: params[:kind]) if Invoice::KINDS.include?(params[:kind].to_s)
        scope.where(invoice_number: number).order(:kind, id: :desc).first
      end
      if invoice
        return render json: { data: { id: invoice.id, kind: invoice.kind, invoice_number: invoice.invoice_number,
                                      file_name: invoice.original_filename, has_file: invoice.file.attached?, from_list: false } }
      end

      listed = number.present? && OrderDelivery.active.where(kind: "dispatched")
                                               .where("invoice_number = :n OR invoice_lines @> :line", n: number, line: [ { invoice: number } ].to_json).exists?
      render json: { data: { id: nil, kind: listed ? "india" : params[:kind].presence, invoice_number: number, file_name: nil, has_file: false, from_list: listed } }
    end

    # One invoice with its lines (PO, Part, Qty), the order rows each line's Qty went to and the Qty no order took.
    def show
      invoice = Invoice.with_attached_file.includes(:uploaded_by, :removed_by, :allocations).find(params[:id])
      by_line = invoice.allocations.group_by(&:line_index)
      unmatched = invoice.unmatched_lines.group_by { |u| u["line_index"] }
      lines = invoice.lines.map do |line|
        left = unmatched.fetch(line["index"], [])
        line.merge("allocations" => by_line.fetch(line["index"], []).map { |a| allocation_json(a) },
                   "unmatched_qty" => left.any? ? Serializers.qty(left.sum { |u| u["qty"].to_d }) : nil,
                   "reason" => left.filter_map { |u| u["reason"] }.uniq.join("; ").presence)
      end
      render json: { data: invoice_json(invoice).merge(exporter: invoice.exporter, lines: lines) }
    end

    def preview
      return unless (file = upload)

      render json: { data: import(file).preview }
    rescue Invoices::Import::Rejected => e
      render_error rejected_message(e), :unprocessable_content, code: "invalid_invoice"
    end

    def create
      return unless (file = upload)

      invoice, summary = import(file).save
      audit("invoice.saved", subject: invoice, kind: invoice.kind, invoice_number: invoice.invoice_number)
      render json: { data: summary }, status: :created
    rescue Invoices::Import::Rejected => e
      render_error rejected_message(e), :unprocessable_content, code: "invalid_invoice"
    end

    # Removes an invoice (kept with who/when): its dispatched or outbound Qty goes back. A SASH India invoice whose Qty
    # was delivered on a SASH Inc invoice is removed after that one.
    def destroy
      invoice = Invoice.active.find(params[:id])
      if invoice.kind == "india" && (blocking = later_inc_invoices(invoice)).any?
        return render_error("Remove SASH Inc invoice #{blocking.join(', ')} first: it delivered Qty this invoice dispatched.", :unprocessable_content)
      end

      invoice.update!(removed_at: Time.current, removed_by: current_user)
      audit("invoice.removed", subject: invoice, kind: invoice.kind, invoice_number: invoice.invoice_number)
      head :no_content
    end

    # An .xlsx invoice's first sheet as Excel shows it, for the in-app Excel viewer (a PDF opens in the PDF viewer).
    def sheet
      invoice = Invoice.find(params[:id])
      unless invoice.file.attached? && File.extname(invoice.original_filename.to_s).casecmp?(".xlsx")
        return render_error("The invoice's Excel file is not stored.", :not_found)
      end

      # Laid out as the page it is (merged cells, widths, borders); an uploaded file never changes, so read once.
      data = Rails.cache.fetch([ "invoices/sheet/v1", invoice.file.blob.checksum ], expires_in: 30.days) do
        invoice.file.open { |file| ExcelImport::SheetView.new(file.path, layout: true).call }
      end
      render json: { data: data.merge(filename: invoice.original_filename) }
    rescue ActiveStorage::FileNotFoundError
      render_error("The invoice's Excel file is not stored.", :not_found)
    rescue ExcelImport::InvalidWorkbook => e
      render_error(e.message, :unprocessable_content)
    end

    def download
      invoice = Invoice.find(params[:id])
      return render_error("The invoice file is not stored.", :not_found) unless invoice.file.attached?

      # `inline`: shown in the browser (Preview, a PDF) instead of saved.
      send_data invoice.file.download, filename: invoice.original_filename, type: invoice.file.content_type,
                                       disposition: params[:inline] == "1" ? "inline" : "attachment"
    end

    private

    # An invoice in the list: what it is, its file (`file_id`: the invoice to download it from, nil when not stored), its
    # lines' count, Qty and parts, the Qty no order took, who uploaded and who removed it.
    def invoice_json(invoice)
      stored = invoice.file.attached?
      { id: invoice.id, kind: invoice.kind, label: invoice.label, invoice_number: invoice.invoice_number,
        invoice_date: invoice.invoice_date, business: invoice.business, original_filename: invoice.original_filename,
        has_file: stored, file_id: stored ? invoice.id : nil, line_count: invoice.lines.size,
        total_qty: Serializers.qty(invoice.total_qty), matched_qty: Serializers.qty(invoice.matched_qty),
        parts_count: invoice.lines.filter_map { |line| line["part_number"].presence }.uniq.size,
        unmatched_qty: Serializers.qty(invoice.unmatched_lines.sum(0.to_d) { |u| u["qty"].to_d }),
        uploaded_by: invoice.uploaded_by&.name, created_at: invoice.created_at,
        removed_at: invoice.removed_at, removed_by: invoice.removed_by&.name }
    end

    # The Qty of a line one order row took (the order as it was then: PO Line, Ship Date, Type, its Qty).
    def allocation_json(allocation)
      { id: allocation.id, order_row_id: allocation.order_row_id, manual_order_id: allocation.manual_order_id,
        po_number: allocation.po_number, po_line_number: allocation.po_line_number, part_number: allocation.part_number,
        order_type: allocation.order_type, ship_date: allocation.ship_date, order_qty: Serializers.qty(allocation.order_qty),
        qty: Serializers.qty(allocation.qty) }
    end

    def require_uploader
      return if current_user.admin? || inc_only? || (current_user.role == "employee" && current_user.can?("orders", "edit"))

      render_error "Only an admin, an employee with Orders edit, or the Warehouse Manager can upload or remove invoices.", :forbidden
    end

    # Why the file was refused; for the Warehouse Manager's SASH India file, also who uploads those.
    def rejected_message(error)
      return error.message unless inc_only? && error.message.include?("not a #{Invoice::LABELS.fetch('inc')}")

      "#{error.message} Only an admin can upload a SASH India invoice."
    end

    # The Warehouse Manager uploads SASH Inc invoices only.
    def inc_only?
      current_user.role == "warehouse_manager"
    end

    # The uploaded file (.pdf / .xlsx, within the upload size), or nil after rendering the error.
    def upload
      file = params.require(:file)
      error = if !file.respond_to?(:path) || !EXTENSIONS.include?(File.extname(file.original_filename.to_s).downcase)
        "Choose a .pdf or .xlsx invoice."
      elsif file.size > AppConfig.max_upload_bytes
        "The file is larger than #{AppConfig.max_upload_bytes / 1.megabyte} MB."
      end
      return file unless error

      render_error error, :unprocessable_content, code: "invalid_file"
      nil
    end

    def import(file)
      # One upload for both invoices: without `kind` the file says which it is (its Exporter).
      kind = params[:kind].presence
      raise Invoices::Import::Rejected, "Unknown invoice kind." if kind && !Invoice::KINDS.include?(kind.to_s)
      if inc_only?
        raise Invoices::Import::Rejected, "Only an admin can upload a SASH India invoice." if kind && kind != "inc"
        kind = "inc" # a SASH India file is then refused by the import (it is not a SASH Inc invoice)
      end
      Invoices::Import.new(path: file.path, filename: file.original_filename, kind: kind, view: current_business, user: current_user, po: params[:po_number], part: params[:part_number])
    end

    # Numbers of the active SASH Inc invoices that delivered more of this invoice's orders than the other SASH India
    # invoices dispatched.
    def later_inc_invoices(invoice)
      keys = invoice.allocations.pluck(:order_key).uniq
      progress = Invoices::Progress.for_keys(keys)
      own = invoice.allocations.reorder(nil).group(:order_key).sum(:qty)
      short = keys.select { |key| progress[key] && progress[key].outbound > progress[key].shipped - own[key].to_d }
      return [] if short.empty?

      Invoice.active.where(kind: "inc", id: InvoiceAllocation.where(order_key: short).select(:invoice_id)).order(:invoice_date).pluck(:invoice_number)
    end
  end
end
