# "Review and send": the Reply-to the user set for a supplier's email (blank: the sender's own email). The To addresses
# the user set are kept in `recipients`, as before.
class AddReplyToToRfqSupplierSends < ActiveRecord::Migration[8.1]
  def change
    add_column :rfq_supplier_sends, :reply_to, :string
  end
end
