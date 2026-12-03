module Ai
  # What the AI assistant may read (the views of schema `ai`, CreateAiViews) and how each is described to the model.
  # A user is given only the views of the sections they can see (User#can?): Orders → the order data, uploads, changes,
  # status marks, vendor POs and invoices; Products → products and price changes; Vendors → vendors; vendor prices with
  # Products or Vendors. Users, passwords, the audit log and RFQ data are in no view.
  module Catalog
    VIEWS = {
      "orders" => {
        sections: %w[orders],
        about: "The current Deere order data, as the Orders page shows it: every row of the latest completed upload of each business " \
               "(source 'upload') plus orders added by hand (source 'manual'). One row per delivery: PO + PO line + part + type + ship date.",
        columns: {
          "business" => "dtp (SASH India for Deere Wood Dale, US) or gmbh (Deere Faridabad / GMBH)",
          "source" => "upload | manual", "upload_id" => "the upload the row comes from (order_uploads.upload_id)",
          "po_number" => "Deere PO number", "po_line_number" => "PO line", "part_number" => "Deere part number (JX…)",
          "order_type" => "Firm | Order | Forecast (Forecast is not a confirmed order)", "ship_date" => "date Deere wants it shipped",
          "due_date" => "due date in Deere's file", "qty" => "quantity in Deere's file (pcs)", "previous_qty" => "previous quantity in Deere's file",
          "effective_qty" => "quantity the app counts (qty, or the best known when the file has none): use this for totals",
          "ship_to_location" => "delivery address / location", "commodity_type" => "Deere commodity", "unit" => "Deere unit / plant name",
          "plant_code" => "Deere plant code", "last_asn_qty" => "qty of Deere's last ASN", "last_asn_date" => "date of the last ASN",
          "last_receipt_qty" => "qty Deere last received", "last_receipt_date" => "date Deere last received",
          "supplier_part_number" => "SASH's part number in Deere's file",
          "firm_date" => "the day SASH received the order as Firm/Order (ageing counts from it); null for Forecast and manual orders",
          "status_mark" => "latest status set in the app: received (at SASH Faridabad) → dispatched (from Faridabad) → inbound (at SASH US) → outbound (delivered to Deere); null = none yet"
        }
      },
      "order_uploads" => {
        sections: %w[orders],
        about: "Every Deere order file uploaded (one per business and version) with what changed against the previous version.",
        columns: {
          "upload_id" => "id", "business" => "dtp | gmbh", "version_number" => "version (higher is newer)", "status" => "completed | failed | processing | pending",
          "original_filename" => "file name", "uploaded_at" => "when uploaded", "completed_at" => "when processed",
          "row_count" => "order rows", "new_row_count" => "rows new against the previous version", "missing_row_count" => "rows gone",
          "increase_count" => "quantity increases", "decrease_count" => "quantity decreases", "unchanged_count" => "unchanged rows",
          "rescheduled_count" => "ship dates moved", "address_change_count" => "address changes", "moq_alert_count" => "MOQ alerts",
          "is_latest" => "true for the latest completed upload of its business (the current order data)"
        }
      },
      "quantity_changes" => {
        sections: %w[orders],
        about: "Quantity changes Deere made between two versions of the order file (one row per changed order).",
        columns: { "business" => "dtp | gmbh", "upload_id" => "upload that showed the change", "detected_at" => "when that upload was processed",
                   "po_number" => "", "po_line_number" => "", "part_number" => "", "order_type" => "", "ship_date" => "new ship date",
                   "previous_ship_date" => "ship date before", "old_qty" => "", "new_qty" => "", "difference" => "new - old",
                   "direction" => "increase | decrease | new | removed", "ship_to_location" => "" }
      },
      "address_changes" => {
        sections: %w[orders],
        about: "Ship-to address changes Deere made between two versions of the order file.",
        columns: { "business" => "", "upload_id" => "", "detected_at" => "", "po_number" => "", "part_number" => "", "order_type" => "",
                   "ship_date" => "", "old_address" => "", "new_address" => "" }
      },
      "moq_alerts" => {
        sections: %w[orders],
        about: "Orders whose quantity is below the part's MOQ (minimum order quantity), found when an order file was processed.",
        columns: { "business" => "", "upload_id" => "", "detected_at" => "", "po_number" => "", "part_number" => "", "order_type" => "",
                   "ship_date" => "", "qty" => "order qty", "moq" => "the part's MOQ", "firm_qty" => "", "po_issued_qty" => "",
                   "received_qty" => "", "new_alert" => "true when first seen in that upload", "sash_part" => "SASH part number",
                   "description" => "part description" }
      },
      "status_marks" => {
        sections: %w[orders],
        about: "Every status mark set on an order (one row per order and step); orders.status_mark is the latest.",
        columns: { "business" => "", "kind" => "received (at SASH Faridabad) | dispatched (from Faridabad) | inbound (at SASH US) | outbound (delivered to Deere)",
                   "po_number" => "", "po_line_number" => "", "part_number" => "", "order_type" => "", "ship_date" => "",
                   "delivered_on" => "date of the step", "invoice_number" => "SASH invoice number (dispatched / outbound)",
                   "note" => "", "marked_at" => "when it was set" }
      },
      "vendor_pos" => {
        sections: %w[orders],
        about: "Purchase orders SASH placed with its vendors for Deere orders (generated in the app or from an uploaded vendor PO list).",
        columns: { "vendor_po" => "SASH's PO number to the vendor", "vendor_name" => "", "business" => "", "po_number" => "Deere PO it is for",
                   "po_line_number" => "", "part_number" => "", "order_type" => "", "ship_date" => "Deere ship date",
                   "qty" => "qty ordered from the vendor", "unit" => "", "unit_price" => "price per unit", "price_currency" => "",
                   "order_date" => "date of the vendor PO", "order_placed_at" => "when marked placed", "goods_received_at" => "when marked received in full",
                   "source" => "app | file", "received_qty" => "qty the vendor delivered so far (sum of vendor_po_receipts)", "created_at" => "" }
      },
      "vendor_po_receipts" => {
        sections: %w[orders],
        about: "What vendors delivered against SASH's vendor POs (from Purchase Received files or entered by hand).",
        columns: { "vendor_po" => "", "vendor_name" => "", "po_number" => "Deere PO", "part_number" => "", "received_on" => "date received",
                   "invoice_number" => "vendor's invoice number", "qty" => "", "rate" => "", "value" => "" }
      },
      "invoices" => {
        sections: %w[orders],
        about: "SASH invoices uploaded in the app: kind india = SASH India export invoice (dispatched from India, in transit); " \
               "kind inc = SASH Inc invoice to John Deere (delivered to Deere).",
        columns: { "kind" => "india | inc", "business" => "", "invoice_number" => "", "invoice_date" => "", "exporter" => "",
                   "total_qty" => "qty on the invoice", "matched_qty" => "qty matched to orders", "unmatched_line_count" => "lines no order took",
                   "uploaded_at" => "" }
      },
      "invoice_lines" => {
        sections: %w[orders],
        about: "Which orders each SASH invoice covered and how much (one row per invoice and order).",
        columns: { "kind" => "india | inc", "business" => "", "invoice_number" => "", "invoice_date" => "", "po_number" => "",
                   "po_line_number" => "", "part_number" => "", "order_type" => "", "ship_date" => "", "order_qty" => "the order's qty",
                   "qty" => "qty of this invoice for the order" }
      },
      "products" => {
        sections: %w[products],
        about: "SASH's parts (Products page): Deere part number to SASH part number, MOQ, pack size and Deere customer price.",
        columns: { "part_number" => "Deere part number", "sash_part" => "SASH part number (e.g. SA-2015)", "vendor_part" => "",
                   "description" => "", "commodity_type" => "", "moq" => "minimum order quantity (pcs)", "moq_sets" => "", "moq_text" => "",
                   "pack_size" => "pcs per pack", "customer_price" => "Deere price per 100 pcs, in the business currency",
                   "weight_kg" => "", "discontinued" => "", "created_at" => "" }
      },
      "price_changes" => {
        sections: %w[products],
        about: "History of price changes (customer price, vendor prices).",
        columns: { "part_number" => "", "kind" => "customer | vendor", "vendor_name" => "", "old_amount" => "", "new_amount" => "",
                   "old_set_amount" => "", "new_set_amount" => "", "currency" => "", "source" => "", "changed_at" => "" }
      },
      "vendors" => {
        sections: %w[vendors],
        about: "SASH's vendors (Vendors page).",
        columns: { "name" => "", "code" => "", "vendor_type" => "", "company_name" => "", "currency" => "", "payment_terms" => "",
                   "lead_days" => "lead time in days", "place_of_supply" => "", "gst_rate" => "", "portal_enabled" => "", "created_at" => "" }
      },
      "vendor_products" => {
        sections: %w[products vendors],
        about: "Which vendor makes which part, at what price and MOQ.",
        columns: { "vendor_name" => "", "part_number" => "Deere part number", "sash_part" => "", "vendor_part" => "", "description" => "",
                   "moq" => "", "moq_sets" => "", "moq_text" => "", "pack_size" => "", "price_amount" => "vendor price per piece",
                   "set_price_amount" => "", "price_currency" => "", "price_text" => "", "available_qty" => "vendor stock", "weight_kg" => "",
                   "updated_at" => "" }
      }
    }.freeze

    module_function

    # The views this user may read.
    def views_for(user)
      VIEWS.select { |_, view| view[:sections].any? { |section| user.can?(section, "view") } }.keys
    end

    # The data description for the model's instructions: only the user's views.
    def describe(names)
      names.map do |name|
        view = VIEWS.fetch(name)
        cols = view[:columns].map { |col, note| note.present? ? "  - #{col}: #{note}" : "  - #{col}" }.join("\n")
        "### #{name}\n#{view[:about]}\n#{cols}"
      end.join("\n\n")
    end
  end
end
