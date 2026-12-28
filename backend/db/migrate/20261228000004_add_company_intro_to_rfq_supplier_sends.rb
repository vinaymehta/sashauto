# Supplier RFQ mail (client feedback 25 Dec 2026, point 8): the SASH company introduction goes only in the first email
# to a supplier (no earlier send to that vendor). Whether this send's email carried it is decided at "Review and send"
# and kept here, so the email built later by the job (after the sends are recorded, when the supplier is no longer new)
# reads the same as the preview. `eau` (already here) now holds the EAU the user chose to send, not always the part's.
class AddCompanyIntroToRfqSupplierSends < ActiveRecord::Migration[8.1]
  def change
    add_column :rfq_supplier_sends, :company_intro, :boolean, default: false, null: false
  end
end
