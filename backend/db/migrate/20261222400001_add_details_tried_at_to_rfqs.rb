# RFQ sync: when an RFQ's parts and drawings were last tried in JDSN (RfqSyncJob#read_rfq, read or not), so the Sync
# problems tab can say per RFQ not read yet why (details_error) and when it was tried.
class AddDetailsTriedAtToRfqs < ActiveRecord::Migration[8.1]
  def change
    add_column :rfqs, :details_tried_at, :datetime
  end
end
