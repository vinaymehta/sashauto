# Placed vendor orders stay immutable by default (two BEFORE triggers). This opens one sanctioned path: an admin Delete
# PO. The triggers now let a DELETE through only when the session flag `app.allow_po_delete` is set to 'on' (the delete
# controller sets it with SET LOCAL inside its transaction); every other DELETE, and all UPDATE protections, stay exactly
# as before. Both triggers already fire BEFORE DELETE OR UPDATE, so no trigger definition changes are needed.
class AllowAdminPoDeletion < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL
      CREATE OR REPLACE FUNCTION reject_placement_change() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        IF TG_OP = 'DELETE' AND current_setting('app.allow_po_delete', true) = 'on' THEN
          RETURN OLD;
        END IF;
        IF TG_OP = 'UPDATE' AND OLD.vendor_po_import_id IS NOT NULL AND NEW.id = OLD.id AND NEW.order_key = OLD.order_key
           AND NEW.order_row_id IS NOT DISTINCT FROM OLD.order_row_id AND NEW.created_at = OLD.created_at THEN
          RETURN NEW;
        END IF;
        RAISE EXCEPTION '% on % is not allowed: historical records are immutable', TG_OP, TG_TABLE_NAME;
      END;
      $$;

      CREATE OR REPLACE FUNCTION reject_vendor_order_change() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        IF TG_OP = 'DELETE' AND current_setting('app.allow_po_delete', true) = 'on' THEN
          RETURN OLD;
        END IF;
        IF TG_OP = 'DELETE' OR NEW.id IS DISTINCT FROM OLD.id
           OR NEW.vendor_order_placement_id IS DISTINCT FROM OLD.vendor_order_placement_id
           OR NEW.vendor_id IS DISTINCT FROM OLD.vendor_id
           OR (OLD.source <> 'file' AND (NEW.number IS DISTINCT FROM OLD.number OR NEW.qty IS DISTINCT FROM OLD.qty))
           OR NEW.unit_price IS DISTINCT FROM OLD.unit_price
           OR NEW.price_currency IS DISTINCT FROM OLD.price_currency OR NEW.price_note IS DISTINCT FROM OLD.price_note
           OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
          RAISE EXCEPTION 'placed vendor orders are locked: % of the allocation is not allowed', TG_OP;
        END IF;
        RETURN NEW;
      END;
      $$;
    SQL
  end

  def down
    execute <<~SQL
      CREATE OR REPLACE FUNCTION reject_placement_change() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        IF TG_OP = 'UPDATE' AND OLD.vendor_po_import_id IS NOT NULL AND NEW.id = OLD.id AND NEW.order_key = OLD.order_key
           AND NEW.order_row_id IS NOT DISTINCT FROM OLD.order_row_id AND NEW.created_at = OLD.created_at THEN
          RETURN NEW;
        END IF;
        RAISE EXCEPTION '% on % is not allowed: historical records are immutable', TG_OP, TG_TABLE_NAME;
      END;
      $$;

      CREATE OR REPLACE FUNCTION reject_vendor_order_change() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        IF TG_OP = 'DELETE' OR NEW.id IS DISTINCT FROM OLD.id
           OR NEW.vendor_order_placement_id IS DISTINCT FROM OLD.vendor_order_placement_id
           OR NEW.vendor_id IS DISTINCT FROM OLD.vendor_id
           OR (OLD.source <> 'file' AND (NEW.number IS DISTINCT FROM OLD.number OR NEW.qty IS DISTINCT FROM OLD.qty))
           OR NEW.unit_price IS DISTINCT FROM OLD.unit_price
           OR NEW.price_currency IS DISTINCT FROM OLD.price_currency OR NEW.price_note IS DISTINCT FROM OLD.price_note
           OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
          RAISE EXCEPTION 'placed vendor orders are locked: % of the allocation is not allowed', TG_OP;
        END IF;
        RETURN NEW;
      END;
      $$;
    SQL
  end
end
