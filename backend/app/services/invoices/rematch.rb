require "bigdecimal"

module Invoices
  # Gives the Qty SASH India invoices left unmatched to the orders that can take it now (Invoices::Allocator: the
  # line's PO + Part, then the Part's other POs). Extra Qty shipped above Deere's order (e.g. LEXT-10 lines for extra
  # Qty DTP approved, or more than the PO had open) is sent already, and Deere often lists it on an order of the part
  # in a later file: from then on it counts as dispatched, not as still to dispatch. Run after each Deere upload
  # (Uploads::Processor) and by `bin/rails invoices:rematch`.
  #
  #   Invoices::Rematch.call(business: "dtp")   # => Qty matched now
  class Rematch
    def self.call(business: nil)
      new(business).call
    end

    def initialize(business)
      @business = business
    end

    def call
      Invoice.transaction do
        # One at a time with invoice uploads (Invoices::Import): each allocates from what the ones before it took.
        Invoice.connection.execute("SELECT pg_advisory_xact_lock(#{Zlib.crc32('invoices')})")
        scope = Invoice.active.where(kind: "india").where("jsonb_array_length(unmatched_lines) > 0")
        scope = scope.where(business: [ @business, nil ]) if @business
        scope.order(:invoice_date, :id).sum(0.to_d) { |invoice| rematch(invoice) }
      end
    end

    private

    # Qty of the invoice's unmatched lines the orders take now (saved as its allocations).
    def rematch(invoice)
      lines = invoice.unmatched_lines.map do |u|
        Reader::Line.new(index: u["line_index"], po_number: u["po_number"], po_date: nil, part_number: u["part_number"],
                         description: nil, qty: BigDecimal(u["qty"].to_s), price: nil)
      end
      read = Reader::Result.new(kind: "india", exporter: invoice.exporter, invoice_number: invoice.invoice_number,
                                invoice_date: invoice.invoice_date, lines: lines, warnings: [])
      # What the invoice already took (of the dispatched orders list's lines for it too): not taken a second time.
      taken = InvoiceAllocation.where(invoice_id: invoice.id).group(:order_key).sum(:qty)
      plan = Allocator.call(read, view: invoice.business || "all", taken: taken)
      return 0.to_d if plan.allocations.empty?

      matched = plan.allocations.sum(0.to_d, &:qty)
      now = Time.current
      InvoiceAllocation.insert_all!(plan.allocations.map do |a|
        order = a.order
        { invoice_id: invoice.id, line_index: a.line_index, order_key: a.order_key,
          order_row_id: order.is_a?(OrderRow) ? order.id : nil, manual_order_id: order.is_a?(ManualOrder) ? order.id : nil,
          po_number: order.po_number, po_line_number: order.po_line_number, part_number: order.part_number, order_type: order.order_type,
          ship_date: order.ship_date, order_qty: a.order_qty, qty: a.qty, created_at: now }
      end)
      invoice.update!(unmatched_lines: plan.unmatched.map { |u| u.to_h.merge(qty: Serializers.qty(u.qty)) },
                      matched_qty: invoice.matched_qty.to_d + matched)
      AuditLog.record("invoice.rematched", subject: invoice, invoice_number: invoice.invoice_number, matched_qty: Serializers.qty(matched),
                                           orders: plan.allocations.map { |a| "#{a.order.po_number} · #{a.order.part_number} #{Serializers.qty(a.qty)}" })
      matched
    end
  end
end
