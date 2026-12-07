# SOP Part F, "Deere standards on the drawing": every Deere standard a drawing references (JDM H30, JDS-G113 …) is
# downloaded from JDSN's Engineering Standards page (the SOP's "02 JD Standards", internal only: RFQ users), with what
# that page lists for it (description, published date, Active or Withdrawn). A standard is kept once and shared by every
# drawing that references it (rfq_drawing_standards, with the reference as the drawing writes it).
class CreateRfqStandards < ActiveRecord::Migration[8.1]
  def change
    create_table :rfq_standards do |t|
      t.string :code, null: false # "JDM H30", as JDSN lists it
      t.string :prefix, null: false # "JDM": the Find Engineering Standards by Prefix entry
      t.string :status, null: false, default: "pending" # pending, active, withdrawn, not_found, failed
      t.string :description
      t.date :published_on
      t.datetime :fetched_at
      t.text :error
      t.timestamps
    end
    add_index :rfq_standards, :code, unique: true
    add_check_constraint :rfq_standards, "status IN ('pending', 'active', 'withdrawn', 'not_found', 'failed')",
                         name: "rfq_standards_status_valid"

    create_table :rfq_drawing_standards do |t|
      t.references :rfq_drawing, null: false, foreign_key: true
      t.references :rfq_standard, null: false, foreign_key: true
      t.string :reference, null: false # the words on the drawing ("JDM H30", "JDS-G113")
      t.timestamps
    end
    add_index :rfq_drawing_standards, %i[rfq_drawing_id rfq_standard_id], unique: true
  end
end
