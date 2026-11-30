# Open "Vendor not found" issues of Purchase Received rows typed in the wrong columns (the part under Vendor Invoice
# No., the vendor's name under Part) become "Columns mixed up" issues, as VendorOrders::ReceivedImport now records
# them: their vendor ("64") is no vendor, so Choose vendor / Add as vendor must not be offered.
class MarkMixedColumnPurchaseIssues < ActiveRecord::Migration[8.1]
  def up
    PurchaseIssue.open.where(reason_kind: "vendor").joins(:vendor_po_import).where(vendor_po_imports: { kind: "received" }).find_each do |issue|
      data = issue.row_data
      invoice = data["invoice_number"].to_s.strip.upcase
      next if invoice.empty? || Product.exists?(part_number: data["part_number"]) || !Product.exists?(part_number: invoice)

      reason = "columns mixed up: Vendor Invoice No. \"#{data['invoice_number']}\" is a part, and Part \"#{data['part_number']}\" is not " \
               "(the vendor's name?). Correct the row in the file and upload it again."
      issue.update_columns(reason: reason, reason_kind: "columns",
                           fingerprint: PurchaseIssue.fingerprint_of("received", issue.business, data, reason))
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
