# Client feedback 22 Dec 2026, point 12: the supplier SASH's Price of an RFQ part is based on (picked on the working
# sheet next to Price), shown with the part's last quote when Deere asks for the same part again.
class AddQuotedVendorToRfqLines < ActiveRecord::Migration[8.1]
  def change
    add_reference :rfq_lines, :quoted_vendor, foreign_key: { to_table: :vendors, on_delete: :nullify }
  end
end
