# Goods received left on a vendor PO beyond its Qty because the vendor PO they were for was recorded after the Purchase
# Received file (05022026/SSEN: 410 received of 210, Sehaj's invoice SSE232 being for 5500910989-AUG/SSEN): moved to the
# vendor POs of the same part and vendor that still have Qty open (VendorOrders::Rebalance, which now runs by itself
# whenever vendor POs are added). Over-deliveries with no such vendor PO stay where they are.
class RebalanceVendorReceipts < ActiveRecord::Migration[8.1]
  def up
    user = User.where(role: "admin").order(:id).first or return
    VendorOrders::Rebalance.over_received.each do |vendor_id, part_number, business|
      VendorOrders::Rebalance.call(vendor_id: vendor_id, part_number: part_number, business: business, user: user)
    end
  end

  def down; end
end
