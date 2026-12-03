# AI assistant (Ask AI): the data it may read, as read-only views in their own schema `ai`. The assistant's SQL runs
# with search_path = ai, in a read-only transaction, and (when the database allows creating it) as the role
# sash_ai_reader, which may read these views and nothing else, so users, passwords, the audit log, RFQ data and any
# write are out of its reach. Ai::Catalog describes each view to the model; Ai::SqlRunner runs the queries.
#
# Each view is the data a page of the app shows: the current order data (latest completed upload per business, plus
# manual orders) with its Firm Date and latest status mark, uploads, quantity / address changes, MOQ alerts, status
# marks, vendor POs and their receipts, SASH invoices and their lines, products, price changes, vendors and vendor prices.
class CreateAiViews < ActiveRecord::Migration[8.1]
  # Order key of an order row / manual order, as VendorOrderPlacement.order_key and Orders::FirmDates.key_sql build it.
  def order_key(t)
    group = "encode(sha256(convert_to(concat_ws(chr(31), #{t}.po_number, #{t}.part_number, #{t}.order_type), 'UTF8')), 'hex')"
    "encode(sha256(convert_to(concat_ws(chr(31), #{group}, #{t}.po_line_number, to_char(#{t}.ship_date, 'YYYY-MM-DD')), 'UTF8')), 'hex')"
  end

  def manual_key(t)
    "encode(sha256(convert_to('manual' || chr(31) || #{t}.id::text, 'UTF8')), 'hex')"
  end

  def latest_mark(key)
    "(SELECT d.kind FROM order_deliveries d WHERE d.removed_at IS NULL AND d.order_key = #{key} " \
      "ORDER BY array_position(ARRAY['received','dispatched','inbound','outbound']::varchar[], d.kind) DESC LIMIT 1)"
  end

  def up
    execute "CREATE SCHEMA IF NOT EXISTS ai"

    execute <<~SQL
      CREATE VIEW ai.order_uploads AS
      SELECT b.id AS upload_id, b.business, b.version_number, b.status, b.original_filename, b.created_at AS uploaded_at,
             b.completed_at, b.row_count, b.new_row_count, b.missing_row_count, b.increase_count, b.decrease_count,
             b.unchanged_count, b.rescheduled_count, b.address_change_count, b.moq_alert_count,
             (b.id = (SELECT l.id FROM upload_batches l WHERE l.business = b.business AND l.status = 'completed'
                      ORDER BY l.version_number DESC LIMIT 1)) AS is_latest
      FROM upload_batches b
    SQL

    execute <<~SQL
      CREATE VIEW ai.orders AS
      SELECT b.business, 'upload'::text AS source, r.upload_batch_id AS upload_id, r.po_number, r.po_line_number,
             r.part_number, r.order_type, r.ship_date, r.due_date, r.qty, r.previous_qty, r.effective_qty,
             r.ship_to_location, r.commodity_type, r.unit, r.plant_code, r.last_asn_qty, r.last_asn_date,
             r.last_receipt_qty, r.last_receipt_date, r.supplier_part_number,
             f.firm_on AS firm_date, #{latest_mark(order_key('r'))} AS status_mark
      FROM order_rows r
      JOIN upload_batches b ON b.id = r.upload_batch_id
      LEFT JOIN order_firm_dates f ON f.order_key = #{order_key('r')}
      WHERE b.id IN (SELECT DISTINCT ON (business) id FROM upload_batches WHERE status = 'completed'
                     ORDER BY business, version_number DESC)
      UNION ALL
      SELECT m.business, 'manual'::text, NULL, m.po_number, m.po_line_number, m.part_number, m.order_type, m.ship_date,
             m.due_date, m.qty, m.previous_qty, m.effective_qty, m.ship_to_location, m.commodity_type, m.unit, m.plant_code,
             m.last_asn_qty, m.last_asn_date, m.last_receipt_qty, m.last_receipt_date, m.supplier_part_number,
             NULL::date, #{latest_mark(manual_key('m'))}
      FROM manual_orders m
      WHERE m.deleted_at IS NULL
    SQL

    execute <<~SQL
      CREATE VIEW ai.quantity_changes AS
      SELECT b.business, c.upload_batch_id AS upload_id, b.completed_at AS detected_at, c.po_number, c.po_line_number,
             c.part_number, c.order_type, c.ship_date, c.previous_ship_date, c.old_qty, c.new_qty, c.difference, c.direction,
             c.ship_to_location
      FROM quantity_changes c JOIN upload_batches b ON b.id = c.upload_batch_id
    SQL

    execute <<~SQL
      CREATE VIEW ai.address_changes AS
      SELECT b.business, c.upload_batch_id AS upload_id, b.completed_at AS detected_at, c.po_number, c.part_number,
             c.order_type, c.ship_date, c.old_address, c.new_address
      FROM address_changes c JOIN upload_batches b ON b.id = c.upload_batch_id
    SQL

    execute <<~SQL
      CREATE VIEW ai.moq_alerts AS
      SELECT b.business, a.upload_batch_id AS upload_id, b.completed_at AS detected_at, a.po_number, a.part_number,
             a.order_type, a.ship_date, a.qty, a.moq, a.firm_qty, a.po_issued_qty, a.received_qty, a.new_alert,
             a.sash_part, a.description
      FROM moq_alerts a JOIN upload_batches b ON b.id = a.upload_batch_id
    SQL

    execute <<~SQL
      CREATE VIEW ai.status_marks AS
      SELECT COALESCE(b.business, m.business) AS business, d.kind, d.po_number, d.po_line_number, d.part_number,
             d.order_type, d.ship_date, d.delivered_on, d.invoice_number, d.note, d.created_at AS marked_at
      FROM order_deliveries d
      LEFT JOIN order_rows r ON r.id = d.order_row_id
      LEFT JOIN upload_batches b ON b.id = r.upload_batch_id
      LEFT JOIN manual_orders m ON m.id = d.manual_order_id
      WHERE d.removed_at IS NULL
    SQL

    execute <<~SQL
      CREATE VIEW ai.vendor_pos AS
      SELECT o.number AS vendor_po, v.name AS vendor_name, COALESCE(b.business, m.business) AS business, p.po_number,
             p.po_line_number, p.part_number, p.order_type, p.ship_date, o.qty, o.unit, o.unit_price, o.price_currency,
             o.order_date, o.order_placed_at, o.goods_received_at, o.source,
             COALESCE((SELECT SUM(x.qty) FROM vendor_order_receipts x WHERE x.vendor_order_id = o.id), 0) AS received_qty,
             o.created_at
      FROM vendor_orders o
      JOIN vendors v ON v.id = o.vendor_id
      JOIN vendor_order_placements p ON p.id = o.vendor_order_placement_id
      LEFT JOIN upload_batches b ON b.id = p.upload_batch_id
      LEFT JOIN manual_orders m ON m.id = p.manual_order_id
    SQL

    execute <<~SQL
      CREATE VIEW ai.vendor_po_receipts AS
      SELECT o.number AS vendor_po, v.name AS vendor_name, p.po_number, p.part_number, x.received_on, x.invoice_number,
             x.qty, x.rate, x.value
      FROM vendor_order_receipts x
      JOIN vendor_orders o ON o.id = x.vendor_order_id
      JOIN vendors v ON v.id = o.vendor_id
      JOIN vendor_order_placements p ON p.id = o.vendor_order_placement_id
    SQL

    execute <<~SQL
      CREATE VIEW ai.invoices AS
      SELECT i.kind, i.business, i.invoice_number, i.invoice_date, i.exporter, i.total_qty, i.matched_qty,
             jsonb_array_length(COALESCE(i.unmatched_lines, '[]'::jsonb)) AS unmatched_line_count, i.created_at AS uploaded_at
      FROM invoices i WHERE i.removed_at IS NULL
    SQL

    execute <<~SQL
      CREATE VIEW ai.invoice_lines AS
      SELECT i.kind, i.business, i.invoice_number, i.invoice_date, a.po_number, a.po_line_number, a.part_number,
             a.order_type, a.ship_date, a.order_qty, a.qty
      FROM invoice_allocations a JOIN invoices i ON i.id = a.invoice_id
      WHERE i.removed_at IS NULL
    SQL

    execute <<~SQL
      CREATE VIEW ai.products AS
      SELECT p.part_number, p.sash_part, p.vendor_part, p.description, p.commodity_type, p.moq, p.moq_sets, p.moq_text,
             p.pack_size, p.customer_price, p.weight_kg, p.discontinued, p.created_at
      FROM products p
    SQL

    execute <<~SQL
      CREATE VIEW ai.price_changes AS
      SELECT p.part_number, c.kind, c.vendor_name, c.old_amount, c.new_amount, c.old_set_amount, c.new_set_amount,
             c.currency, c.source, c.created_at AS changed_at
      FROM price_changes c JOIN products p ON p.id = c.product_id
    SQL

    execute <<~SQL
      CREATE VIEW ai.vendors AS
      SELECT v.name, v.code, v.vendor_type, v.company_name, v.currency, v.payment_terms, v.lead_days, v.place_of_supply,
             v.gst_rate, v.portal_enabled, v.created_at
      FROM vendors v
    SQL

    execute <<~SQL
      CREATE VIEW ai.vendor_products AS
      SELECT v.name AS vendor_name, p.part_number, vp.sash_part, vp.vendor_part, vp.description, vp.moq, vp.moq_sets,
             vp.moq_text, vp.pack_size, vp.price_amount, vp.set_price_amount, vp.price_currency, vp.price_text,
             vp.available_qty, vp.weight_kg, vp.updated_at
      FROM vendor_products vp
      JOIN vendors v ON v.id = vp.vendor_id
      JOIN products p ON p.id = vp.product_id
    SQL

    create_reader_role
  end

  def down
    execute "DROP SCHEMA IF EXISTS ai CASCADE"
  end

  private

  # A role that may read the ai views and nothing else; the assistant's queries switch to it (Ai::SqlRunner). Needs the
  # CREATEROLE privilege: without it the migration goes on and the assistant relies on its other guards.
  def create_reader_role
    connection.transaction(requires_new: true) do
      execute <<~SQL
        DO $$ BEGIN
          IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'sash_ai_reader') THEN CREATE ROLE sash_ai_reader NOLOGIN; END IF;
        END $$;
      SQL
      execute "GRANT USAGE ON SCHEMA ai TO sash_ai_reader"
      execute "GRANT SELECT ON ALL TABLES IN SCHEMA ai TO sash_ai_reader"
      execute "GRANT sash_ai_reader TO CURRENT_USER"
    end
  rescue ActiveRecord::StatementInvalid => e
    say "sash_ai_reader not created (#{e.message.lines.first.strip}); the assistant uses its SQL checks and read-only transactions"
  end
end
