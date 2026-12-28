# "Review and send" (client feedback 24 Dec 2026, point 4): what the user changed in a supplier's email before it went,
# kept on each part sent (RfqSupplierSend; the rows of one email carry the same values). Blank = the email's default.
#   subject        the subject typed, when changed
#   cc             extra addresses copied, comma-separated
#   intro/closing  the text above / below the parts table, when changed
#   removed_files  the sanitised drawings of the part the user did not attach ([{ "drawing_id", "name" }])
class AddEmailChoicesToRfqSupplierSends < ActiveRecord::Migration[8.1]
  def change
    change_table :rfq_supplier_sends, bulk: true do |t|
      t.string :subject
      t.string :cc
      t.text :intro
      t.text :closing
      t.jsonb :removed_files, null: false, default: []
    end
  end
end
