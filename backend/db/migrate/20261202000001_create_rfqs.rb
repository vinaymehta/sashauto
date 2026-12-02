# RFQ module (SOP "JDSN RFQ Download, RFQ Preparation and Drawing Sanitisation", Part A and the tracker of Part C):
# the open John Deere RFQs of SASH India and SASH Inc from each JDSN RFQ dump (rfq_dumps: one per entity and download
# or upload), and who may see the module at all (users.rfq_access: only the people named in the SOP, admins included only
# when ticked, because Deere drawings and standards must not be visible to anyone else).
class CreateRfqs < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :rfq_access, :boolean, null: false, default: false

    create_table :rfq_dumps do |t|
      t.string :entity, null: false
      t.string :source, null: false
      t.string :original_filename, null: false
      t.integer :rows_count, null: false, default: 0
      t.integer :rfqs_count, null: false, default: 0
      t.integer :new_count, null: false, default: 0
      t.integer :due_changed_count, null: false, default: 0
      t.integer :closed_count, null: false, default: 0
      t.references :uploaded_by, foreign_key: { to_table: :users }
      t.timestamps
    end
    add_index :rfq_dumps, %i[entity created_at]
    add_check_constraint :rfq_dumps, "entity IN ('india', 'inc')", name: "rfq_dumps_entity_valid"
    add_check_constraint :rfq_dumps, "source IN ('jdsn', 'upload')", name: "rfq_dumps_source_valid"

    create_table :rfqs do |t|
      t.string :entity, null: false
      t.string :rfq_number, null: false
      t.text :description
      t.string :program
      t.string :part_numbers, array: true, null: false, default: []
      t.text :units
      t.string :rfq_type
      t.string :request_purpose
      t.string :quote_status
      t.date :due_date
      t.date :previous_due_date
      t.datetime :due_date_changed_at
      t.string :part_category
      t.boolean :quote_submitted, null: false, default: false
      t.datetime :quote_submitted_at
      t.references :quote_submitted_by, foreign_key: { to_table: :users }
      t.boolean :open, null: false, default: true
      t.datetime :closed_at
      t.references :new_in_dump, foreign_key: { to_table: :rfq_dumps }
      t.references :due_changed_in_dump, foreign_key: { to_table: :rfq_dumps }
      t.references :last_dump, foreign_key: { to_table: :rfq_dumps }
      t.jsonb :row_data, null: false, default: {}
      t.timestamps
    end
    add_index :rfqs, %i[entity rfq_number], unique: true
    add_index :rfqs, %i[open due_date]
    add_check_constraint :rfqs, "entity IN ('india', 'inc')", name: "rfqs_entity_valid"
  end
end
