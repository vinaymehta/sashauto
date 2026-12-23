# Client feedback 22 Dec 2026, point 7: Quote submitted shows who last changed it (to Y or to N) and when, and keeps the
# value before that change (quote_submitted_undo) so the person who changed it can undo it. Existing Y answers start
# with their submitted by / at.
class AddQuoteSubmittedChangeToRfqs < ActiveRecord::Migration[8.1]
  def change
    add_column :rfqs, :quote_submitted_changed_at, :datetime
    add_reference :rfqs, :quote_submitted_changed_by, foreign_key: { to_table: :users }
    add_column :rfqs, :quote_submitted_undo, :jsonb

    reversible do |dir|
      dir.up do
        execute "UPDATE rfqs SET quote_submitted_changed_at = quote_submitted_at, quote_submitted_changed_by_id = quote_submitted_by_id " \
                "WHERE quote_submitted"
      end
    end
  end
end
