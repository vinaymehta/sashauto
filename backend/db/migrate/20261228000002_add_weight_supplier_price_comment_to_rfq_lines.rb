# RFQ working sheet, client feedback 25 Dec 2026:
# - point 1: the weight of each part with where it came from (website name and link). Filled from the Deere shop by the
#   shop lookup (weight_entered_by empty) or typed by a person when the shop has none; weight_at is when either happened.
# - point 2: the price the supplier quoted (next to SASH's own Price) and a free-text internal comment per part, each
#   with who last saved it and when.
class AddWeightSupplierPriceCommentToRfqLines < ActiveRecord::Migration[8.1]
  def change
    change_table :rfq_lines, bulk: true do |t|
      t.decimal :weight, precision: 12, scale: 4
      t.string :weight_unit, limit: 3
      t.string :weight_source
      t.string :weight_url
      t.references :weight_entered_by, foreign_key: { to_table: :users }
      t.datetime :weight_at
      t.decimal :supplier_price, precision: 15, scale: 4
      t.string :supplier_price_currency, limit: 3
      t.references :supplier_price_by, foreign_key: { to_table: :users }
      t.datetime :supplier_price_at
      t.text :internal_comment
      t.references :internal_comment_by, foreign_key: { to_table: :users }
      t.datetime :internal_comment_at
    end
  end
end
