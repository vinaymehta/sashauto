module Rfqs
  # A part's weight from the Deere shop's search result (client feedback 25 Dec 2026, point 1), read by Rfqs::ShopLookup
  # from the same answer that gives the link and the photo (no other request). The shop's field for it was not seen in
  # a saved answer, so this looks for it by name: any field whose name has "weight" in it, at the top or nested
  # (`shipping_weight: "1.2 lb"`, `weight_lbs: 1.2`, `{ name: "Weight", value: "0.54 kg" }`, a weight with a separate
  # unit field). A number without a unit is not taken (a pound read as a kilo would mislead the costing); the first
  # field that gives a number and a unit wins. Units as the shop gives them (kg, g, lb, oz), never converted.
  #
  #   Rfqs::ShopWeight.from({ "id" => "N182059", "weight" => "1.2 lb" })   # => { value: 1.2, unit: "lb" }
  #   Rfqs::ShopWeight.from({ "id" => "N182059" })                          # => nil
  module ShopWeight
    module_function

    UNITS = {
      "kg" => "kg", "kgs" => "kg", "kilogram" => "kg", "kilograms" => "kg", "g" => "g", "gr" => "g", "gram" => "g", "grams" => "g",
      "lb" => "lb", "lbs" => "lb", "pound" => "lb", "pounds" => "lb", "oz" => "oz", "ounce" => "oz", "ounces" => "oz"
    }.freeze
    NAME = /weight/i
    # "1.2 lb", "0,54 KG", "12oz".
    TEXT = /\A\s*(\d+(?:[.,]\d+)?)\s*([a-z]+)\.?\s*\z/i
    MAX_DEPTH = 4

    def from(data, depth = 0)
      return nil if depth > MAX_DEPTH

      case data
      when Hash then from_hash(data, depth)
      when Array then data.lazy.filter_map { |v| from(v, depth + 1) }.first
      end
    end

    def from_hash(hash, depth)
      # A name / value pair: { "name" => "Weight", "value" => "1.2 lb" } (specifications, facets).
      label = hash.values_at("name", "label", "key", "display_name").find { |v| v.is_a?(String) }
      if label&.match?(NAME)
        found = value(hash["value"] || Array(hash["values"]).first, unit_of(label) || unit_field(hash))
        return found if found
      end
      hash.each do |key, v|
        next unless key.to_s.match?(NAME)

        found = value(v, unit_of(key.to_s) || unit_field(hash, key.to_s))
        return found if found
      end
      hash.each_value.lazy.filter_map { |v| from(v, depth + 1) if v.is_a?(Hash) || v.is_a?(Array) }.first
    end

    # The weight on a part's product page (its visible text): the search result has no weight field (checked 28 Dec 2026),
    # the page does, under Product Details → Product Dimensions as a "Weight" row and its value on the next line
    # ("Weight\n0.17 lb"), or on one line ("Weight: 0.17 lb"). Read by DeereShopPrices while it has the page open.
    #
    #   Rfqs::ShopWeight.in_page("Product Dimensions\nWeight\n0.17 lb\nHeight\n2 in")   # => { value: 0.17, unit: "lb" }
    def in_page(text)
      lines = text.to_s.lines.map(&:squish).reject(&:empty?)
      lines.each_with_index do |line, i|
        if (m = line.match(/\Aweight\s*:?\s*(.*)\z/i))
          found = value(m[1].presence || lines[i + 1].to_s, nil)
          return found if found
        end
      end
      nil
    end

    # A number with its unit: a string with the unit in it, else a number with the unit from the field's name.
    def value(raw, unit)
      raw = raw["value"] if raw.is_a?(Hash) && raw.key?("value")
      if raw.is_a?(String) && (m = raw.match(TEXT))
        number = BigDecimal(m[1].tr(",", "."))
        named = UNITS[m[2].downcase]
        return named && number.positive? ? { value: number, unit: named } : nil
      end
      number = raw.is_a?(Numeric) ? raw.to_d : (raw.is_a?(String) && raw.strip.match?(/\A\d+(\.\d+)?\z/) ? BigDecimal(raw.strip) : nil)
      number&.positive? && unit ? { value: number, unit: unit } : nil
    end

    # The unit in a field's name: weight_kg, weightLbs, shipping_weight_oz.
    def unit_of(name)
      word = name.to_s.underscore.split(/[^a-z]+/).reverse.find { |w| UNITS.key?(w) }
      word && UNITS[word]
    end

    # A separate unit field next to the weight: weight_unit, weightUom, unit_of_measure.
    def unit_field(hash, key = nil)
      names = [ key && "#{key}_unit", key && "#{key}_uom", "weight_unit", "weightUnit", "weight_uom", "weightUom", "unit", "uom" ].compact
      raw = names.lazy.map { |n| hash[n] }.find { |v| v.is_a?(String) }
      raw && UNITS[raw.strip.downcase.delete(".")]
    end
  end
end
