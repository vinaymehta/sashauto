module Orders
  # The dispatched orders list rebuilt from what the app kept of it, for the Excel viewer (Info table: an India invoice
  # that came from the list). Imported lists are not stored: each Dispatched mark keeps its invoices (invoice_lines:
  # invoice, date, Qty), so the list is made again from the active marks, one row per invoice of an order (a mark set by
  # hand: its own invoice), oldest invoice first. Its row numbers are this sheet's, not the original file's.
  #
  #   Orders::DispatchSheet.call(invoice: "EX/26-27/146", part: "AB12345")
  #   # => { filename:, sheet_name:, header_row: 1, rows: [ [ 1, [ "Business", ... ] ], [ 2, [ ... ] ] ], highlight: [ 7, 8 ] }
  class DispatchSheet
    HEADERS = [ "Business", "Invoice Number", "Invoice Date", "SASH PART", "POnumber", "PO Line", "Type", "Ship Date", "Quantity", "From" ].freeze

    def self.call(invoice: nil, part: nil)
      new(invoice, part).call
    end

    def initialize(invoice, part)
      @invoice = invoice.to_s.strip
      @part = part.to_s.strip
    end

    def call
      lines = marks.flat_map { |mark| lines_of(mark) }
                   .sort_by { |l| [ l[:date] || Date.new(1900), l[:invoice].to_s, l[:part].to_s, l[:ship_date] || Date.new(1900) ] }
      rows = lines.each_with_index.map do |l, i|
        [ i + 2, [ l[:business]&.upcase, l[:invoice], l[:date]&.iso8601, l[:part], l[:po_number], l[:po_line_number],
                   l[:order_type], l[:ship_date]&.iso8601, l[:qty] && Serializers.qty(l[:qty]), l[:from] ] ]
      end
      highlight = rows.filter_map { |n, cells| n if cells[1] == @invoice && (@part.empty? || cells[3] == @part) }
      { filename: "Dispatched orders (made from the app's data)", sheet_name: "Dispatched orders", header_row: 1,
        rows: [ [ 1, HEADERS ], *rows ], highlight: highlight }
    end

    private

    def marks
      OrderDelivery.active.where(kind: "dispatched").includes(:manual_order, order_row: :upload_batch).order(:id)
    end

    # One row per invoice line of the mark (none: the mark's own invoice). A combined order's mark also lists its other
    # orders' lines: shown with the combined order's PO and Ship Date. A line without Qty: the order's Qty, as Dispatched
    # counts it.
    def lines_of(mark)
      own = Array(mark.invoice_lines)
      from_list = mark.note.to_s.start_with?(Orders::DispatchImport::NOTE)
      base = { business: mark.order_row&.upload_batch&.business || mark.manual_order&.business, part: mark.part_number,
               po_number: mark.po_number, po_line_number: mark.po_line_number, order_type: mark.order_type,
               ship_date: mark.ship_date, from: from_list ? "Dispatched orders list" : "Marked by hand" }
      order_qty = (mark.order_row || mark.manual_order)&.qty
      return [ base.merge(invoice: mark.invoice_number, date: mark.delivered_on, qty: order_qty) ] if own.empty?

      own.map do |l|
        qty = l["qty"].present? ? BigDecimal(l["qty"].to_s) : order_qty
        base.merge(invoice: l["invoice"].presence || mark.invoice_number, date: (Date.iso8601(l["date"].to_s) rescue mark.delivered_on), qty: qty)
      end
    end
  end
end
