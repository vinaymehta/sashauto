# Client feedback 22 Dec 2026, point 6: who gets the "parts without a Quote / NQ decision" reminder email
# (Rfqs::DecisionReminderJob). Ticked per user by an access manager in Users → Permissions → RFQs; only users with RFQ
# access get it, since it carries Deere RFQ data.
class AddRfqRemindersToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :rfq_reminders, :boolean, null: false, default: false
  end
end
