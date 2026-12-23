module Rfqs
  # The tracker's "Part Category" (SOP Part C: "Short name, e.g. Sweeps, Coolers, Bearings"), picked from the fixed list
  # (RfqCategory, point 8 of the client feedback), never made up: the first item of the RFQ description, without Deere's
  # programme words, that names a category of the list ("JD Essentials: Wave 2: Paddle" => "Paddles"); when none does
  # ("John Deere Essentials / Value-Tiered Quote Package"), the category of most of its parts ("SWEEP" => "Sweeps &
  # Shovels"; three kinds or more with none the most of them => "Mixed Parts"). Nothing in the list fits => nil: the
  # RFQ stays blank and a person picks. It goes into the procurement email subject; the list's names never carry a
  # Deere name, programme or part number. A category a person picked is never overwritten.
  #
  #   Rfqs::PartCategory.call(rfq)          # => "Paddles" (not saved)
  #   Rfqs::PartCategory.fill!(Rfq.open)    # fills the blank ones
  class PartCategory
    # Deere programme and RFQ boilerplate (order matters: "Add Value-Deere" before "Deere").
    NOISE = [
      /\badd\s+value\b/i, /\b(?:and\s+|&\s*)?related(?:\s+parts)?\b/i, /\bass(?:y|embly|em)\b/i, /\bjohn\s+deere\b/i, /\bdeere\b/i, /\bj\.?d\.?\b/i, /\bjx\b/i, /\bessentials?\b/i, /\bwave\s*\d+\b/i, /\bwave\b/i,
      /\bvalue[-\s]*tiered\b/i, /\btiered\b/i, /\bportfolio\b/i, /\(?\bdtp\b\)?/i, /\badd\s+value\b/i, /\bservice\s+offering\b/i,
      /\bquote\s+package\b/i, /\bpackage\b/i, /\brfq\b/i, /\brequests?\b/i, /\bquotes?\b/i, /\brequotes?\b/i, /\bopen\b/i,
      /\bwith\s+jx\s+prints\b/i, /\bw\/\s*prints\b/i, /\bprints?\b/i, /\bexisting\s+sash\b/i, /\bsash\b/i, /\bphase\s+[ivx\d]+\b/i,
      /\bround\s+\d+\b/i, /\bmass\s+channel\b/i, /\bmagnolia\b/i, /\bun+i?mil+\b/i, /\bin-a&cs\b/i, /\bservice\s+parts?\b/i,
      /\bservice\b/i, /(?<!wear )\bparts?\b/i, /\bfor\b/i, /\bwith\b/i, /\band\s+more\b/i, /\bstandards\b/i, /\bmiscellaneous\b/i,
      /\b[a-z]{0,3}\d{3,}\b/i, /\b\d+\b/
    ].freeze
    # What is left must be a word of at least three letters ("WH" is not a category).
    WORD = /[[:alpha:]]{3,}/
    # The list's category for an RFQ of many kinds of part (when the list has it).
    MIXED = "Mixed Parts"

    def self.call(rfq, categories = RfqCategory.ordered.to_a)
      new(rfq, categories).call
    end

    def self.fill!(rfqs)
      categories = RfqCategory.ordered.to_a
      return if categories.empty?

      rfqs.where(part_category: [ nil, "" ]).find_each do |rfq|
        category = call(rfq, categories)
        rfq.update_columns(part_category: category, updated_at: Time.current) if category.present?
      end
    end

    def initialize(rfq, categories)
      @rfq = rfq
      @categories = categories
    end

    def call
      return nil if @categories.empty?

      (from_description || from_parts)&.name
    end

    private

    def from_description
      text = NOISE.reduce(@rfq.description.to_s.gsub(/\bWH\b/, "wiring harness")) { |t, re| t.gsub(re, " ") }
      items = text.split(%r{[:;,/&!_\-]|\band\b|\bor\b}i).map { |s| s.squish }.select { |s| s.match?(WORD) }
      items.each do |item|
        category = RfqCategory.best_for(item, @categories)
        return category if category
      end
      nil
    end

    # The first segment of each part's description ("SWEEP, 12 IN" => "SWEEP", "CAP (SPINDLE)" => "CAP") picks a
    # category; the one most parts have (the first of the parts on a tie).
    def from_parts
      names = @rfq.lines.listed.pluck(:description).filter_map do |d|
        head = d.to_s.split(/[,;]/).first.to_s.gsub(/\([^)]*\)?|\[[^\]]*\]?/, " ").squish
        NOISE.reduce(head) { |t, re| t.gsub(re, " ") }.squish.presence
      end
      picks = names.filter_map { |name| RfqCategory.best_for(name, @categories) }.tally
      return nil if picks.empty?

      top, count = picks.max_by { |_, n| n }
      mixed = @categories.find { |c| c.name.casecmp?(MIXED) }
      mixed && picks.size > 2 && count * 2 <= names.size ? mixed : top
    end
  end
end
