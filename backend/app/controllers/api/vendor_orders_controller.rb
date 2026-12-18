module Api
  # Vendor orders of one order row (the Orders page detail). Reading is open to signed-in users; generating the POs
  # and ticking "Order placed" is admin-only. POs are not emailed from the app.
  class VendorOrdersController < ApplicationController
    rate_limit to: 60, within: 1.hour, only: :create, store: RATE_LIMIT_STORE, by: -> { current_user&.id || request.remote_ip },
               with: -> { render_error "Too many placements in a short time. Try again later.", :too_many_requests }

    DISPATCHED = "SASH India has already dispatched this order, so no vendor PO can be placed for it.".freeze

    # The placements of this row (also from earlier uploads), the Qty ordered and still to order (the Qty still to make,
    # VendorOrders::ToOrder, less what is on POs), and the vendors it can be ordered from.
    def show
      row = order
      to_order = to_order(row)
      placements = placements_for(row)
      ordered = placements.sum(&:ordered)
      remaining = [ to_order.to_order - ordered, 0 ].max
      product = Product.find_by(part_number: row.part_number)
      vendors = product ? product.vendor_products.includes(:vendor).joins(:vendor).order("vendors.name") : []
      render json: {
        data: {
          order: { id: row.id, po_number: row.po_number, po_line_number: row.po_line_number, part_number: row.part_number,
                   order_type: row.order_type, ship_date: ship_date(row), qty: Serializers.qty(order_qty(row)),
                   dispatched: Serializers.qty(to_order.dispatched), to_order: Serializers.qty(to_order.to_order),
                   ordered: Serializers.qty(ordered), remaining: Serializers.qty(remaining),
                   combined: combined_group(row)&.members&.size },
          # Order Qty counts sets; the part's MOQ in sets and pieces, and how many pieces make a set.
          moq: Serializers.qty(product && (product.moq_sets || product.moq)), moq_pcs: Serializers.qty(product&.moq),
          pack_size: product&.pack_size || 1,
          vendors: vendors.map { |vp| Serializers.product_vendor(vp) },
          placements: placements.map { |p| Serializers.vendor_order_placement(p) },
          warnings: placements.flat_map { |p| VendorOrders::Placer.moq_warnings(p) },
          can_place: current_user.can?(:orders, :edit) && remaining.positive?
        }
      }
    end

    def create
      row = order
      to_order = to_order(row)
      return render_error(DISPATCHED, :unprocessable_content) if dispatched?(to_order)

      allocations = params.permit(allocations: %i[vendor_id qty unit ship_date]).fetch(:allocations, [])
      result = VendorOrders::Placer.call(row: row, allocations: allocations, user: current_user, order_qty: to_order.to_order,
                                         ship_date: ship_date(row), show_part_number: show_part_number)
      placement = result.placement
      audit("vendor_order.placed", subject: placement, po_number: placement.po_number, part_number: placement.part_number,
            vendor_orders: placement.vendor_orders.map { |vo| { number: vo.number, vendor_id: vo.vendor_id, qty: vo.qty.to_s } })
      render json: { data: Serializers.vendor_order_placement(placement.reload), warnings: result.warnings }, status: :created
    rescue VendorOrders::Placer::Invalid => e
      render_error e.message, :unprocessable_content, details: e.details.presence
    end

    # The PDF a placement would create for one vendor (DRAFT, not saved): POST with the allocations and vendor_id.
    def preview
      row = order
      to_order = to_order(row)
      return render_error(DISPATCHED, :unprocessable_content) if dispatched?(to_order)

      pdf = VendorOrders::Placer.preview(row: row, allocations: params.permit(allocations: %i[vendor_id qty unit ship_date]).fetch(:allocations, []),
                                         user: current_user, vendor_id: params.require(:vendor_id), order_qty: to_order.to_order,
                                         ship_date: ship_date(row), show_part_number: show_part_number)
      send_data pdf, filename: "purchase-order-draft.pdf", type: "application/pdf", disposition: "inline"
    rescue VendorOrders::Placer::Invalid => e
      render_error e.message, :unprocessable_content
    end

    # The Intimation Letter the PO would come with for one vendor (DRAFT, not saved): POST with vendor_id.
    def preview_letter
      row = order
      product = Product.find_by(part_number: row.part_number)
      link = product&.vendor_products&.find_by(vendor_id: params.require(:vendor_id))
      return render_error("Choose a vendor linked to this part.", :unprocessable_content) unless link
      return render_error("#{link.vendor.name} has no Intimation Letter: it is only for vendors at the 0.1% GST rate.", :unprocessable_content) unless link.vendor.intimation_letter?

      send_data VendorOrders::IntimationLetter.preview(vendor: link.vendor), filename: "intimation-letter-draft.pdf",
                                                                            type: "application/pdf", disposition: "inline"
    end

    # The email to send a vendor with its generated PO (the app does not send it): { to, subject, body }.
    def email
      render json: { data: VendorOrders::EmailDraft.for_order(VendorOrder.find(params[:id])) }
    end

    # The saved Intimation Letter of a vendor order.
    def letter
      vendor_order = VendorOrder.find(params[:id])
      unless vendor_order.intimation_letter.attached? || vendor_order.vendor.intimation_letter?
        return render_error("This vendor has no Intimation Letter: it is only for vendors at the 0.1% GST rate.", :not_found)
      end

      send_data vendor_order.letter_document, filename: vendor_order.letter_file_name, type: "application/pdf",
                                              disposition: params[:download] == "1" ? "attachment" : "inline"
    end

    # The saved purchase order PDF of a vendor order.
    def pdf
      vendor_order = VendorOrder.find(params[:id])
      send_data vendor_order.pdf_document, filename: vendor_order.file_name, type: "application/pdf",
                                           disposition: params[:download] == "1" ? "attachment" : "inline"
    end

    # "Order placed" tick of a generated PO (the admin sent it to the vendor): PATCH { order_placed: true | false }.
    # Ticks (or clears) "Order placed" (sent to the vendor) or "Goods received" (the vendor's material at SASH Faridabad).
    def update
      order = VendorOrder.find(params[:id])
      if params.key?(:order_date)
        date = params[:order_date].presence && (Date.iso8601(params[:order_date].to_s) rescue nil)
        return render_error("Enter a valid order date.", :unprocessable_content) if params[:order_date].present? && date.nil?

        order.update!(order_date: date)
        audit("vendor_order.order_date_set", subject: order, number: order.number, order_date: date&.iso8601)
      elsif params.key?(:goods_received)
        received = ActiveModel::Type::Boolean.new.cast(params[:goods_received])
        order.update!(goods_received_at: received ? Time.current : nil, goods_received_by: received ? current_user : nil)
        audit(received ? "vendor_order.goods_received" : "vendor_order.goods_not_received", subject: order, number: order.number)
      else
        placed = ActiveModel::Type::Boolean.new.cast(params.require(:order_placed))
        order.update!(order_placed_at: placed ? Time.current : nil, order_placed_by: placed ? current_user : nil)
        audit(placed ? "vendor_order.marked_placed" : "vendor_order.unmarked_placed", subject: order, number: order.number)
      end
      render json: { data: Serializers.vendor_order(order) }
    end

    # POST /api/vendor_orders/:id/receipts { received_on, invoice_number, qty }: goods the vendor delivered (by hand; a
    # Purchase Received file adds them in bulk). Goods received is ticked once the receipts reach the Qty.
    def add_receipt
      order = VendorOrder.find(params[:id])
      date = (Date.iso8601(params[:received_on].to_s) rescue nil)
      qty = (BigDecimal(params[:qty].to_s) rescue nil)
      invoice = params[:invoice_number].to_s.squish
      problems = { received_on: ("Enter the date received." unless date), invoice_number: ("Enter the vendor invoice number." if invoice.empty?),
                   qty: ("Enter a Quantity above 0." unless qty&.positive?) }.compact
      return render_error(problems.values.join(" "), :unprocessable_content, details: problems.transform_values { |m| [ m ] }) if problems.any?

      VendorOrderReceipt.transaction do
        order.receipts.create!(received_on: date, invoice_number: invoice.first(255), qty: qty, created_by: current_user)
        order.sync_received!(current_user)
      end
      audit("vendor_order.receipt_added", subject: order, number: order.number, invoice_number: invoice, qty: qty.to_s("F"))
      render json: { data: Serializers.vendor_order(order.reload) }, status: :created
    end

    # DELETE /api/vendor_orders/:id/receipts/:receipt_id: a receipt entered by mistake (admin).
    def remove_receipt
      return render_error("Only an admin can remove a receipt.", :forbidden) unless current_user.admin?

      order = VendorOrder.find(params[:id])
      receipt = order.receipts.find(params[:receipt_id])
      VendorOrderReceipt.transaction do
        receipt.destroy!
        order.sync_received!(current_user)
      end
      audit("vendor_order.receipt_removed", subject: order, number: order.number, invoice_number: receipt.invoice_number)
      render json: { data: Serializers.vendor_order(order.reload) }
    end

    # Regenerate PO: rebuilds the saved PO (and Intimation Letter) from the current vendor, part and company details;
    # the PO number, date, quantity, price and Vendor Ship Due Date stay as placed.
    def regenerate
      order = VendorOrder.find(params[:id])
      order.regenerate_documents!
      audit("vendor_order.regenerated", subject: order, number: order.number, letter: order.intimation_letter.attached?)
      render json: { data: Serializers.vendor_order(order.reload) }
    end

    # DELETE /api/vendor_order_placements/:id: a user with Orders edit deletes a placed PO entered by mistake. The PO's
    # vendor orders, their saved PDFs (and Intimation Letters) and the placement are removed; the quantity it ordered is
    # freed to re-order. Refused once any goods have been received against it. Placements are immutable by default: a
    # session flag lets this one path through the database triggers.
    def destroy_placement
      return render_error("You need Orders edit access to delete a PO.", :forbidden) unless current_user.can?(:orders, :edit)

      placement = VendorOrderPlacement.includes(vendor_orders: :receipts).find_by(id: params[:id])
      return render_error("This PO was not found.", :not_found) unless placement

      if placement.vendor_orders.any? { |vo| vo.goods_received_at.present? || vo.receipts.exists? }
        return render_error("Cannot delete this PO: goods have already been received against it. Remove the receipts first.", :unprocessable_content)
      end

      # Captured before the rows are gone; logged only once the delete has succeeded.
      deleted = placement.vendor_orders.map { |vo| { number: vo.number, vendor_id: vo.vendor_id } }
      # The saved PDFs are purged only after the rows are gone: a file delete cannot be rolled back.
      files = placement.vendor_orders.flat_map { |vo| [ vo.pdf, vo.intimation_letter ].select(&:attached?).map(&:attachment) }

      VendorOrderPlacement.transaction do
        VendorOrderPlacement.connection.execute("SET LOCAL app.allow_po_delete = 'on'")
        placement.vendor_orders.each { |vo| vo.receipts.delete_all }
        # A plain relation, not `placement.vendor_orders.delete_all`: on a has_many without `dependent:` that nullifies
        # the foreign key (an UPDATE, which the lock trigger rightly refuses). These are real DELETEs, which the
        # session flag lets through; they skip readonly? and callbacks.
        VendorOrder.where(vendor_order_placement_id: placement.id).delete_all
        VendorOrderPlacement.where(id: placement.id).delete_all
      end
      files.each(&:purge)
      audit("vendor_order.placement_deleted", subject: placement, po_number: placement.po_number, part_number: placement.part_number,
            vendor_orders: deleted)
      render json: { data: { deleted: true } }
    end

    private

    # Whether to print the JX / Deere Part No. on the PO (the buyer's choice at placement; default shown).
    def show_part_number
      params.key?(:show_part_number) ? ActiveModel::Type::Boolean.new.cast(params[:show_part_number]) : true
    end

    # The order row, or (`manual=1`) the manual order, with this id.
    def order
      params[:manual] == "1" ? ManualOrder.active.find(params[:order_id]) : OrderRow.find(params[:order_id])
    end

    # The combined order this row starts (Orders::Combiner), if any.
    def combined_group(row)
      return nil unless row.is_a?(OrderRow)
      group = Orders::Combiner.call(row.upload_batch_id).groups[row.id]
      group if group&.combined?
    end

    # Order Qty: a combined order's total, else the row's Qty.
    def order_qty(row)
      combined_group(row)&.total || row.qty
    end

    # The Qty of the order still to make (VendorOrders::ToOrder): of its rows (a combined order's members), less what
    # SASH India has dispatched. The order's status marks are on this row's key (the combined order's first row).
    def to_order(row)
      VendorOrders::ToOrder.call(combined_group(row)&.members || [ row ], mark_key: VendorOrderPlacement.order_key(row))
    end

    # The order had a Qty and all of it is dispatched: nothing left to place.
    def dispatched?(to_order)
      to_order.qty.positive? && !to_order.to_order.positive?
    end

    # Ship Date of the order: a combined order's last Ship Date, else the row's.
    def ship_date(row)
      combined_group(row)&.ship_date || row.ship_date
    end

    def placements_for(row)
      VendorOrderPlacement.includes(:placed_by, vendor_orders: %i[vendor order_placed_by])
                          .where(order_key: VendorOrderPlacement.order_key(row)).order(:placed_at).to_a
    end
  end
end
