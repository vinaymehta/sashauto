module Rfqs
  # One standard's entry in the drawing's REQUIREMENT NOTES block: its title as the heading and its points as the
  # standard gives them (StandardRequirement takes them from the scope / requirement section, one point a line), each
  # kept as its own point, in order. Plain text rules only: a Deere standard's text never goes to an AI or any outside
  # service (see StandardRequirement).
  #
  # The points are only tidied, not rewritten:
  #
  # * the title is the heading ("Specification for Electroplated Zinc Coatings on Fasteners" → "ELECTROPLATED ZINC
  #   COATINGS ON FASTENERS"), without "John Deere", a sub-title after a dash or a standard number;
  # * the standard's own section numbers ("1 ", "1.2 ") go (the block numbers the points itself);
  # * where a Deere standard number was taken out, the word left hanging goes with it ("as noted in ." → "as noted.");
  # * a sentence that begins with the removed standard number reads from its verb on ("specifies X" → "X",
  #   "applies to X" → "FOR X");
  # * the standard's statement about its own "shall"/"should" wording and a sentence cut off by the extraction's length
  #   limit are left out;
  # * capitals, like the drawing's own notes.
  #
  # A note already written as a drawing call-out ("MATERIAL: STEEL GRADE 1018 …", "PAINT: …") is one heading, no points.
  #
  #   Rfqs::RequirementNote.call(title: "Cleanliness of Fluids …", text: "…")
  #   # => { heading: "CLEANLINESS OF FLUIDS, PARTS, COMPONENTS, AND SYSTEMS", points: ["FOR QUALITY CONTROL …", …] } | nil
  module RequirementNote
    CALLOUT = /\A[A-Z][A-Z ]{2,20}:\s+\S/
    BOILERPLATE = /can\s+contain\s+(?:mandatory|guideline)\s+provisions|compliance\s+with\s+the\s+mandatory|
                   identified\s+by\s+the\s+words|table\s+of\s+contents|\.{4,}|_{2,}/ix
    HANGING = /\s*\b(?:in|by|within|of|per|see|to|and|or|with|under|from|than|as)\b\s*(?=[.,;:)])/i
    LEAD = [
      [ /\A(?:this\s+standard\s+)?(?:also\s+)?(?:specifies|covers|contains|incorporates|provides|defines|establishes|describes|gives)\s+(?:the\s+|a\s+|an\s+)?/i, "" ],
      [ /\A(?:this\s+standard\s+)?(?:also\s+)?applies\s+(?:primarily\s+|only\s+)?to\s+/i, "FOR " ]
    ].freeze
    TITLE_DROP = [
      /\bjohn\s+deere\b/i, /\bdeere\b/i,
      /\A\s*specifications?\s+(?:standard\s+)?for\s+/i,
      /\s*[—–-]+\s*specifications?\b.*\z/i,
      /\bspecification\s+standard\b/i,
      /\s+[—–]\s+.*\z/
    ].freeze

    def self.call(title:, text:)
      body = text.to_s.strip
      return nil if body.empty?
      return { heading: body.gsub(/\s+/, " ").upcase, points: [] } if body.match?(CALLOUT) && body == body.upcase

      points = body.split(/\n+/).filter_map { |line| tidy(line) }
      return nil if points.empty?

      { heading: heading_of(title) || "REQUIREMENTS", points: points }
    end

    def self.heading_of(title)
      t = title.to_s.dup
      TITLE_DROP.each { |re| t.gsub!(re, " ") }
      t = t.gsub(/\s+/, " ").strip.sub(/\A[[:punct:]\s]+|[[:punct:]\s]+\z/, "")
      t.length >= 4 ? t.upcase : nil
    end

    # One point: its sentences tidied (see above); nil when nothing of it is left.
    def self.tidy(line)
      flat = line.gsub(/[“”]/, '"').gsub(/[‘’]/, "'").gsub(/\s+/, " ").strip
      sentences = flat.split(/(?<=[.;])\s+(?=\S)/).filter_map do |s|
        next if s.match?(BOILERPLATE)

        s = s.sub(/\A(?:\d+(?:\.\d+)*\s+)+/, "") # the standard's section numbers
        lead = LEAD.find { |re, _| s.match?(re) }
        s = s.sub(lead[0], lead[1]) if lead
        s = s.gsub(HANGING, "").gsub(/\(\s*[,;]?\s*\)/, "").gsub(/,\s*(?=[,.;:])/, "").gsub(/\s+([.,;:])/, '\1').strip
        s.length < 3 ? nil : s
      end
      # The last sentence without its full stop was cut off by the extraction's length limit.
      sentences.pop if sentences.size > 1 && !sentences.last.match?(/[.;:)]\z/)
      point = sentences.join(" ").strip
      return nil if point.length < 15

      point += "." unless point.match?(/[.;:)…]\z/)
      point.upcase
    end
    private_class_method :heading_of, :tidy
  end
end
