# Client feedback 22 Dec 2026, point 11: every time an RFQ part goes to a supplier ("Send to suppliers" on the working
# sheet): the part, the vendor, who sent it and when, and what went (SASH PN, EAU and the sanitised drawings' names).
# One email per supplier per send: its rows share `batch`.
class CreateRfqSupplierSends < ActiveRecord::Migration[8.1]
  def change
    create_table :rfq_supplier_sends do |t|
      t.references :rfq_line, null: false, foreign_key: { on_delete: :cascade }
      t.references :vendor, null: false, foreign_key: true
      t.references :sent_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.datetime :sent_at, null: false
      t.string :batch, null: false
      t.string :sash_pn, null: false
      t.string :category
      t.decimal :eau, precision: 15, scale: 3
      t.string :unit
      t.jsonb :files, null: false, default: []
      t.string :recipients, null: false
      t.timestamps
    end
    add_index :rfq_supplier_sends, :batch
    add_index :rfq_supplier_sends, %i[vendor_id sent_at]
  end
end
