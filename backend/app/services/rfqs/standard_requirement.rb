require "open3"
require "tmpdir"

module Rfqs
  # SOP Part F: turn a downloaded Deere engineering standard (PDF) into the requirement note that replaces the removed
  # reference on the drawing — the way a person would it by hand: open the standard, read the requirement, copy the text.
  #
  # Plain Ruby only (pdftotext + text handling). A Deere standard, or any of its text, must NEVER be sent to an AI/LLM or
  # any external service. The Deere standard number itself is stripped from the output (it must not appear on the drawing).
  #
  #   Rfqs::StandardRequirement.call(pdf_bytes, code: "JDS G113")  # => "requirement text…" (a few points) or "" if none
  class StandardRequirement
    # Section headings whose body is the supplier requirement, best first.
    HEADING = /\A\d*\.?\d*\s*(SCOPE|REQUIREMENTS?|GENERAL(?:\s+REQUIREMENTS?)?|MATERIAL(?:S)?|PURPOSE|APPLICATION)\b/i
    # A line that starts a new numbered/lettered section (so we stop copying the current one).
    NEXT_SECTION = /\A(\d+(\.\d+)*|[A-Z])[.)]\s+[A-Z]/
    # Front matter / boilerplate to drop.
    NOISE = /\b(DEERE|JOHN\s+DEERE|DEERE\s*&\s*COMPANY|CONFIDENTIAL|PROPRIETARY|COPYRIGHT|ALL RIGHTS RESERVED|PRINTED COPY|
             UNCONTROLLED|SUPERSEDES|SUMMARY\s+OF\s+CHANGES|LIST\s+OF\s+(?:TABLES|FIGURES)|FOREWORD|
             BENEFIT\s+OF\s+THE\s+COMPANY|THE\s+COMPANY|DISCLAIM\w*|REPRESENTATION|WARRANT\w*|PATENT\w*|DISTRIBUTION|COMPANY\s+USE|ELECT\s+TO\s+USE|APPLICABLE\s+LAW|LIABILIT\w*|FURNISHING\s+PRODUCTS|IN\s+POSSESSION\s+OF|EFFECTIVE\s+DATE|REVISION\s+HISTORY|TABLE\s+OF\s+CONTENTS|PAGE\s+\d+\s+OF\s+\d+)\b/ix
    # A JDSN standard number token (JDM H30, JDS-G113 …) — stripped so no Deere standard number reaches the drawing.
    # Any dash: Deere's PDFs write "JDS–G25" with an en dash.
    STD_TOKEN = /\bJD[A-Z]{1,3}[[:space:]\u00A0\-\u2010-\u2015]*[A-Z]{0,3}[\-\u2010-\u2015]?\d{1,5}[A-Z]?\b/i
    # A table-of-contents line ("2 Abbreviations and Acronyms ........ 3"): never a requirement.
    TOC = /\.{4,}|…{2,}|(?:\.\s){4,}/
    MAX_CHARS = 900
    MAX_POINTS = 5

    def self.call(pdf_data, code: nil)
      new(pdf_data, code).call
    end

    # Extract the requirement from a downloaded standard and write it onto every drawing that references it (the way a
    # person pastes it in by hand), except where a person wrote the note. No-op if the standard has no file or nothing
    # extractable.
    def self.apply!(standard)
      return "" unless standard&.file&.attached?
      # A drawing-practice standard (JDS-G113, how Deere draws its drawings): nothing in it for a supplier to make (SOP
      # step 8: "copy only the requirement the supplier needs"), so no note.
      return "" if standard.drawing_practice?

      data = standard.file.download
      text = call(data, code: standard.code)
      # A note a person wrote or cleared (Edit note: requirement_manual) is theirs: never written over.
      refs = RfqDrawingStandard.where(rfq_standard_id: standard.id, requirement_manual: false).to_a
      changed = []
      write = lambda do |ds, note|
        next if note.blank? || ds.requirement == note

        ds.update_columns(requirement: note, updated_at: Time.current)
        changed << ds.rfq_drawing_id
      end
      # A steel grade written the JDM way ("JDM 5160H HRS"): the grade itself, with the public equivalents JDM A0's table
      # lists for it (ASTM A322 5160 …), not the standard's scope.
      grades, others = refs.partition { |ds| StandardReferences.steel_grade(ds.reference) }
      grades.each { |ds| write.(ds, grade_note(data, StandardReferences.steel_grade(ds.reference))) }
      # A paint call-out ("JDM F11T1X"): the colour and quality class it codes, not the paint standard's scope.
      paints, others = others.partition { |ds| StandardReferences.paint_callout(ds.reference) }
      paints.each { |ds| write.(ds, paint_note(ds.reference)) }
      others.each { |ds| write.(ds, text) }
      # A drawing already sanitised without this note (or with an older one) is sanitised again to carry it
      # (RfqPrepareJob takes "none"), as after Edit note.
      RfqDrawing.where(id: changed.uniq, sanitise_status: %w[ready approved]).update_all(sanitise_status: "none", updated_at: Time.current)
      text
    end

    # "MATERIAL: STEEL GRADE 5160H (EQUIVALENT ASTM A322 5160 / SAE J404 5160)" from JDM A0's equivalents table (rows
    # "5160   ASTM A322   5160   North America"). Only North American equivalents, at most two.
    def self.grade_note(pdf_data, grade)
      base = grade[/\A\d{4}/]
      text = Dir.mktmpdir("standard") do |dir|
        path = File.join(dir, "standard.pdf")
        File.binwrite(path, pdf_data)
        Open3.capture3("pdftotext", "-layout", path, "-").first
      end
      equivalents = text.lines.filter_map do |line|
        m = line.match(/\A\s*#{base}\s{2,}((?:ASTM|SAE)\s+[A-Z0-9\/]+)\s{2,}(\S+)\s{2,}North America/)
        "#{m[1]} #{m[2]}" if m
      end.uniq.first(2)
      note = "MATERIAL: STEEL GRADE #{grade}"
      equivalents.any? ? "#{note} (EQUIVALENT #{equivalents.join(' / ')})" : note
    end

    PAINT_KIND = { "F9" => "PAINT", "F11" => "FINISH PAINT", "F12" => "PRIMER" }.freeze

    # "JDM F11T1X" => "PAINT: FINISH PAINT, LOW GLOSS BLACK, QUALITY CLASS 1 (CLASS REQUIREMENTS MODIFIED OR ADDED: SEE
    # DRAWING NOTES)". The colour name comes from the colours standard's table (row "F9T   Low Gloss Black   Paint …").
    # nil when the colour is not in the table or its name is a brand name (… Deere Green): a person writes that note.
    def self.paint_note(reference)
      std, colour, klass, modified = StandardReferences.paint_callout(reference)
      return nil unless std

      colours = RfqStandard.find_by(code: "JDM F9")
      return nil unless colours&.file&.attached?

      table = Dir.mktmpdir("standard") do |dir|
        path = File.join(dir, "standard.pdf")
        File.binwrite(path, colours.file.download)
        Open3.capture3("pdftotext", "-layout", path, "-").first
      end
      name = table.lines.filter_map { |l| l[/\A\s*F9#{colour}\s{2,}(\S.*?)\s{2,}(?:Paint|Primer|Label|Powder|Plastic)/i, 1] }.first
      return nil if name.blank? || name.match?(/DEERE|JOHN|\bJ[DX]\b|\*/i)

      note = "PAINT: #{[ (PAINT_KIND[std] unless std == "F9"), name.upcase ].compact.join(', ')}"
      note += ", QUALITY CLASS #{klass}" if klass
      note += " (CLASS REQUIREMENTS MODIFIED OR ADDED: SEE DRAWING NOTES)" if modified
      note
    end

    def initialize(pdf_data, code = nil)
      @pdf_data = pdf_data
      @code = code.to_s
    end

    def call
      lines = clean(read_text)
      return "" if lines.empty?

      # Only a real section (Scope / Requirements / General / Material …). Without one, no note: the first text of a standard
      # is its front matter (legal notices, change summaries), never a supplier requirement; a person writes it instead.
      format(section(lines))
    end

    private

    def read_text
      Dir.mktmpdir("standard") do |dir|
        path = File.join(dir, "standard.pdf")
        File.binwrite(path, @pdf_data)
        out, _err, status = Open3.capture3("pdftotext", "-layout", "-f", "1", "-l", "8", path, "-")
        status.success? ? out : ""
      end
    rescue StandardError
      ""
    end

    # One squished line per source line, with noise, page numbers and standard-number tokens dropped.
    def clean(text)
      text.to_s.split("\n").map do |line|
        line.gsub(STD_TOKEN, " ").gsub(/\s+/, " ").strip
      end.reject do |line|
        line.empty? || line.match?(NOISE) || line.match?(TOC) || line.match?(/\A[\d.\s()\-]+\z/) || line.length < 3
      end
    end

    # The body of the first requirement section (Scope/Requirements/General/Material…): the lines after its heading up to
    # the next section heading, boilerplate run, or the character cap.
    def section(lines)
      start = lines.index { |l| l.match?(HEADING) }
      return nil unless start

      collected = []
      lines[(start + 1)..].to_a.each do |line|
        break if line.match?(HEADING) || line.match?(NEXT_SECTION)

        collected << line
        break if collected.join(" ").length >= MAX_CHARS
      end
      collected = [ lines[start].sub(HEADING, "").strip ].reject(&:empty?) + collected if collected.empty?
      collected.presence
    end

    # Mostly real words (not OCR debris such as "I I Compliance with . • G G N N" or a garbled scan): else no note, and
    # a person writes it (Edit note).
    def readable?(text)
      tokens = text.split
      return false if tokens.size < 5

      words = tokens.count { |t| t.match?(/\A[[:alpha:]][[:alpha:]'’\-]{2,}[,.;:)]?\z/) }
      junk = tokens.count { |t| t.match?(/[&@#~^|<>{}]|[[:alpha:]]\d|\d[[:alpha:]]{2,}/) && !t.match?(/\A\d+(?:\.\d+)?(?:mm|µm|um|HRC|HB|MPa|%)?\z/i) }
      words.to_f / tokens.size >= 0.6 && junk <= tokens.size * 0.02 && !text.match?(/(?:\b[A-Z]\b\s+){3,}/)
    end

    # Join, cap at a sentence boundary, split into up to five points (keeping any natural numbering/bullets).
    def format(body)
      return "" if body.blank?

      # Again on the joined text: a reference split over two lines ("JDM" | "F15") only shows up here.
      text = body.join(" ").gsub(/[[:space:]]+/, " ").gsub(STD_TOKEN, " ").gsub(/\bJD[A-Z]{1,3}\b/, " ").gsub(/[[:space:]]+/, " ").strip
      return "" unless readable?(text)
      text = text[0, MAX_CHARS].sub(/\s+\S*\z/, "") if text.length > MAX_CHARS
      points = text.split(/(?<=[.;])\s+(?=[A-Z0-9])/).map { |s| s.strip.sub(/\A[•\-•]\s*/, "").sub(/\A\d+[.)]\s*/, "") }
                   .reject(&:blank?)
      points = [ text ] if points.empty?
      points.first(MAX_POINTS).join("\n")
    end
  end
end
