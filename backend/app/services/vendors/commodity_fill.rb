module Vendors
  # A vendor's commodity letters from its parts (feedback 24 Dec 2026, point 3): each part's description (the vendor's
  # own, else the product's) gets a letter as an RFQ part's does (Rfqs::SashNumbers#commodity_for: one letter, none when
  # two fit), and the letters found are saved in the vendor's commodity_tags (commodity_auto says which were added so).
  # Letters a person set stay; a letter a person removed in Edit vendor (commodity_removed) is not added again; a letter
  # found before and not any more (parts or keywords changed) goes. Run after vendor parts, part descriptions or the
  # commodity keywords change: one query for the descriptions, a write only for the vendors whose letters change.
  class CommodityFill
    # `vendor_ids`: ids, or a relation selecting them; nil for every vendor. Returns the number of vendors changed.
    def self.call(vendor_ids = nil)
      new.call(vendor_ids)
    end

    def initialize
      @matcher = Rfqs::SashNumbers.new
    end

    def call(vendor_ids)
      vendors = vendor_ids.nil? ? Vendor.all : Vendor.where(id: vendor_ids)
      found = Hash.new { |h, k| h[k] = Set.new }
      VendorProduct.joins(:product).where(vendor_id: vendors.select(:id))
                   .pluck(:vendor_id, "vendor_products.description", "products.description").each do |vendor_id, own, product|
        letter = @matcher.commodity_for(own.presence, product.presence).first
        found[vendor_id] << letter if letter
      end

      vendors.select(:id, :commodity_tags, :commodity_auto, :commodity_removed).to_a.count do |vendor|
        by_hand = vendor.commodity_tags - vendor.commodity_auto
        auto = (found[vendor.id].to_a - vendor.commodity_removed - by_hand).sort
        tags = (by_hand | auto).sort
        next false if tags == vendor.commodity_tags && auto == vendor.commodity_auto

        vendor.update_columns(commodity_tags: tags, commodity_auto: auto)
        true
      end
    end
  end
end
