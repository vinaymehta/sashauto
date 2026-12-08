# The buyer's choice at Generate PO: print the JX / Deere Part No. on the PO PDF or hide it (default shown). Kept on the
# placement so a Regenerate PO keeps the same choice.
class AddShowPartNumberToVendorOrderPlacements < ActiveRecord::Migration[8.1]
  def change
    add_column :vendor_order_placements, :show_part_number, :boolean, null: false, default: true
  end
end
