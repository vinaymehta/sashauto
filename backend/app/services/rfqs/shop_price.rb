module Rfqs
  # The online-price column of the working sheet (SOP Part D, price source "deere_shop"): fills each part's online_price
  # from the Deere shop (DeereShopPrices: zip 60191, first dealer, USD). Run by hand (RfqShopPriceJob).
  #
  # `all: false` (the default) is incremental — only parts without an online price yet, so a manual or earlier price is
  # never touched. `all: true` re-prices every part and overwrites. A part the dealer does not stock is left blank. Every
  # part the shop answered for gets price_looked_up_at (found or not); one that failed keeps its last time.
  #
  # The finder is the mockable seam: pass any object with `price_for(part_number)` to price without a browser (SOP-based
  # mock data in tests); left nil, it opens a real browser via DeereShopPrices.session.
  #
  #   Rfqs::ShopPrice.call(rfq.lines.listed)                 # real shop
  #   Rfqs::ShopPrice.call(lines, finder: stub, all: true)   # test: stub.price_for(pn) => { price:, currency: } or nil
  class ShopPrice
    MAX_FAILURES_IN_A_ROW = 5

    # `tick`: called before each part (the RFQ sync keeps its JDSN sign-in alive with it, JdsnRfqPortal#refresh_sign_in_if_due).
    def self.call(lines, all: false, finder: nil, tick: nil)
      new.call(lines, all:, finder:, tick:)
    end

    def call(lines, all: false, finder: nil, tick: nil)
      @tick = tick
      @all = all
      targets = lines.select { |line| line.part_number.present? }
      targets = targets.reject { |line| line.online_price.present? } unless all
      return { found: 0, not_found: 0, failed: 0 } if targets.empty?

      return price(targets, finder, "deere_shop") if finder

      # Step 1: shop.deere.com, zip 60191, first dealer. Step 2, for the parts still without a price: RDO Equipment as the
      # dealer on shop.deere.com (source "rdo": the working sheet puts a comment on Value). Steps 3-4 stay by hand.
      counts = DeereShopPrices.session { |shop| price(targets, shop, "deere_shop") }
      missing = targets.select { |line| line.reload.online_price.nil? }
      return counts if missing.empty?

      rdo = DeereShopPrices.session(zip: DeereShopPrices::RDO_ZIP, dealer: DeereShopPrices::RDO_DEALER) { |shop| price(missing, shop, "rdo") }
      { found: counts[:found] + rdo[:found], not_found: rdo[:not_found], failed: counts[:failed] + rdo[:failed], rdo: rdo[:found] }
    rescue DeereShopPrices::Error => e
      Rails.logger.warn("[rfq_shop_price] #{e.message}")
      counts || raise
    end

    private

    def price(lines, finder, source)
      counts = { found: 0, not_found: 0, failed: 0 }
      failures = 0
      lines.each do |line|
        @tick&.call
        result = finder.price_for(line.part_number)
        weight = shop_weight(line, finder)
        if result
          dealer = finder.respond_to?(:dealer) ? finder.dealer.to_s.squish.presence : nil
          # The shop's price replaces one a person typed: no longer "Entered by" on the working sheet (point 4, 25 Dec).
          line.update!(online_price: result[:price], price_currency: result[:currency], price_source: source,
                       price_note: dealer && "Dealer: #{dealer}", price_looked_up_at: Time.current, price_entered_by: nil, price_entered_at: nil,
                       **weight)
          counts[:found] += 1
        else
          # Looked up, no price: the working sheet shows when. Re-pricing all, an online price the shop no longer has is
          # taken off (not left with today's lookup date as if it were current), so the next step (RDO) tries the part;
          # a price a person typed in stays.
          stale = @all && line.online_price && RfqLine::LOOKED_UP_SOURCES.include?(line.price_source) && line.price_entered_by_id.nil?
          line.update!({ price_looked_up_at: Time.current, **weight }.merge(stale ? { online_price: nil, price_currency: nil, price_source: nil, price_note: nil } : {}))
          counts[:not_found] += 1
        end
        failures = 0
      rescue StandardError => e
        counts[:failed] += 1
        Rails.logger.warn("[rfq_shop_price] #{line.part_number}: #{e.class}: #{e.message.lines.first&.strip}")
        break if (failures += 1) >= MAX_FAILURES_IN_A_ROW
      end
      counts
    end

    # The weight the product page showed (DeereShopPrices::Finder#last_weight, feedback 25 Dec 2026 point 1), with the page
    # as its source. A weight a person typed is kept; a page without one leaves the part's weight as it is.
    def shop_weight(line, finder)
      found = finder.respond_to?(:last_weight) && finder.last_weight
      return {} if !found || line.weight_entered_by_id

      { weight: found[:value], weight_unit: found[:unit], weight_source: RfqLine::SHOP_WEIGHT_SOURCE,
        weight_url: finder.last_url, weight_at: Time.current }
    end
  end
end
