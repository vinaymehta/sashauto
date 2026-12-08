module Rfqs
  # The online-price column of the working sheet (SOP Part D, price source "deere_shop"): fills each part's online_price
  # from the Deere shop (DeereShopPrices: zip 60191, first dealer, USD). Run by hand (RfqShopPriceJob).
  #
  # `all: false` (the default) is incremental — only parts without an online price yet, so a manual or earlier price is
  # never touched. `all: true` re-prices every part and overwrites. A part the dealer does not stock is left blank.
  #
  # The finder is the mockable seam: pass any object with `price_for(part_number)` to price without a browser (SOP-based
  # mock data in tests); left nil, it opens a real browser via DeereShopPrices.session.
  #
  #   Rfqs::ShopPrice.call(rfq.lines.listed)                 # real shop
  #   Rfqs::ShopPrice.call(lines, finder: stub, all: true)   # test: stub.price_for(pn) => { price:, currency: } or nil
  class ShopPrice
    MAX_FAILURES_IN_A_ROW = 5

    def self.call(lines, all: false, finder: nil)
      new.call(lines, all:, finder:)
    end

    def call(lines, all: false, finder: nil)
      targets = lines.select { |line| line.part_number.present? }
      targets = targets.reject { |line| line.online_price.present? } unless all
      return { found: 0, not_found: 0, failed: 0 } if targets.empty?

      if finder
        price(targets, finder)
      else
        DeereShopPrices.session { |shop| price(targets, shop) }
      end
    end

    private

    def price(lines, finder)
      counts = { found: 0, not_found: 0, failed: 0 }
      failures = 0
      lines.each do |line|
        result = finder.price_for(line.part_number)
        if result
          line.update!(online_price: result[:price], price_currency: result[:currency], price_source: "deere_shop")
          counts[:found] += 1
        else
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
  end
end
