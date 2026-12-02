# RFQ module, SOP Parts D and E: the working sheet columns of each part (SASH PN, Deere shop link and image, online
# price and where it came from, and SASH's own MOQ / Price / Tooling Cost) and the commodity letters a new SASH PN is
# built with (a setting: one letter per commodity, decided by the part description's keywords; I and O never used).
class CreateRfqCommodities < ActiveRecord::Migration[8.1]
  # The SOP's draft list (Part E), with the words of a description that mean each commodity.
  SEED = [
    [ "B", "Blades (mulching, scraper, chopper)", %w[BLADE BLADES] ],
    [ "C", "Chisels", %w[CHISEL CHISELS] ],
    [ "D", "Discs (tillage, coulter, spherical)", %w[DISC DISCS DISK DISKS COULTER] ],
    [ "F", "Filters", %w[FILTER FILTERS] ],
    [ "G", "Knife guards", [ "KNIFE GUARD", "GUARD", "GUARDS" ] ],
    [ "L", "Chains (roller, link, gatherer)", %w[CHAIN CHAINS] ],
    [ "S", "Sweeps", %w[SWEEP SWEEPS] ],
    [ "W", "Wheels", %w[WHEEL WHEELS] ]
  ].freeze

  def up
    create_table :rfq_commodities do |t|
      t.string :letter, null: false, limit: 1
      t.string :name, null: false
      t.string :keywords, array: true, null: false, default: []
      t.timestamps
    end
    add_index :rfq_commodities, :letter, unique: true
    add_check_constraint :rfq_commodities, "letter ~ '^[A-HJ-NP-Z]$'", name: "rfq_commodities_letter_valid"

    change_table :rfq_lines, bulk: true do |t|
      t.string :commodity_letter, limit: 1
      t.boolean :commodity_manual, null: false, default: false
      t.string :sash_pn
      t.string :sash_pn_source
      t.text :sash_pn_note
      t.string :shop_url
      t.string :shop_description
      t.datetime :shop_checked_at
      t.decimal :online_price, precision: 15, scale: 4
      t.string :price_currency, limit: 3
      t.string :price_source
      t.text :price_note
      t.references :price_entered_by, foreign_key: { to_table: :users }
      t.datetime :price_entered_at
      t.decimal :sash_moq, precision: 15, scale: 3
      t.decimal :sash_price, precision: 15, scale: 4
      t.decimal :sash_tooling_cost, precision: 15, scale: 2
    end
    add_index :rfq_lines, :sash_pn
    add_check_constraint :rfq_lines, "sash_pn_source IS NULL OR sash_pn_source IN ('product', 'rule', 'manual')", name: "rfq_lines_sash_pn_source_valid"
    add_check_constraint :rfq_lines, "price_source IS NULL OR price_source IN ('deere_shop', 'rdo', 'aftermarket', 'other_country')", name: "rfq_lines_price_source_valid"

    now = Time.current
    SEED.each do |letter, name, keywords|
      execute ActiveRecord::Base.sanitize_sql_array([
        "INSERT INTO rfq_commodities (letter, name, keywords, created_at, updated_at) VALUES (?, ?, ARRAY[?]::varchar[], ?, ?)", letter, name, keywords, now, now
      ])
    end
  end

  def down
    remove_check_constraint :rfq_lines, name: "rfq_lines_price_source_valid"
    remove_check_constraint :rfq_lines, name: "rfq_lines_sash_pn_source_valid"
    remove_index :rfq_lines, :sash_pn
    change_table :rfq_lines, bulk: true do |t|
      t.remove_references :price_entered_by, foreign_key: { to_table: :users }
      t.remove :commodity_letter, :commodity_manual, :sash_pn, :sash_pn_source, :sash_pn_note, :shop_url, :shop_description, :shop_checked_at,
               :online_price, :price_currency, :price_source, :price_note, :price_entered_at, :sash_moq, :sash_price, :sash_tooling_cost
    end
    drop_table :rfq_commodities
  end
end
