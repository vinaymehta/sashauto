# Client feedback 22 Dec 2026, point 6: SASH decides Quote or NQ (no quote) for every part of an RFQ, not once for the
# whole RFQ. Who chose it and when are kept; decision_auto marks an NQ set by Rfqs::DecisionReminderJob because the
# due date passed with no decision (taken back if Deere moves the due date out again).
class AddPartDecisionsToRfqLines < ActiveRecord::Migration[8.1]
  def change
    add_column :rfq_lines, :decision, :string
    add_reference :rfq_lines, :decision_by, foreign_key: { to_table: :users }
    add_column :rfq_lines, :decision_at, :datetime
    add_column :rfq_lines, :decision_auto, :boolean, null: false, default: false
    add_check_constraint :rfq_lines, "decision IS NULL OR decision IN ('quote', 'nq')", name: "rfq_lines_decision_valid"
  end
end
