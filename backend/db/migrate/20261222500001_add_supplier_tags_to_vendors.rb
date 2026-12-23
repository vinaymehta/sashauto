# Client feedback 22 Dec 2026, point 11: a vendor's supplier tags, for suggesting suppliers per RFQ part. Commodity tags
# are RFQ commodity letters (RfqCommodity, e.g. H = Hardware), several per vendor; process tags are free words
# (Machining, Casting, Forging, Stamping, …). Both are edited on the Vendors page.
class AddSupplierTagsToVendors < ActiveRecord::Migration[8.1]
  def change
    change_table :vendors, bulk: true do |t|
      t.string :commodity_tags, array: true, null: false, default: []
      t.string :process_tags, array: true, null: false, default: []
    end
    add_index :vendors, :commodity_tags, using: :gin
  end
end
