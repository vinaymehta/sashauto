# RFQ module, SOP Part B: each RFQ's quote lines (one per part: the Quote Line Items file and the Quote # pop-up), the
# Deere drawings attached to them in JDSN ("01 Deere Original", internal only), and the "no drawing" comment, which is
# posted in JDSN only after an RFQ user confirms it (comment_status queued → posted / failed).
class CreateRfqLines < ActiveRecord::Migration[8.1]
  def change
    add_column :rfqs, :details_synced_at, :datetime
    add_column :rfqs, :details_error, :text

    create_table :rfq_lines do |t|
      t.references :rfq, null: false, foreign_key: true
      t.string :quote_number, null: false
      t.string :part_number
      t.string :revision
      t.text :description
      t.string :unit
      t.decimal :eau, precision: 15, scale: 3
      t.string :usage
      t.decimal :moq, precision: 15, scale: 3
      t.date :first_use_date
      t.text :buyer
      t.string :request_purpose
      t.string :parts_usage_type
      t.jsonb :line_data, null: false, default: {}
      t.jsonb :popup_data, null: false, default: {}
      t.boolean :listed, null: false, default: true
      t.string :drawing_status, null: false, default: "unknown"
      t.datetime :drawing_checked_at
      t.string :comment_status
      t.references :comment_requested_by, foreign_key: { to_table: :users }
      t.datetime :comment_requested_at
      t.datetime :comment_posted_at
      t.text :comment_error
      t.timestamps
    end
    add_index :rfq_lines, %i[rfq_id quote_number], unique: true
    add_index :rfq_lines, :comment_status
    add_check_constraint :rfq_lines, "drawing_status IN ('unknown', 'found', 'none')", name: "rfq_lines_drawing_status_valid"
    add_check_constraint :rfq_lines, "comment_status IS NULL OR comment_status IN ('queued', 'posted', 'failed')", name: "rfq_lines_comment_status_valid"

    create_table :rfq_drawings do |t|
      t.references :rfq_line, null: false, foreign_key: true
      t.string :filename, null: false
      t.bigint :byte_size, null: false, default: 0
      t.string :checksum
      t.datetime :downloaded_at, null: false
      t.timestamps
    end
    add_index :rfq_drawings, %i[rfq_line_id filename], unique: true
  end
end
