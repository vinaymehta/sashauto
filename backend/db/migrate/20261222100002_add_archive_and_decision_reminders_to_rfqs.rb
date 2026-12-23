# Client feedback 22 Dec 2026, points 5 and 6: an RFQ goes to the archive once its due date has passed and every part has
# a Quote / NQ decision (archived_at, set by Rfqs::DecisionReminderJob). decision_reminded_on is the day the last
# "parts without a decision" reminder went for it, so the 7-day / every-3-days rule holds and nothing is sent twice a day.
class AddArchiveAndDecisionRemindersToRfqs < ActiveRecord::Migration[8.1]
  def change
    add_column :rfqs, :archived_at, :datetime
    add_column :rfqs, :decision_reminded_on, :date
    add_column :rfqs, :decision_reminders_count, :integer, null: false, default: 0
    add_index :rfqs, :archived_at
  end
end
