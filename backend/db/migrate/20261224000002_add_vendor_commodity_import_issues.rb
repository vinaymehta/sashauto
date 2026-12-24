# A Commodity cell of the vendor details file with values that are not a commodity becomes an import issue (kind
# "vendor_commodity"; the rest of the row is saved).
class AddVendorCommodityImportIssues < ActiveRecord::Migration[8.1]
  def up
    remove_check_constraint :import_issues, name: "import_issues_kind_valid"
    add_check_constraint :import_issues, "kind IN ('skipped', 'unreadable', 'vendor_details', 'vendor_commodity')", name: "import_issues_kind_valid"
  end

  def down
    execute "DELETE FROM import_issues WHERE kind = 'vendor_commodity'"
    remove_check_constraint :import_issues, name: "import_issues_kind_valid"
    add_check_constraint :import_issues, "kind IN ('skipped', 'unreadable', 'vendor_details')", name: "import_issues_kind_valid"
  end
end
