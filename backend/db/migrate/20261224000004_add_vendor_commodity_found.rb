# Commodity letters found in a vendor's part descriptions (feedback 24 Dec 2026, point 3; Vendors::CommodityFill):
# commodity_auto, the letters of commodity_tags the app added; commodity_removed, the letters a person took off in Edit
# vendor (never added again by the app). The letters are found once now for every vendor.
class AddVendorCommodityFound < ActiveRecord::Migration[8.1]
  def up
    add_column :vendors, :commodity_auto, :string, array: true, null: false, default: []
    add_column :vendors, :commodity_removed, :string, array: true, null: false, default: []
    Vendor.reset_column_information
    Vendors::CommodityFill.call
  end

  def down
    remove_column :vendors, :commodity_removed
    remove_column :vendors, :commodity_auto
  end
end
