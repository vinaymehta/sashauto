# RFQ working sheet: when the online price of a part was last looked up on the Deere shop (Rfqs::ShopPrice, whether it
# found a price or not), and who last typed SASH's own MOQ / Price / Tooling Cost of the part, and when.
class AddPriceLookupAndSashEntryToRfqLines < ActiveRecord::Migration[8.1]
  def change
    change_table :rfq_lines, bulk: true do |t|
      t.datetime :price_looked_up_at
      t.references :sash_entered_by, foreign_key: { to_table: :users }
      t.datetime :sash_entered_at
    end
  end
end
