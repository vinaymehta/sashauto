module Rfqs
  # Gives each part of the RFQ working sheets its SASH part number (SOP Part E), so suppliers never see the Deere one:
  #
  # 1. A part already in Products keeps its SASH PN there (JXA22628 is SA-2015): no new number. Unless that SASH part is a
  #    Deere part number (SashPartNumber): it is not used, and the part gets a number by rule 2 with a note to correct
  #    Products.
  # 2. Otherwise: drop the JX prefix, then the letters in reverse order + the commodity letter + the digits in reverse
  #    order. JXN182059, a sweep: N + S + 950281 = NS950281; JXAH205909, a blade: HA + B + 909502 = HAB909502.
  #    The commodity letter comes from the description's keywords (RfqCommodity), or the one an RFQ user chose. A part
  #    that fits no letter, or several, gets no number until a letter is chosen (sash_pn_note says why).
  # 3. A number used for a different Deere part (in another RFQ's working sheet, or in Products), or one that is or
  #    carries a Deere part number (SashPartNumber), is a clash: the part gets no number until an RFQ user enters one by
  #    hand.
  #
  # A number entered by hand ("manual") is kept as it is, only checked for a clash. A number once given never changes by
  # itself (a supplier may already have it on a sheet): editing the commodity keywords only numbers the parts without
  # one; a part added to Products since takes its SASH PN there (until its drawing is sanitised). The same Deere part in
  # a later RFQ gets the same number: Products' one, else the one typed by hand for it on an earlier RFQ (or the letter
  # chosen for it there), else the rule's (the same part and letter always make the same number).
  #
  #   Rfqs::SashNumbers.call(rfq.lines)      # every line given
  #   Rfqs::SashNumbers.generate("JXN182059", "S")   # => "NS950281"
  class SashNumbers
    def self.call(lines)
      new.call(lines)
    end

    # SQL: a column's letters and digits only, upper case (SashPartNumber.bare).
    def self.bare_sql(column)
      "regexp_replace(upper(coalesce(#{column}, '')), '[^A-Z0-9]', '', 'g')"
    end

    # The Deere part (and where) that `number` is already the SASH PN of, other than `part_number`: on any RFQ's working
    # sheet or in Products; nil when it is free. Compared by letters and digits ("SA-3380" = "SA3380").
    def self.taken_by(number, part_number)
      bare = SashPartNumber.bare(number)
      own = SashPartNumber.bare(part_number)
      return nil if bare.empty?

      other = RfqLine.where("#{bare_sql('rfq_lines.sash_pn')} = ?", bare).where.not("#{bare_sql('rfq_lines.part_number')} = ?", own)
                     .includes(:rfq).first
      return "#{other.part_number} (RFQ #{other.rfq.rfq_number})" if other

      product = Product.where("#{bare_sql('products.sash_part')} = ?", bare).where.not("#{bare_sql('products.part_number')} = ?", own).first
      "#{product.part_number} in Products" if product
    end

    def self.generate(part_number, letter)
      code = part_number.to_s.upcase.gsub(/[^A-Z0-9]/, "").delete_prefix("JX")
      letters = code.scan(/[A-Z]/).reverse.join
      digits = code.scan(/\d/).reverse.join
      return nil if letter.blank? || (letters.empty? && digits.empty?)

      "#{letters}#{letter}#{digits}"
    end

    # The commodity letter that made `sash_pn` from `part_number` by the rule (EAK16294 from JXAE49261: "K"), or nil when
    # the number did not come from the rule (Products' "SA-2015", one typed by hand).
    def self.letter_of(part_number, sash_pn)
      code = SashPartNumber.bare(part_number).delete_prefix("JX")
      letters = code.scan(/[A-Z]/).reverse.join
      digits = code.scan(/\d/).reverse.join
      m = SashPartNumber.bare(sash_pn).match(/\A#{letters}([A-Z])#{digits}\z/)
      m && m[1]
    end

    # SASH feedback 25 Dec 2026, point 9: the Deere numbers of an assembly's child parts on its drawing (balloons
    # "E73747", "27x E76370", a note "E91253 SCREW HEADS …") are replaced by SASH PNs as well, so no Deere number reaches a
    # supplier. Each child gets:
    #
    # 1. the SASH PN it already has (an RFQ line of that part, or Products), when it is usable, so the same part carries
    #    the same number on every drawing;
    # 2. else the rule's number with the PARENT's commodity letter (the child's own letter is not known): E73747 with K is
    #    EK74737;
    # 3. else (no letter, or that number clashes: it is a Deere part number, or another part's SASH PN) the parent's SASH
    #    PN with -1, -2 … in the order the children come.
    #
    #   Rfqs::SashNumbers.children(%w[E73747 AE48125], parent_pn: "JXAE49261", parent_sash: "EAK16294", letter: "K")
    #   # => { "E73747" => "EK74737", "AE48125" => "EAK52184" }
    def self.children(numbers, parent_pn:, parent_sash:, letter: nil)
      letter = letter.presence || letter_of(parent_pn, parent_sash)
      used = [ SashPartNumber.bare(parent_sash) ]
      serial = 0
      numbers.uniq.each_with_object({}) do |child, out|
        number = existing_number(child, used) || (letter && free_number(generate(child, letter), child, used))
        until number
          serial += 1
          number = free_number("#{parent_sash}-#{serial}", child, used)
        end
        used << SashPartNumber.bare(number)
        out[child] = number
      end
    end

    # The bare forms a Deere number is stored under (RFQ lines carry Deere's JX prefix, a drawing does not).
    def self.deere_forms(number)
      bare = SashPartNumber.bare(number).delete_prefix("JX")
      [ bare, "JX#{bare}" ]
    end

    # The SASH PN the child part already has (an RFQ line, else Products), when it is free and no Deere number.
    def self.existing_number(child, used)
      forms = deere_forms(child)
      line = RfqLine.where("#{bare_sql('rfq_lines.part_number')} IN (?)", forms).where.not(sash_pn: [ nil, "" ]).order(updated_at: :desc).first
      product = Product.where("#{bare_sql('products.part_number')} IN (?)", forms).where.not(sash_part: [ nil, "" ]).first
      [ line&.sash_pn, product&.sash_part ].compact.find { |n| free_number(n, child, used) }
    end

    # `number` when the child may carry it: not a Deere part number (its own or any other part's), not another part's
    # SASH PN, not one already given on this drawing; else nil.
    def self.free_number(number, child, used)
      return nil if number.blank? || used.include?(SashPartNumber.bare(number))
      return nil if SashPartNumber.problem(number, child) || taken_by(number, child)

      forms = deere_forms(number)
      deere = RfqLine.where("#{bare_sql('rfq_lines.part_number')} IN (?)", forms).exists? ||
              Product.where("#{bare_sql('products.part_number')} IN (?)", forms).exists?
      deere ? nil : number
    end
    private_class_method :existing_number, :free_number

    def initialize
      @commodities = RfqCommodity.order(:letter).to_a
    end

    def call(lines)
      lines.each { |line| assign(line) }
    end

    # [letter or nil, the letters that fit] for a description: a letter fits when one of its keywords is a whole word (or
    # words) of the description. Words of two or more letters ("BOLT DOUBLE DISK": H and D) give no letter: the part is
    # left without a SASH PN, with a warning, until an RFQ user chooses the letter (SASH feedback 22 Dec 2026, point 4).
    def commodity_for(*descriptions)
      descriptions.compact.each do |text|
        # Deere writes "NOUN, details" ("SPINDLE, COULTER" is a spindle, not a disc): only the text before the first comma or
        # semicolon names the part. `fits`: the letters with a keyword there.
        # When that names nothing ("KIT, HD SCRAPER BLADE", "HALF, CLAMP"), the whole description.
        head = text.to_s.upcase.split(/[,;]/).first.to_s
        [ head, text.to_s.upcase ].uniq.each do |part|
          # Text in brackets only adds detail: "CAP (SPINDLE)" is a cap.
          words = " #{part.gsub(/\([^)]*\)?/, ' ').gsub(/[^A-Z0-9]+/, ' ').squish} "
          at = @commodities.filter_map do |c|
            # A keyword is matched as the description is: "O-RING" and "U-BOLT" as "O RING" and "U BOLT".
            pos = c.keywords.filter_map { |k| words.rindex(" #{k.upcase.gsub(/[^A-Z0-9]+/, ' ').squish} ") }.max
            [ c.letter, pos ] if pos
          end
          return [ at.one? ? at.first.first : nil, at.map(&:first) ] if at.any?
        end
      end
      [ nil, [] ]
    end

    private

    def assign(line)
      return if line.part_number.blank?

      attrs = if line.sash_pn_source == "manual" && line.sash_pn.present?
        { sash_pn_note: clash(line, line.sash_pn) || (line.sash_pn_note if line.sash_pn_copied && line.sash_pn_note.to_s.start_with?(COPIED)) }
      elsif kept_rule?(line) && line.drawings.where.not(sanitised_filename: nil).exists?
        # Its sanitised drawing already carries this number (file name and title block): it never changes, even when the
        # commodity table changes later. A letter an RFQ user chooses clears it first (Api::RfqsController#update_line),
        # and the drawing is sanitised again.
        {}
      elsif (product = Product.find_by(part_number: line.part_number)) && product.sash_part.present? &&
            !(bad = product_problem(product, line.part_number))
        { sash_pn: product.sash_part, sash_pn_source: "product", sash_pn_copied: false, sash_pn_note: nil }
      elsif kept_rule?(line)
        # Given once: kept (a commodity keyword edited later does not change or clear it).
        {}
      elsif !line.commodity_manual && (typed = typed_before(line))
        # A letter chosen on this part goes before a number typed on another RFQ.
        { sash_pn: typed.sash_pn, sash_pn_source: "manual", sash_pn_copied: true,
          sash_pn_note: clash(line, typed.sash_pn) || "#{COPIED} #{typed.rfq.rfq_number}." }
      else
        by_rule(line, product, bad)
      end
      line.update_columns(attrs.merge(updated_at: Time.current)) if attrs.any? { |k, v| line[k] != v }
    end

    COPIED = "Typed by hand for this part on RFQ".freeze

    # A number the rule gave, still the one the part's letter makes (a letter chosen by hand made it, or none was chosen).
    def kept_rule?(line)
      line.sash_pn_source == "rule" && line.sash_pn.present? &&
        (!line.commodity_manual || line.sash_pn == self.class.generate(line.part_number, line.commodity_letter))
    end

    # `bad`: why Products' SASH part for the part cannot be used (SashPartNumber), if it has one.
    def by_rule(line, product, bad = nil)
      letter = line.commodity_manual ? line.commodity_letter : chosen_before(line)
      fits = []
      letter, fits = commodity_for(line.description, line.shop_description) unless letter
      unless letter
        why = fits.any? ? "fits #{fits.map { |l| "#{l} (#{name_of(l)})" }.join(' and ')}: choose one" :
                          "no commodity letter fits \"#{line.description.presence || line.shop_description}\": goes to Sajal, who assigns a new unused letter"
        return { commodity_letter: nil, sash_pn: nil, sash_pn_source: nil, sash_pn_note: "No SASH PN yet: #{why}." }
      end

      number = self.class.generate(line.part_number, letter)
      problem = clash(line, number)
      note = problem || if bad then "Not taken from Products: #{bad}. Correct the SASH part in Products; this number is new."
                        elsif product then "In Products without a SASH PN: this number is new."
                        end
      { commodity_letter: letter, sash_pn: problem ? nil : number, sash_pn_source: problem ? nil : "rule", sash_pn_copied: false, sash_pn_note: note }
    end

    # Why the number cannot be used (it is or carries the Deere number, or it is another Deere part's), or nil.
    def clash(line, number)
      deere = SashPartNumber.problem(number, line.part_number)
      return "#{deere}: enter a SASH PN by hand." if deere

      other = self.class.taken_by(number, line.part_number)
      "#{number} is already the SASH PN of #{other}: enter a SASH PN by hand." if other
    end

    # Why Products' SASH part cannot be this part's SASH PN, or nil: it is (or carries) the Deere number, or Products
    # gives it to another Deere part too (two parts would share one number).
    def product_problem(product, part_number)
      SashPartNumber.problem(product.sash_part, part_number) ||
        (other = self.class.taken_by(product.sash_part, part_number)) && "#{product.sash_part} is also the SASH PN of #{other}"
    end

    # The SASH PN typed by hand for the same Deere part on another RFQ (the latest), so a repeat part keeps its number.
    # Only one a person typed, never a copy of it (sash_pn_copied).
    def typed_before(line)
      RfqLine.where(sash_pn_source: "manual", sash_pn_copied: false).where.not(sash_pn: [ nil, "" ]).where.not(id: line.id)
             .where("#{self.class.bare_sql('rfq_lines.part_number')} = ?", SashPartNumber.bare(line.part_number))
             .includes(:rfq).order(updated_at: :desc).first
    end

    # The commodity letter chosen by hand for the same Deere part on another RFQ (the latest), or nil.
    def chosen_before(line)
      RfqLine.where(commodity_manual: true).where.not(commodity_letter: nil).where.not(id: line.id)
             .where("#{self.class.bare_sql('rfq_lines.part_number')} = ?", SashPartNumber.bare(line.part_number))
             .order(updated_at: :desc).pick(:commodity_letter)
    end

    def name_of(letter)
      @commodities.find { |c| c.letter == letter }&.name.to_s.split(" (").first
    end
  end
end
