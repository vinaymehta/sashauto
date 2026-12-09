module Rfqs
  # Gives each part of the RFQ working sheets its SASH part number (SOP Part E), so suppliers never see the Deere one:
  #
  # 1. A part already in Products keeps its SASH PN there (JXA22628 is SA-2015): no new number.
  # 2. Otherwise: drop the JX prefix, then the letters in reverse order + the commodity letter + the digits in reverse
  #    order. JXN182059, a sweep: N + S + 950281 = NS950281; JXAH205909, a blade: HA + B + 909502 = HAB909502.
  #    The commodity letter comes from the description's keywords (RfqCommodity), or the one an RFQ user chose. A part
  #    that fits no letter, or several, gets no number until a letter is chosen (sash_pn_note says why).
  # 3. A number used for a different Deere part (in another RFQ's working sheet, or in Products) is a clash: the part
  #    gets no number until an RFQ user enters one by hand.
  #
  # A number entered by hand ("manual") is kept as it is, only checked for a clash.
  #
  #   Rfqs::SashNumbers.call(rfq.lines)      # every line given
  #   Rfqs::SashNumbers.generate("JXN182059", "S")   # => "NS950281"
  class SashNumbers
    def self.call(lines)
      new.call(lines)
    end

    def self.generate(part_number, letter)
      code = part_number.to_s.upcase.gsub(/[^A-Z0-9]/, "").delete_prefix("JX")
      letters = code.scan(/[A-Z]/).reverse.join
      digits = code.scan(/\d/).reverse.join
      return nil if letter.blank? || (letters.empty? && digits.empty?)

      "#{letters}#{letter}#{digits}"
    end

    def initialize
      @commodities = RfqCommodity.order(:letter).to_a
    end

    def call(lines)
      lines.each { |line| assign(line) }
    end

    # [letter or nil, the letters that fit] for a description: a letter fits when one of its keywords is a whole word (or
    # words) of the description.
    def commodity_for(*descriptions)
      descriptions.compact.each do |text|
        # Deere writes "NOUN, details" ("SPINDLE, COULTER" is a spindle, not a disc): only the text before the first comma or
        # semicolon names the part; in it (plain English, "HUB SEAL") the keyword that comes last. `fits`: the letters with
        # a keyword there.
        # When that names nothing ("KIT, HD SCRAPER BLADE", "HALF, CLAMP"), the whole description.
        head = text.to_s.upcase.split(/[,;]/).first.to_s
        [ head, text.to_s.upcase ].uniq.each do |part|
          # Text in brackets only adds detail: "CAP (SPINDLE)" is a cap.
          words = " #{part.gsub(/\([^)]*\)?/, ' ').gsub(/[^A-Z0-9]+/, ' ').squish} "
          at = @commodities.filter_map do |c|
            pos = c.keywords.filter_map { |k| words.rindex(" #{k} ") }.max
            [ c.letter, pos ] if pos
          end
          return [ at.max_by(&:last).first, at.map(&:first) ] if at.any?
        end
      end
      [ nil, [] ]
    end

    private

    def assign(line)
      return if line.part_number.blank?

      attrs = if line.sash_pn_source == "manual" && line.sash_pn.present?
        { sash_pn_note: clash(line, line.sash_pn) }
      elsif line.sash_pn_source == "rule" && line.sash_pn.present? && line.drawings.where.not(sanitised_filename: nil).exists?
        # Its sanitised drawing already carries this number (file name and title block): it never changes, even when the
        # commodity table changes later.
        {}
      elsif (product = Product.find_by(part_number: line.part_number)) && product.sash_part.present?
        { sash_pn: product.sash_part, sash_pn_source: "product", sash_pn_note: nil }
      else
        by_rule(line, product)
      end
      line.update_columns(attrs.merge(updated_at: Time.current)) if attrs.any? { |k, v| line[k] != v }
    end

    def by_rule(line, product)
      letter = line.commodity_manual ? line.commodity_letter : nil
      fits = []
      letter, fits = commodity_for(line.description, line.shop_description) unless letter
      unless letter
        why = fits.any? ? "fits #{fits.map { |l| "#{l} (#{name_of(l)})" }.join(' and ')}: choose one" :
                          "no commodity letter fits \"#{line.description.presence || line.shop_description}\": goes to Sajal, who assigns a new unused letter"
        return { commodity_letter: nil, sash_pn: nil, sash_pn_source: nil, sash_pn_note: "No SASH PN yet: #{why}." }
      end

      number = self.class.generate(line.part_number, letter)
      problem = clash(line, number)
      note = problem || (product ? "In Products without a SASH PN: this number is new." : nil)
      { commodity_letter: letter, sash_pn: problem ? nil : number, sash_pn_source: problem ? nil : "rule", sash_pn_note: note }
    end

    # Why the number cannot be used (it is another Deere part's), or nil.
    def clash(line, number)
      other = RfqLine.where(sash_pn: number).where.not(part_number: line.part_number).includes(:rfq).first
      return "#{number} is already #{other.part_number}'s (RFQ #{other.rfq.rfq_number}): enter a SASH PN by hand." if other

      product = Product.where(sash_part: number).where.not(part_number: line.part_number).first
      "#{number} is already #{product.part_number}'s in Products: enter a SASH PN by hand." if product
    end

    def name_of(letter)
      @commodities.find { |c| c.letter == letter }&.name.to_s.split(" (").first
    end
  end
end
