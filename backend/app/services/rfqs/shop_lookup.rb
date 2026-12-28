require "net/http"

module Rfqs
  # The Deere shop columns of the working sheet (SOP Part D): each part's page on shop.deere.com (Deere Shop Link), the
  # shop's short description (it also helps pick the commodity letter), the part's weight when the shop gives one
  # (Rfqs::ShopWeight) and the part's photo (Image: from the Deere website, never a crop of the drawing). Found with the
  # shop's own search, as Products' images are (DeereShopImages); the photo is taken as JPEG (the shop's image server
  # converts it), so Excel can show it. A part the shop does not list keeps empty columns. Stops after a few failures in
  # a row (the search refusing us or changed).
  #
  #   Rfqs::ShopLookup.call(rfq.lines.listed)   # => { found:, not_found:, failed: }
  class ShopLookup
    IMAGE_SIZE = 300
    MAX_BYTES = 3.megabytes
    MAX_FAILURES_IN_A_ROW = 5

    def self.call(lines)
      new.call(lines)
    end

    def call(lines)
      finder = DeereShopImages.new
      counts = { found: 0, not_found: 0, failed: 0 }
      failures = 0
      lines.each do |line|
        next if line.part_number.blank?

        item = finder.find(line.part_number)
        if item
          line.update!(shop_url: item["url"].presence, shop_description: item["description"].to_s.first(200).presence, shop_checked_at: Time.current,
                       **weight(line, item))
          attach_image(line, item["image_url"]) if item["image_url"].present? && !line.shop_image.attached?
          counts[:found] += 1
        else
          line.update!(shop_url: nil, shop_description: nil, shop_checked_at: Time.current, **weight(line, nil))
          counts[:not_found] += 1
        end
        failures = 0
      rescue StandardError => e
        counts[:failed] += 1
        Rails.logger.warn("[rfq_shop] #{line.part_number}: #{e.class}: #{e.message.lines.first&.strip}")
        break if (failures += 1) >= MAX_FAILURES_IN_A_ROW
      end
      SashNumbers.call(lines) # the shop's description may give the commodity letter
      counts
    end

    private

    # The weight columns from the shop's answer (Rfqs::ShopWeight, point 1): the shop's weight with the part's page as its
    # link. A weight a person typed is never overwritten; one the shop gave before and no longer gives is taken off.
    def weight(line, item)
      return {} if line.weight_entered_by_id

      found = item && ShopWeight.from(item)
      if found
        { weight: found[:value], weight_unit: found[:unit], weight_source: RfqLine::SHOP_WEIGHT_SOURCE,
          weight_url: item["url"].presence, weight_at: Time.current }
      elsif line.weight
        { weight: nil, weight_unit: nil, weight_source: nil, weight_url: nil, weight_at: nil }
      else
        {}
      end
    end

    def attach_image(line, src)
      response = get(URI(jpeg(src)))
      return unless response.is_a?(Net::HTTPSuccess) && response.content_type == "image/jpeg" && response.body.bytesize <= MAX_BYTES

      line.shop_image.attach(io: StringIO.new(response.body), filename: "#{line.part_number}.jpg", content_type: "image/jpeg")
    end

    # The image server's address for a JPEG of IMAGE_SIZE (…/webp/N182059_iso1.webp → …/jpeg/N182059_iso1.jpg).
    def jpeg(src)
      uri = URI(src)
      return src unless uri.host.to_s.end_with?("widen.net")

      uri.path = uri.path.sub(%r{/webp/}, "/jpeg/").sub(/\.webp\z/i, ".jpg")
      uri.query = URI.encode_www_form(w: IMAGE_SIZE, h: IMAGE_SIZE, position: "c", color: "ffffffff", quality: 90)
      uri.to_s
    end

    def get(uri)
      Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 15, read_timeout: 30) do |http|
        http.get(uri.request_uri, "Accept" => "image/jpeg", "User-Agent" => "Mozilla/5.0")
      end.tap { sleep DeereShopImages::PAUSE }
    end
  end
end
