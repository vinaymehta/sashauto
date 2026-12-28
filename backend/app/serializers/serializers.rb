# Plain JSON shapes for the API. Quantities are serialized as strings to keep decimal precision.
module Serializers
  module_function

  def user(user)
    user.slice(:id, :name, :email, :role, :active, :must_change_password, :last_login_at, :last_login_ip, :created_at)
        .merge(permissions: user.effective_permissions, orders_columns: user.orders_columns, table_columns: user.table_columns, deere_sync_alerts: user.deere_sync_alerts?, rfq_access: user.rfq_access?, rfq_reminders: user.rfq_reminders?,
               assistant_access: user.assistant_access?, manages_access: user.manages_access?,
               assistant: user.assistant_access? && AppConfig.ai_assistant_enabled? && Ai::Catalog.views_for(user).any?)
  end

  def qty(value)
    return nil if value.nil?
    number = value.to_d
    number.frac.zero? ? number.to_i.to_s : number.to_s("F")
  end

  def upload_batch(batch, detail: false)
    data = {
      id: batch.id, version: batch.version_number, status: batch.status, business: batch.business,
      original_filename: batch.original_filename, byte_size: batch.byte_size,
      uploaded_by: batch.uploaded_by&.name, uploaded_at: batch.created_at, completed_at: batch.completed_at,
      failed_at: batch.failed_at, row_count: batch.row_count,
      change_count: batch.completed? && batch.previous_upload_batch_id ? batch.quantity_change_count : nil,
      error_message: batch.error_message
    }
    return data unless detail

    data.merge(
      file_sha256: batch.file_sha256, storage_key: batch.file.attached? ? batch.file.blob.key : nil,
      previous_version: batch.previous_upload_batch&.version_number,
      error_code: batch.error_code, warnings: batch.warnings,
      problem_count: batch.validation_errors.size,
      problem_columns: batch.validation_errors.group_by { |e| e["column"] || "_none" }.transform_values(&:size),
      stats: batch.slice(:source_row_count, :row_count, :duplicate_rows_merged, :unknown_quantity_count, :compared_count,
                         :increase_count, :decrease_count, :unchanged_count, :new_row_count, :missing_row_count, :rescheduled_count,
                         :address_change_count, :moq_alert_count),
      emails: upload_emails(batch)
    )
  end

  EMAIL_ORDER = %w[quantity_changes address_changes moq_alerts ship_to_alerts ageing].freeze

  # Every email sent for an upload: one per alert kind, plus the ageing digest (the silent baseline
  # run is not an email).
  def upload_emails(batch)
    digests = batch.ageing_digests.reject { |d| d.status == "skipped" }
    (batch.notifications.map { |n| email(n, n.kind, n.count) } + digests.map { |d| email(d, "ageing", d.row_count) })
      .sort_by { |e| EMAIL_ORDER.index(e[:kind]) || EMAIL_ORDER.size }
  end

  def email(record, kind, count)
    record.slice(:id, :status, :recipients, :subject, :attempts, :last_error, :last_attempt_at, :sent_at, :provider_message_id)
          .merge(kind: kind, count: count)
  end

  def quantity_change(change)
    change.slice(:id, :po_number, :po_line_number, :part_number, :commodity_type, :order_type, :ship_date,
                 :ship_to_location, :direction, :previous_ship_date)
          .merge(old_qty: qty(change.old_qty), new_qty: qty(change.new_qty), difference: qty(change.difference))
  end

  def price_change(change)
    change.slice(:id, :kind, :vendor_name, :currency, :source, :created_at)
          .merge(old_amount: qty(change.old_amount), new_amount: qty(change.new_amount),
                 old_set_amount: qty(change.old_set_amount), new_set_amount: qty(change.new_set_amount),
                 changed_by: change.changed_by&.name, upload: change.upload_batch&.original_filename)
  end

  def vendor(vendor, product_count: nil)
    vendor.slice(:id, :name, :code, :vendor_type, :salutation, :first_name, :last_name, :company_name, :email, :phone, :mobile,
                 :language, :address, :gst, :gst_treatment, :place_of_supply, :pan, :tax_preference, :currency, :payment_terms,
                 :lead_days, :tax_officer_address, :portal_enabled, :remarks, :commodity_tags, :commodity_auto, :process_tags,
                 :created_at, :updated_at)
          .merge(gst_rate: qty(vendor.gst_rate), product_count: product_count || (vendor.has_attribute?(:product_count) ? vendor[:product_count] : vendor.vendor_products.count),
                 available_count: vendor.has_attribute?(:available_count) ? vendor[:available_count] : vendor.vendor_products.where("available_qty > 0").count)
  end

  def vendor_order_placement(placement)
    placement.slice(:id, :po_number, :po_line_number, :part_number, :order_type, :ship_date, :due_date, :placed_at)
             .merge(order_qty: qty(placement.order_qty), ordered_qty: qty(placement.ordered), moq: qty(placement.moq),
                    placed_by: placement.placed_by&.name,
                    vendor_orders: placement.vendor_orders.map { |vo| vendor_order(vo) })
  end

  def order_delivery(delivery)
    delivery.slice(:id, :kind, :delivered_on, :note, :invoice_number, :invoice_lines, :created_at)
            .merge(label: delivery.label, marked_by: delivery.marked_by&.name)
  end

  def vendor_order(order)
    order.slice(:id, :number, :vendor_id, :ship_date, :order_placed_at, :goods_received_at, :source, :order_date, :created_at)
         .merge(received_qty: qty(order.receipts.sum(:qty)))
         .merge(vendor_name: order.vendor.name, order_placed_by: order.order_placed_by&.name, goods_received_by: order.goods_received_by&.name, qty: qty(order.qty), unit: order.unit, price_amount: qty(order.unit_price),
                price_currency: order.price_currency, price_note: order.price_note,
                # An Intimation Letter comes with the PO (a vendor at the 0.1% GST rate, or one saved before that rule).
                intimation_letter: order.intimation_letter.attached? || order.vendor.intimation_letter?)
  end

  def product_vendor(item)
    { id: item.id, vendor_id: item.vendor_id, vendor_name: item.vendor.name, pack_size: item.pack_size,
      price_amount: qty(item.price_amount), set_price_amount: qty(item.set_price_amount),
      moq: qty(item.moq), moq_sets: qty(item.moq_sets), moq_text: item.moq_text, price_currency: item.price_currency,
      price_note: item.price_note, price_text: item.price_text, available_qty: qty(item.available_qty),
      lead_days: item.vendor.lead_days, intimation_letter: item.vendor.intimation_letter? }
  end

  def vendor_product(item)
    item.slice(:id, :vendor_id, :product_id, :sash_part, :vendor_part, :description, :price_currency, :price_note, :moq_text,
               :price_text, :updated_at)
        .merge(part_number: item.product.part_number, commodity_type: item.product.commodity_type,
               pack_size: item.pack_size, moq: qty(item.moq), moq_sets: qty(item.moq_sets), weight_kg: qty(item.weight_kg),
               price_amount: qty(item.price_amount), set_price_amount: qty(item.set_price_amount),
               available_qty: qty(item.available_qty), vendor_name: item.vendor.name)
  end

  # `per_part`: a part's balance still to order (qty) from its Firm Qty less PO issued; otherwise one order (an upload
  # before the per-part check, or a manual order).
  def moq_alert(alert)
    alert.slice(:id, :po_number, :part_number, :order_type, :ship_date, :description, :sash_part)
         .merge(qty: qty(alert.qty), moq: qty(alert.moq), firm_qty: qty(alert.firm_qty), po_issued_qty: qty(alert.po_issued_qty),
                received_qty: qty(alert.received_qty), per_part: !alert.firm_qty.nil?, manual: !alert.manual_order_id.nil?)
  end

  def address_change(change)
    change.slice(:id, :po_number, :part_number, :order_type, :ship_date, :old_address, :new_address)
  end

  def snapshot_row(row)
    row.slice(:id, :ship_to_location, :order_type, :po_number, :po_line_number, :part_number, :ship_date,
              :commodity_type, :quantity_source, :current_release_number, :source_row_numbers)
       .merge(qty: qty(row.qty), previous_qty: qty(row.previous_qty), effective_qty: qty(row.effective_qty))
  end

  ORDER_ROW_FIELDS = %i[id order_type due_date ship_date unit plant_code po_number po_line_number part_number
                        commodity_type last_asn_date last_receipt_date last_packing_list_number crossdock_location
                        ship_to_location dock_number supplier_part_number last_released_date last_updated_date
                        quantity_source].freeze

  def order_row(row, source: false)
    data = row.slice(*ORDER_ROW_FIELDS).merge(
      qty: qty(row.qty), previous_qty: qty(row.previous_qty),
      last_asn_qty: qty(row.last_asn_qty), last_receipt_qty: qty(row.last_receipt_qty)
    )
    if row.is_a?(OrderRow)
      data[:history_count] = row.group_row_count - 1
      data[:source_row_number] = row.source_row_number
      data[:source_data] = row.source_data if source
      # Rows of the Orders list can be manual orders (see OrdersController#dataset).
      data[:manual] = row.has_attribute?(:manual) && row[:manual] ? true : false
      # Kept on the Orders page because of a delivery mark, though no longer in the latest upload.
      data[:kept] = row.has_attribute?(:kept) && row[:kept] ? true : false
      # The day of the old Deere file a kept row comes from (Orders → File column).
      data[:file_day] = data[:kept] ? UploadBatch.completed_day(row.upload_batch_id) : nil
      # Shipped somewhere other than its business's default Ship To (Orders::ShipTo). The Orders list selects the
      # business with the row; elsewhere it comes from the upload.
      business = row.has_attribute?(:business) ? row[:business] : row.upload_batch&.business
      data[:other_ship_to] = Orders::ShipTo.other?(row.source_data, Orders::ShipTo.default_key(business || "dtp"))
    elsif row.is_a?(ManualOrder)
      data.merge!(history_count: 0, source_row_number: nil, manual: true)
      data[:source_data] = row.source_data if source
    end
    data
  end

  # `vendors` (the product's vendor parts, loaded): adds how many vendors supply it, the lowest vendor price per piece
  # (with its currency and vendor) and the pieces vendors have available, for the Products list.
  def product(product, open_conflicts: [], vendors: nil)
    data = product.slice(:id, :part_number, :commodity_type, :source, :sash_part, :vendor_part, :description, :moq_text, :discontinued,
                         :created_at, :updated_at)
                  .merge(pack_size: product.pack_size, moq: qty(product.moq), moq_sets: qty(product.moq_sets), weight_kg: qty(product.weight_kg),
                         customer_price: qty(product.customer_price), customer_currency: AppConfig.business_currency("dtp"))
                  .merge(open_conflicts: open_conflicts.map { |c| product_conflict(c) }, images: product_images(product))
    return data unless vendors

    best = vendors.select(&:price_amount).min_by(&:price_amount)
    data.merge(vendor_count: vendors.size, available_qty: qty(vendors.filter_map(&:available_qty).then { |q| q.any? ? q.sum : nil }),
               best_vendor_price: best && { amount: qty(best.price_amount), currency: best.price_currency, vendor: best.vendor.name, vendor_id: best.vendor_id })
  end

  # A part's photos (oldest first): id, file name and the address that serves it (ProductImagesController#show).
  # Part Number => { product_id, image_url (first photo), images } of the parts that have a product, for thumbnails.
  def part_images(parts)
    Product.with_attached_images.where(part_number: parts.compact.uniq).to_h do |product|
      images = product_images(product)
      [ product.part_number, { product_id: product.id, image_url: images.first&.dig(:url), images: images } ]
    end
  end

  def product_images(product)
    product.images.sort_by(&:created_at).map do |image|
      { id: image.id, filename: image.filename.to_s, url: "/api/products/#{product.id}/images/#{image.id}" }
    end
  end

  def import_issue(issue)
    issue.slice(:id, :filename, :excel_row, :kind, :field, :message, :row_data, :status, :resolution, :created_at, :resolved_at)
         .merge(imported_by: issue.imported_by&.name, resolved_by: issue.resolved_by&.name,
                part_number: issue.row_data["part_number"], vendor_name: issue.row_data["vendor_name"],
                vendor_id: issue.vendor_product&.vendor_id, product_id: issue.product_id,
                has_part: issue.vendor_product_id.present? || issue.product_id.present?,
                # Vendor details rows: the file ("details" / "tax_officer"), Vendor Code and the vendors to offer first.
                source: issue.row_data["source"], vendor_code: issue.row_data["vendor_code"],
                candidates: Vendor.where(id: Array(issue.row_data["candidate_ids"])).order(:name).map { |v| { id: v.id, name: v.name, code: v.code } })
  end

  def product_conflict(conflict)
    conflict.slice(:id, :product_id, :existing_commodity_type, :incoming_commodity_type, :status, :resolution,
                   :resolved_at, :created_at)
            .merge(version: conflict.upload_batch&.version_number, uploaded_at: conflict.upload_batch&.completed_at)
  end
end
