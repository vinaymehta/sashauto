# Ask AI access (users.assistant_access): only the people an admin ticks in Users → a user → Permissions see the Ask AI
# page, admins included only when ticked. Nobody has it until then.
class AddAssistantAccessToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :assistant_access, :boolean, null: false, default: false
  end
end
