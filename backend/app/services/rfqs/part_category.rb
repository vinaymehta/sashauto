module Rfqs
  # The tracker's "Part Category" (SOP Part C: "Short name, e.g. Sweeps, Coolers, Bearings"), from the descriptions: the
  # RFQ description without Deere's programme words ("JD Essentials: Wave 2: Paddle" => "Paddles"); when nothing is left
  # ("John Deere Essentials / Value-Tiered Quote Package"), the commonest item among its parts' descriptions ("SWEEP" =>
  # "Sweeps", two kinds => "Sweeps / Shovels", more => "Sweeps, Shovels and more"). It goes into the procurement email subject, so it never
  # carries a Deere name, programme or part number. A category a person typed is never overwritten.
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
    MAX = 40

    def self.call(rfq)
      new(rfq).call
    end

    def self.fill!(rfqs)
      rfqs.where(part_category: [ nil, "" ]).find_each do |rfq|
        category = call(rfq)
        rfq.update_columns(part_category: category, updated_at: Time.current) if category.present?
      end
    end

    def initialize(rfq)
      @rfq = rfq
    end

    def call
      from_description || from_parts
    end

    private

    def from_description
      text = NOISE.reduce(@rfq.description.to_s.gsub(/\bWH\b/, "wiring harness")) { |t, re| t.gsub(re, " ") }
      items = text.split(%r{[:;,/&!_\-]|\band\b|\bor\b}i).map { |s| s.squish }.select { |s| s.match?(WORD) }
      return nil if items.empty?

      label = items.first(3).map { |s| plural(s) }.join(", ")
      label = "#{label} and more" if items.size > 3
      tidy(label)
    end

    # The first segment of each part's description ("SWEEP, 12 IN" => "SWEEP"); the commonest one or two.
    def from_parts
      names = @rfq.lines.listed.pluck(:description).filter_map do |d|
        head = d.to_s.split(/[,;]/).first.to_s.gsub(/[()\[\]]/, " ").squish
        NOISE.reduce(head) { |t, re| t.gsub(re, " ") }.squish.presence
      end
      return nil if names.empty?

      counts = names.map(&:downcase).tally.sort_by { |name, n| [ -n, name ] }
      top = counts.first(2).map(&:first)
      return tidy(plural(top.first)) if counts.size == 1
      return tidy("#{plural(top[0])} / #{plural(top[1])}") if counts.size == 2

      counts.first[1] * 2 > names.size ? tidy(plural(top.first)) : tidy("#{plural(top[0])}, #{plural(top[1])} and more")
    end

    def plural(name)
      words = name.downcase.squish.split
      last = words.pop.to_s
      last = last.pluralize unless last.end_with?("s", "ed") || last.match?(/ware\z|glass\z/)
      (words << last).join(" ")
    end

    def tidy(label)
      label = label.gsub(/\s+,/, ",").squish.split.map { |w| w.match?(/\A(?:and|or|of)\z/) ? w : w.capitalize }.join(" ")
      label = label.sub(/\AKnifes\b/i, "Knives").sub(/\bColters?\b/i, "Coulters").sub(/\ADis\s+/i, "Disc ")
      label.length > MAX ? label[0, MAX].sub(/[\s,]+\S*\z/, "") : label
    end
  end
end
