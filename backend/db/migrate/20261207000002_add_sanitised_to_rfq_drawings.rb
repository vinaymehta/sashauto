# SOP Part F: a sanitised copy of each Deere drawing (the only file a supplier gets), kept beside the original, with its
# state so a person approves it before handover (sanitise_status: none -> ready -> approved / rejected) and the warnings
# the sanitiser raised.
class AddSanitisedToRfqDrawings < ActiveRecord::Migration[8.1]
  def change
    add_column :rfq_drawings, :sanitise_status, :string, null: false, default: "none"
    add_column :rfq_drawings, :sanitise_warnings, :jsonb, null: false, default: []
    add_column :rfq_drawings, :sanitised_filename, :string
    add_column :rfq_drawings, :sanitised_at, :datetime
    add_reference :rfq_drawings, :sanitised_by, foreign_key: { to_table: :users }
    add_check_constraint :rfq_drawings, "sanitise_status IN ('none', 'ready', 'approved', 'rejected')",
                         name: "rfq_drawings_sanitise_status_valid"
  end
end
