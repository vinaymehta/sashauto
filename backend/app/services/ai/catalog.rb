module Ai
  # What the AI assistant may read (the views of schema `ai`, CreateAiViews) and how each is described to the model.
  # A user is given only the views of the sections they can see (User#can?): Orders → the order data, uploads, changes,
  # status marks, vendor POs and invoices; Products → products and price changes; Vendors → vendors; vendor prices with
  # Products or Vendors. Users, passwords, the audit log and RFQ data are in no view.
  #
  # The descriptions are sent with every model call, so they are kept terse: short `about`, and a column note only where
  # the name alone is not clear enough to query it right (empty note = no bracket).
  module Catalog
    VIEWS = {
      "orders" => {
        sections: %w[orders],
        about: "Current Deere orders: latest completed upload per business (source upload) + manual orders. One row per PO+line+part+type+ship date.",
        columns: {
          "business" => "dtp | gmbh", "source" => "upload | manual", "upload_id" => "-> order_uploads",
          "po_number" => "", "po_line_number" => "", "part_number" => "Deere PN",
          "order_type" => "Firm | Order | Forecast", "ship_date" => "", "due_date" => "",
          "qty" => "pcs", "previous_qty" => "", "effective_qty" => "use for totals",
          "ship_to_location" => "", "commodity_type" => "", "unit" => "Deere plant", "plant_code" => "",
          "last_asn_qty" => "", "last_asn_date" => "", "last_receipt_qty" => "Deere received", "last_receipt_date" => "",
          "supplier_part_number" => "SASH PN in Deere's file",
          "firm_date" => "became Firm/Order; ageing from it; null for Forecast/manual",
          "status_mark" => "latest, rule 6; null = none"
        }
      },
      "order_uploads" => {
        sections: %w[orders],
        about: "Every Deere order file uploaded (per business + version), with its changes vs the previous one.",
        columns: {
          "upload_id" => "", "business" => "", "version_number" => "higher = newer", "status" => "completed | failed | processing | pending",
          "original_filename" => "", "uploaded_at" => "", "completed_at" => "", "row_count" => "",
          "new_row_count" => "", "missing_row_count" => "gone vs previous", "increase_count" => "qty up", "decrease_count" => "qty down",
          "unchanged_count" => "", "rescheduled_count" => "ship date moved", "address_change_count" => "", "moq_alert_count" => "",
          "is_latest" => "latest completed = current orders"
        }
      },
      "quantity_changes" => {
        sections: %w[orders],
        about: "Qty changes Deere made between two order-file versions (one row per changed order).",
        columns: { "business" => "", "upload_id" => "", "detected_at" => "",
                   "po_number" => "", "po_line_number" => "", "part_number" => "", "order_type" => "", "ship_date" => "",
                   "previous_ship_date" => "", "old_qty" => "", "new_qty" => "", "difference" => "new - old",
                   "direction" => "increase | decrease | new | removed", "ship_to_location" => "" }
      },
      "address_changes" => {
        sections: %w[orders],
        about: "Ship-to address changes between two order-file versions.",
        columns: { "business" => "", "upload_id" => "", "detected_at" => "", "po_number" => "", "part_number" => "", "order_type" => "",
                   "ship_date" => "", "old_address" => "", "new_address" => "" }
      },
      "moq_alerts" => {
        sections: %w[orders],
        about: "Orders below the part's MOQ, found when an order file was processed.",
        columns: { "business" => "", "upload_id" => "", "detected_at" => "", "po_number" => "", "part_number" => "", "order_type" => "",
                   "ship_date" => "", "qty" => "", "moq" => "", "firm_qty" => "", "po_issued_qty" => "",
                   "received_qty" => "", "new_alert" => "first seen in that upload", "sash_part" => "SASH PN", "description" => "" }
      },
      "status_marks" => {
        sections: %w[orders],
        about: "Every status mark set on an order (one row per order + step); orders.status_mark is the latest.",
        columns: { "business" => "", "kind" => "received | dispatched | inbound | outbound (rule 6)",
                   "po_number" => "", "po_line_number" => "", "part_number" => "", "order_type" => "", "ship_date" => "",
                   "delivered_on" => "date of the step", "invoice_number" => "SASH invoice (dispatched/outbound)", "note" => "", "marked_at" => "" }
      },
      "vendor_pos" => {
        sections: %w[orders],
        about: "POs SASH placed with vendors for Deere orders (app or uploaded vendor PO list).",
        columns: { "vendor_po" => "SASH's PO no. to the vendor", "vendor_name" => "", "business" => "", "po_number" => "Deere PO it is for",
                   "po_line_number" => "", "part_number" => "", "order_type" => "", "ship_date" => "",
                   "qty" => "ordered from vendor", "unit" => "", "unit_price" => "", "price_currency" => "",
                   "order_date" => "", "order_placed_at" => "marked placed", "goods_received_at" => "marked received in full",
                   "source" => "app | file", "received_qty" => "delivered so far", "created_at" => "" }
      },
      "vendor_po_receipts" => {
        sections: %w[orders],
        about: "What vendors delivered against SASH's vendor POs.",
        columns: { "vendor_po" => "", "vendor_name" => "", "po_number" => "Deere PO", "part_number" => "", "received_on" => "",
                   "invoice_number" => "vendor's invoice", "qty" => "", "rate" => "", "value" => "" }
      },
      "invoices" => {
        sections: %w[orders],
        about: "SASH invoices: kind india = SASH India export (in transit); inc = SASH Inc to Deere (delivered).",
        columns: { "kind" => "india | inc", "business" => "", "invoice_number" => "", "invoice_date" => "", "exporter" => "",
                   "total_qty" => "", "matched_qty" => "matched to orders", "unmatched_line_count" => "lines no order took", "uploaded_at" => "" }
      },
      "invoice_lines" => {
        sections: %w[orders],
        about: "Which orders each SASH invoice covered, and how much (one row per invoice + order).",
        columns: { "kind" => "india | inc", "business" => "", "invoice_number" => "", "invoice_date" => "", "po_number" => "",
                   "po_line_number" => "", "part_number" => "", "order_type" => "", "ship_date" => "", "order_qty" => "",
                   "qty" => "this invoice's qty for the order" }
      },
      "products" => {
        sections: %w[products],
        about: "SASH's parts (Products page): Deere PN to SASH PN, MOQ, pack size, Deere customer price.",
        columns: { "part_number" => "Deere PN", "sash_part" => "SASH PN", "vendor_part" => "",
                   "description" => "", "commodity_type" => "", "moq" => "pcs", "moq_sets" => "", "moq_text" => "",
                   "pack_size" => "pcs per pack", "customer_price" => "Deere price per 100 pcs, business currency",
                   "weight_kg" => "", "discontinued" => "", "created_at" => "" }
      },
      "price_changes" => {
        sections: %w[products],
        about: "Price change history (customer and vendor prices).",
        columns: { "part_number" => "", "kind" => "customer | vendor", "vendor_name" => "", "old_amount" => "", "new_amount" => "",
                   "old_set_amount" => "", "new_set_amount" => "", "currency" => "", "source" => "", "changed_at" => "" }
      },
      "vendors" => {
        sections: %w[vendors],
        about: "SASH's vendors (Vendors page).",
        columns: { "name" => "", "code" => "", "vendor_type" => "", "company_name" => "", "currency" => "", "payment_terms" => "",
                   "lead_days" => "lead time, days", "place_of_supply" => "", "gst_rate" => "", "portal_enabled" => "", "created_at" => "" }
      },
      "vendor_products" => {
        sections: %w[products vendors],
        about: "Which vendor makes which part, at what price and MOQ.",
        columns: { "vendor_name" => "", "part_number" => "Deere PN", "sash_part" => "", "vendor_part" => "", "description" => "",
                   "moq" => "", "moq_sets" => "", "moq_text" => "", "pack_size" => "", "price_amount" => "vendor price per pc",
                   "set_price_amount" => "", "price_currency" => "", "price_text" => "", "available_qty" => "vendor stock", "weight_kg" => "", "updated_at" => "" }
      }
    }.freeze

    module_function

    # The views this user may read.
    def views_for(user)
      VIEWS.select { |_, view| view[:sections].any? { |section| user.can?(section, "view") } }.keys
    end

    # The data description for the model's instructions: only the user's views, one view per paragraph and its columns on
    # one line (sent with every model call, so kept short).
    def describe(names)
      names.map do |name|
        view = VIEWS.fetch(name)
        cols = view[:columns].map { |col, note| note.present? ? "#{col} (#{note})" : col }.join("; ")
        "#{name}: #{view[:about]}\n#{cols}"
      end.join("\n\n")
    end
  end
end
