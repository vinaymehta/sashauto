module Rfqs
  # Suggested suppliers for each part of an RFQ (client feedback 22 Dec 2026, point 11): the top 3 vendors whose
  # commodity tags hold the part's commodity letter (a part with letter H gets vendors tagged H = Hardware). Ranked by
  #   1. tag match: how many of the vendor's process tags (Machining, Casting, …) appear in the part's description,
  #   2. history: how often the vendor got parts of this commodity before (Send to suppliers) plus how often it was the
  #      quoted supplier of one (RfqLine#quoted_vendor),
  #   3. name.
  # Each suggestion says why (`reasons`, the tooltip). A vendor without email is suggested too but cannot be sent to.
  #
  #   Rfqs::SupplierSuggestions.new(lines).for(line)   # => [{ vendor:, reasons: [...], process: [...], history: 3 }, …]
  class SupplierSuggestions
    TOP = 3

    def initialize(lines)
      @lines = lines
    end

    def for(line)
      letter = line.commodity_letter
      return [] if letter.blank?

      words = description_words(line)
      vendors.select { |v| v.commodity_tags.include?(letter) }.map do |vendor|
        process = vendor.process_tags.select { |tag| process_match?(tag, words) }
        sent = sent_counts[[ vendor.id, letter ]].to_i
        quoted = quoted_counts[[ vendor.id, letter ]].to_i
        { vendor: vendor, process: process, history: sent + quoted,
          reasons: reasons(letter, process, sent, quoted) }
      end.sort_by { |s| [ -s[:process].size, -s[:history], s[:vendor].name.downcase ] }.first(TOP)
    end

    # Vendors tagged with the letter (how many there are in all, the suggestions being the top TOP).
    def tagged_count(letter)
      letter.blank? ? 0 : vendors.count { |v| v.commodity_tags.include?(letter) }
    end

    private

    def vendors
      letters = @lines.filter_map(&:commodity_letter).uniq
      @vendors ||= letters.empty? ? [] : Vendor.where("commodity_tags && ARRAY[?]::varchar[]", letters).order(:name).to_a
    end

    # { [vendor_id, letter] => parts of that commodity sent to the vendor before }
    def sent_counts
      @sent_counts ||= RfqSupplierSend.joins(:rfq_line).where.not(rfq_lines: { commodity_letter: nil })
                                      .group(:vendor_id, "rfq_lines.commodity_letter").count
    end

    # { [vendor_id, letter] => parts of that commodity the vendor was the quoted supplier of }
    def quoted_counts
      @quoted_counts ||= RfqLine.where.not(quoted_vendor_id: nil).where.not(commodity_letter: nil)
                                .group(:quoted_vendor_id, :commodity_letter).count
    end

    def commodity_names
      @commodity_names ||= RfqCommodity.pluck(:letter, :name).to_h
    end

    def description_words(line)
      [ line.description, line.shop_description ].join(" ").upcase.scan(/[A-Z]+/)
    end

    # A process tag matches a description word starting with its stem: Casting → CAST matches CASTING and CASTED;
    # Machining → MACHIN matches MACHINED. Stems shorter than 4 letters match the whole word only.
    def process_match?(tag, words)
      tag.upcase.scan(/[A-Z]+/).any? do |word|
        stem = word.sub(/(ING|ED|S)\z/, "")
        stem.length >= 4 ? words.any? { |w| w.start_with?(stem) } : words.include?(word)
      end
    end

    def reasons(letter, process, sent, quoted)
      list = [ "Tagged #{letter} (#{commodity_names[letter] || 'commodity'})" ]
      list << "Process #{process.join(', ')} in the part description" if process.any?
      list << "Sent #{sent} #{letter} part#{'s' unless sent == 1} before" if sent.positive?
      list << "Quoted supplier of #{quoted} #{letter} part#{'s' unless quoted == 1}" if quoted.positive?
      list << "No #{letter} parts sent or quoted before" if sent.zero? && quoted.zero?
      list
    end
  end
end
