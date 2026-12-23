module VendorOrders
  # Moves goods received that sit on a vendor PO beyond its Qty only because the vendor PO they belong to was not in
  # the app yet. A Purchase Received file has no vendor PO number: ReceivedImport gives each invoice to the vendor POs of
  # its part and vendor, oldest first, and what is left beyond them to the latest one. When the right vendor PO is
  # recorded later (a vendor PO list, Place order), that Qty stays where it was: 05022026/SSEN showed 410 received of
  # 210 ordered, Sehaj's invoice SSE232 (200, 5 Oct 2026) being for 5500910989-AUG/SSEN, recorded 12 days after the
  # received file.
  #
  # Here the extra of every vendor PO of the part and vendor (and business) goes to those of them that still have Qty
  # open, oldest first, as the received file would have given it with them there: the latest receipts first, a receipt
  # split when only part of it fits, never to a vendor PO dated after the goods came or counted in another unit. Only
  # receipts from a received file (vendor_po_import): one typed in by hand on its vendor PO stays there. Each move is in
  # the audit log ("vendor_order.receipt_moved"); Goods received follows (VendorOrder#sync_received!).
  #
  #   VendorOrders::Rebalance.call(vendor_id: 291, part_number: "JXR26876", business: "dtp", user:)   # => moves
  #   VendorOrders::Rebalance.call(..., dry_run: true)   # => the moves, nothing changed
  class Rebalance
    Move = Struct.new(:receipt_id, :invoice_number, :received_on, :qty, :from, :to, keyword_init: true)

    def self.call(vendor_id:, part_number:, business:, user:, dry_run: false)
      new(vendor_id, part_number, business, user, dry_run).call
    end

    # Every part and vendor with a vendor PO received beyond its Qty (business of its order upload, nil without one).
    def self.over_received
      VendorOrder.joins(:receipts, :vendor_order_placement).left_joins(vendor_order_placement: :upload_batch)
                 .group("vendor_orders.id", "vendor_orders.vendor_id", "vendor_order_placements.part_number", "upload_batches.business")
                 .having("SUM(vendor_order_receipts.qty) > MAX(vendor_orders.qty)")
                 .pluck("vendor_orders.vendor_id", "vendor_order_placements.part_number", "upload_batches.business").uniq
    end

    # After new vendor POs were recorded (a vendor PO list, Place order): their parts and vendors put right.
    def self.after_new_orders(orders, user:)
      orders.map { |o| [ o.vendor_id, o.vendor_order_placement.part_number, o.vendor_order_placement.upload_batch&.business ] }.uniq
            .flat_map { |vendor_id, part, business| call(vendor_id: vendor_id, part_number: part, business: business, user: user) }
    end

    def initialize(vendor_id, part_number, business, user, dry_run)
      @vendor_id = vendor_id
      @part_number = part_number
      @business = business
      @user = user
      @dry_run = dry_run
    end

    def call
      orders = sorted_orders
      return [] if orders.size < 2

      received = orders.to_h { |o| [ o.id, o.receipts.sum(&:qty) ] }
      moves = []
      changed = Set.new
      VendorOrderReceipt.transaction do
        orders.each do |over|
          extra = received[over.id] - over.qty
          next unless extra.positive?

          over.receipts.select(&:vendor_po_import_id).sort_by { |r| [ r.received_on, r.id ] }.reverse_each do |receipt|
            break unless extra.positive?

            left = [ receipt.qty, extra ].min
            orders.each do |target|
              break unless left.positive?
              next if target.id == over.id || target.unit != over.unit || (target.order_date && receipt.received_on < target.order_date)

              take = [ target.qty - received[target.id], left ].min
              next unless take.positive?

              moves << Move.new(receipt_id: receipt.id, invoice_number: receipt.invoice_number, received_on: receipt.received_on,
                                qty: take, from: over.number, to: target.number)
              move(receipt, over, target, take) unless @dry_run
              received[target.id] += take
              received[over.id] -= take
              left -= take
              extra -= take
              changed << over << target
            end
          end
        end
        raise ActiveRecord::Rollback if @dry_run
      end
      changed.each { |o| o.reload.sync_received!(@user) } unless @dry_run
      moves
    end

    private

    # The vendor POs of the part and vendor that a received file gives goods to (ReceivedImport#receive), in its order.
    def sorted_orders
      orders = VendorOrder.joins(:vendor_order_placement).left_joins(vendor_order_placement: :upload_batch)
                          .where(vendor_id: @vendor_id, vendor_order_placements: { part_number: @part_number })
      orders = orders.where(upload_batches: { business: @business }).or(orders.where(vendor_order_placements: { upload_batch_id: nil })) if @business
      orders.includes(:receipts)
            .order(Arel.sql("COALESCE(vendor_orders.order_date, vendor_order_placements.placed_at::date), vendor_order_placements.placed_at, vendor_orders.id"))
            .to_a
    end

    # `qty` of the receipt to `target`: the whole receipt, or a split of it (its rate kept, the value shared).
    def move(receipt, from, target, qty)
      if qty >= receipt.qty
        receipt.update!(vendor_order: target)
      else
        receipt.update!(qty: receipt.qty - qty, value: receipt.rate && ((receipt.qty - qty) * receipt.rate).round(2))
        VendorOrderReceipt.create!(vendor_order: target, received_on: receipt.received_on, invoice_number: receipt.invoice_number, qty: qty,
                                   rate: receipt.rate, value: receipt.rate && (qty * receipt.rate).round(2),
                                   vendor_po_import_id: receipt.vendor_po_import_id, created_by: receipt.created_by)
      end
      AuditLog.record("vendor_order.receipt_moved", user: @user, subject: target, invoice_number: receipt.invoice_number,
                                                    received_on: receipt.received_on, qty: qty.to_s("F"), from: from.number, to: target.number)
    end
  end
end
