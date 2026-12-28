require "open3"
require "tmpdir"

module Rfqs
  # SOP Part F (drawing sanitisation) for one Deere drawing, by rebuilding it as an image (the method chosen on
  # 2026-12-07): nothing of the original PDF survives, so no hidden Deere data can either (text layer, metadata, layers,
  # annotations, embedded files are all left behind by construction).
  #
  # Deere drawings exported from Creo draw every visible letter as lines; their real text is an invisible search layer
  # (render mode 3) on top. That layer is used only to FIND things (pdftotext -bbox-layout gives each word's box):
  #
  # * the Deere part number, every place it appears (the SASH PN is drawn there, at the same size);
  # * the Deere numbers of an assembly's child parts (balloons "E73747", "27x E76370", a note's "E91253 SCREW …"): each
  #   gets its own SASH PN written in its place (Rfqs::SashNumbers.children);
  # * "John Deere", "Deere & Company", the "Essentials by John Deere" box, PERMA-LOC and the like;
  # * confidentiality / proprietary / copyright notices (their whole text block);
  # * Deere standard references (JDM H30, JDS-G113 …): removed here; the requirement note is added by a later step;
  # * dates (origination dates);
  # * the title block (found by its labels, bottom right): blanked entirely, as the SOP says, its people's names and
  #   internal codes with it (what the supplier needs from it, the part name, scale, units, tolerances and material, is
  #   written back as notes; no edge of a blanked region runs through a line of text); and the revision table (its header REV + DATE / DESCRIPTION / BY …): names, dates and
  #   change numbers.
  #
  # The page is rendered at 300 dpi (200 dpi for sheets larger than about 18 in), those boxes' pixels are painted white
  # (true deletion: a white box drawn over a PDF would leave the content underneath), the image becomes a new one-page
  # PDF of the same size with empty metadata, and the SASH PN is written where each Deere PN was.
  #
  # A person still checks every result before it is used (SOP: "Check every drawing before handover"): `preview: true`
  # also returns the original page with each box outlined, coloured by kind, for that check.
  #
  #   result = Rfqs::DrawingSanitiser.call(pdf_bytes, deere_pn: "JXN182059", sash_pn: "NS950281", revision: "A")
  #   result.pdf       # => the sanitised PDF (binary String)
  #   result.filename  # => "NS950281_A.pdf"
  #   result.report    # => { boxes: { part_number: 3, … }, title_block: true, warnings: [] }
  class DrawingSanitiser
    class Error < StandardError; end

    Box = Data.define(:kind, :x0, :y0, :x1, :y1) do
      def width = x1 - x0
      def height = y1 - y0
      def vertical? = height > width * 1.5
      def padded(points) = with(x0: x0 - points, y0: y0 - points, x1: x1 + points, y1: y1 + points)
      def union(other) = with(x0: [ x0, other.x0 ].min, y0: [ y0, other.y0 ].min, x1: [ x1, other.x1 ].max, y1: [ y1, other.y1 ].max)
      def near?(other, gap) = other.x0 <= x1 + gap && other.x1 >= x0 - gap && other.y0 <= y1 + gap && other.y1 >= y0 - gap
    end
    Word = Data.define(:text, :box, :line, :block)
    Result = Data.define(:pdf, :filename, :report, :preview_png)

    DPI = 300
    LARGE_DPI = 200
    LARGE_SIDE = 1300 # points: sheets with a side larger than this render at LARGE_DPI (keeps the image a sane size)
    PAD = 2.5 # points of white around each blanked word, so no stroke edge of a letter survives
    NOTICE = /confidential|proprietary|copyright|rights\s+reserved|trade\s+secret|unpublished|©/i
    # Unimil (Brazil) is a John Deere company: its name and logo come off too. "MOLINE, ILLINOIS 61265" is Deere's
    # address in the title block (the scan path had it; the text path left it on a test drawing, 25 Dec 2026).
    BRAND = /\A(?:john|deere|deere's|deere&|essentials|perma-?loc|unimil|moline|illinois|61265)[[:punct:]®]*\z/i
    # A Deere part number of a child part (SASH feedback 25 Dec 2026, point 9: balloons "E73747", "27x E76370", "57x
    # H125892", a note "E91253 SCREW HEADS …"): 1–3 letters and 4–6 digits, Deere's JX before it or not; or a Deere
    # standard hardware number (19M7865). A quantity glued to it ("27XE76370") is kept apart. JD codes are standards
    # (#standard_boxes); dimensions, zone letters and threads (M10, 11±2, A1) have too few digits.
    CHILD_PN = /\A(?:JX)?(?!JD)[A-Z]{1,3}\d{4,6}\z|\A\d{2}[A-Z]{1,2}\d{4,5}\z/
    # Letters before 4+ digits that are no Deere part: standards bodies (ISO2768, EN10204, SAE1045), change numbers,
    # months (OCT2026).
    NOT_CHILD = /\A(?:ISO|DIN|EN|SAE|ASTM|ANSI|ASME|BS|JIS|GB|IS|NF|UNI|AS|AMS|MIL|NAS|MS|ECN|ECO|DCN|SPC|REV|UNS|HRC|HV|HB|
                   JAN|FEB|MAR|APR|MAY|JUN|JUL|AUG|SEP|SEPT|OCT|NOV|DEC)\d/x
    # A word after a standards body is that body's standard ("ASTM D2000", drawing 60's JXMT3040), and one after GRADE /
    # CLASS / TYPE a material grade ("GRADE SC8620", drawing 75's JXUC15037): not a part.
    STANDARD_BODY = /\A(?:ISO|DIN|EN|SAE|ASTM|ANSI|ASME|BS|JIS|GB|IS|NF|UNI|AS|AMS|MIL|NAS|MS|AWS|AISI|UNS|SPEC|STD|
                       GRADE|GR|CLASS|CL|TYPE|ALLOY)[[:punct:]]*\z/ix
    # Any word that starts with JD is a Deere code: JDM A4, JDS-G113, JD90, and longer ones such as "JDV2-HT4" (heat
    # treatment, RFQ 700285) that the old pattern let through into the material line.
    STANDARD = /\A[[:punct:]]*JD[A-Z0-9-]*[[:punct:]]*\z/ # also "(JDV" in "(JDV 21 INSPECTION)"
    STANDARD_CODE = /\A[A-Z]{0,2}-?\d{1,5}[A-Z]?[[:punct:]]*\z/
    DATE = %r{\A(?:\d{1,2}[-/.](?:\d{1,2}|[A-Z]{3})[-/.]\d{2,4}|\d{4}-\d{2}-\d{2}|\d{1,2}[A-Z]{3}\d{2,4})[[:punct:]]*\z}i
    TITLE_LABEL = /\A(?:drawn|drafter|draftsman|checked|checker|approved|approver|designed|designer|originator|title|scale|sheet|dwg|release|
                      zone|sym|description|change|doc|date|material|matl|part|rev|revision|qty|size|cage|fscm|weight|finish|appr|unit|units|dr|chk|
                      app|eng|mfg|sheets|of|no|number|
                      desenhado|verificado|aprovado|c[óo]digo|descri[çc][ãa]o|revis[ãa]o|nome|data|escala|formato|dimens[ãa]o|peso|folha|
                      opera[çc][ãa]o|di[ée]dro)[[:punct:]]*\z/ix # the English labels, and the Portuguese of Brazilian (Unimil) drawings
    REV_HEADER = /\A(?:rev|revision|revis[ãa]o)[[:punct:]]*\z/i
    REV_COLUMN = /\A(?:date|description|descr|ecn|eco|zone|by|appr|approved|nome|data|descri[çc][ãa]o)[[:punct:]]*\z/i
    # Title-block labels that sit next to a person's name or a date and never appear in engineering notes; the text on the
    # same line and just below (the name/date value) is blanked with the label.
    PERSON_LABEL = /\A(?:originator|drawn|drafter|draftsman|checked|checker|approved|approver|designed|designer|dwg|eng|mfg|appr|released|release|desenhado|verificado|aprovado|nome)[[:punct:]]*\z/i
    PREVIEW_COLOURS = { part_number: "blue", brand: "red", notice: "red", standard: "orange", date: "magenta",
                        title_block: "green", revision_table: "purple", sibling: "blue", child_number: "cyan" }.freeze

    def self.call(...)
      new(...).call
    end

    # `commodity_letter`: the part's letter, for its child parts' SASH PNs (Rfqs::SashNumbers.children; read from the SASH
    # PN when not given). `part_name`: the RFQ line's description, written in the notes when the title block's own part
    # name cannot be read (a scan).
    def initialize(pdf_data, deere_pn:, sash_pn:, revision: nil, preview: false, requirements: nil, commodity_letter: nil, part_name: nil)
      raise Error, "No SASH PN for this part yet: give it one first." if sash_pn.blank?

      @pdf_data = pdf_data
      @deere_pn = normal(deere_pn)
      @sash_pn = sash_pn.to_s.strip
      @revision = revision.to_s.strip.presence
      @preview = preview
      @commodity_letter = commodity_letter.to_s.strip.upcase.presence
      @part_name = part_name.to_s.squish.presence
      @children = [] # child part numbers found: { number:, prefix:, word: Box (the lettering), blank: Box }
      # The requirement notes to add in place of the removed Deere standard references (SOP Part F): [{ ref:, text: }].
      # A blank text leaves a "to be added" skeleton line so the checker fills it before handover.
      @requirements = Array(requirements)
      @warnings = []
    end

    def call
      Dir.mktmpdir("sanitise") do |dir|
        source = File.join(dir, "original.pdf")
        File.binwrite(source, @pdf_data)
        read_layout(source)
        use_drawing_part_number
        @material = material_text
        boxes = @scan ? [] : find_boxes
        png, dpi = render(source, dir)
        if @scan
          boxes = scan_boxes(png, dpi, ocr_page(source, dir, dpi))
        else
          boxes = boxes.map { |b| clipped.include?(b) ? fit_to_ink(png, dpi, b, clipped[b]) : b }
          boxes += margin_strips(png, dpi)
        end
        grid = pixels(png, dpi)
        @children.each { |c| c[:ink] ||= grid && ink_extent(grid, c[:word]) } # measured before it is blanked
        boxes = boxes.flat_map { |b| settle(b, grid ? snap_to_rules(grid, b) : b) }
        preview = outline(png, boxes, dpi, dir) if @preview
        lines = grid ? kept_lines(grid, boxes) : []
        lines += frame_lines(grid, @scan_frame) if grid && @scan_frame
        blank(png, boxes, dpi, lines)
        @grid = grid && grid.merge(blanked: boxes.map { |b| rectangle(b, dpi).scan(/\d+/).map(&:to_i) }, lines: lines)
        # The requirement notes go into the bottom-RIGHT corner we cleared (where the Deere title block / codes were). Use
        # the title-block boxes on the right side and anchor to their lower-right so the note sits in that corner, clear of
        # the kept engineering notes on the left; if none were found there, use a bottom-right rectangle.
        # The requirement notes (and the kept material) go inside the cleared bottom-right title block, never above it
        # where the drawing's own views are.
        block = boxes.select { |b| b.kind == :title_block && b.x0 >= @width * 0.55 && b.y1 >= @height * 0.95 }.max_by { |b| b.width * b.height }
        area = if @scan_area
                 @scan_area
        elsif block
                 Box.new(kind: :title_block, x0: block.x0 + 4, y0: block.y0 + 4, x1: [ block.x1, @width * 0.985 ].min, y1: @height * 0.985)
        else
                 Box.new(kind: :title_block, x0: @width * 0.78, y0: @height * 0.86, x1: @width * 0.97, y1: @height * 0.98)
        end
        stamps = boxes.select { |b| b.kind == :part_number }
        @child_numbers = number_children(boxes)
        @facts = @scan ? @scan_facts.to_h.merge(part_name: (@part_name if @scan_area)).compact : title_facts(boxes)
        @stamps = stamps + @children.map { |c| c[:word] }
        pdf = build_pdf(png, stamps, inside_lines(area, lines, dpi / 72.0, stamps))
        Result.new(pdf: pdf, filename: filename, report: report(boxes), preview_png: preview)
      end
    end

    private

    # The words of page 1 with their line and block, from the invisible text layer (box coordinates in points, origin top
    # left, as the rendered image).
    def read_layout(source)
      out, err, status = Open3.capture3("pdftotext", "-f", "1", "-l", "1", "-bbox-layout", source, "-")
      raise Error, "Could not read the drawing (#{err.strip.presence || 'pdftotext failed'})." unless status.success?

      doc = Nokogiri::HTML(out)
      page = doc.at("page") or raise Error, "The drawing has no page."
      @width = page["width"].to_f
      @height = page["height"].to_f
      @words = []
      doc.css("block").each_with_index do |block, b|
        block.css("line").each_with_index do |line, l|
          line.css("word").each { |w| @words << Word.new(text: w.text.strip, box: box_of(w), line: [ b, l ], block: b) }
        end
      end
      # Few words: a scanned drawing (its lettering is a picture, as 622953's N164595, or lines, as 705250's M157573: only a
      # printed banner is text), cleaned by Rfqs::ScanSanitiser; except Deere's one-line "Spec Callout Report" for a
      # standard screw (622953's 19H3167), real text, cleaned as text but with no title block to look for.
      if @words.size < SCAN_BELOW
        # (a drawing exported with its lettering as lines holds no image either: only the report's own words decide)
        @report = @words.map(&:text).join(" ").match?(/Spec\s+Callout/i)
        @scan = !@report
      end
    end

    SCAN_BELOW = 40 # text-layer words: fewer means a scan

    # A scanned drawing: its regions found by its lines and OCR (Rfqs::ScanSanitiser), and the few text-layer words (the
    # "John Deere Confidential … Printed … By <name>" banner) by the usual finders. A scan it cannot clean carries a
    # "Scanned drawing" warning, which Rfqs::SanitiseDrawing treats as blocking; its OCR check of the result stays the gate.
    def scan_boxes(png, dpi, ocr = nil)
      scan = ScanSanitiser.new(png: png, dpi: dpi, width: @width, height: @height, deere_pn: @deere_pn, ocr_png: ocr).call
      @warnings.concat(scan.warnings)
      @scan_area = scan.notes_area
      @scan_frame = scan.frame
      @scan_facts = scan.facts
      @children = scan.children
      core = @deere_pn.delete_prefix("JX")
      text_pn = @words.select { |w| normal(w.text).include?(@deere_pn) || (core.length >= 5 && normal(w.text).include?(core)) }
                      .map { |w| w.box.with(kind: :part_number).padded(PAD) }
      dates = @words.select { |w| w.text.match?(DATE) }.map { |w| w.box.with(kind: :date).padded(PAD) }
      text_pn + brand_boxes + notice_boxes + standard_boxes + dates + scan.boxes + @children.map { |c| c[:blank] }
    end

    OCR_LIMIT = 30_000 # pixels: tesseract reads no larger image

    # A large sheet is cleaned at LARGE_DPI, but OCR there missed balloons that Rfqs::SanitiseDrawing's check then read at
    # 300 dpi (the JXAE49261 look-alike, 25 Dec 2026: "E80451", "4x E86509"): its words are read on a 300 dpi copy.
    def ocr_page(source, dir, dpi)
      return nil if dpi >= DPI || [ @width, @height ].max / 72.0 * DPI > OCR_LIMIT

      base = File.join(dir, "ocr")
      run("pdftoppm", "-f", "1", "-l", "1", "-r", DPI.to_s, "-gray", "-png", "-singlefile", source, base)
      "#{base}.png"
    end

    def box_of(node, kind = nil)
      Box.new(kind: kind, x0: node["xmin"].to_f, y0: node["ymin"].to_f, x1: node["xmax"].to_f, y1: node["ymax"].to_f)
    end

    def find_boxes
      boxes = []
      boxes.concat(part_number_boxes)
      boxes.concat(sibling_boxes)
      boxes.concat(child_boxes)
      boxes.concat(brand_boxes)
      boxes.concat(notice_boxes)
      boxes.concat(standard_boxes)
      boxes.concat(@words.select { |w| w.text.match?(DATE) }.map { |w| w.box.with(kind: :date).padded(PAD) })
      # The regions: their edges are kept off lines of text once they sit on the sheet's rules (#settle).
      @people = person_boxes
      @regions = (@people + title_blocks + revision_tables).to_set
      boxes.concat(@regions.to_a)
      boxes
    end

    # A region's edge never runs through a line of text (SASH feedback 25 Dec 2026, point 7: a blank box cut a note in
    # two, "NOTE: E91253 SCREW HEADS MU…"; a person's box cut the tops off the SCALE row under it). Done after the box is
    # snapped onto the table's own border (#snap_to_rules), which already keeps it off the notes beside the block.
    def settle(original, box)
      return [ box ] unless @regions&.include?(original)

      self.class.uncut(box, @text_lines ||= text_lines, leave_out: !@people.include?(original))
    end

    # The text lines of the page as boxes: pdftotext's lines, cut where two words are far apart (two cells side by side).
    def text_lines
      @words.group_by(&:line).values.flat_map do |ws|
        ws.sort_by { |w| w.box.x0 }.chunk_while { |a, b| b.box.x0 - a.box.x1 < [ a.box.height, b.box.height ].max * 1.5 }
          .map { |run| run.map(&:box).reduce(:union) }
      end
    end

    CUT_SLACK = 1.0 # points: a line this close to a box's edge counts as cut by it; one this far past it as inside

    # `box` with no edge through a text line (boxes in points), as one or more boxes: a line mostly inside it is blanked
    # whole with it (a box of its own: growing the region's edge to it would blank everything along that edge, as the
    # side strip of drawing 62 did over a dimension); a line mostly outside is left out whole, by moving the one edge
    # that loses the least of the box, or, when that would uncover other text the box held (a person's name under its
    # caption: drawing 59's ORIGINATOR), by cutting the line's own rectangle out of the box. `leave_out: false` (a
    # person's box, inside the title block, where a line under it may be the name): every line it touches is blanked
    # whole. Used by both paths (word boxes from the text layer, or OCR's).
    def self.uncut(box, lines, leave_out: true)
      boxes = [ box ]
      whole = []
      lines.each do |line|
        boxes = boxes.flat_map do |b|
          next [ b ] if line.x0 >= b.x0 - CUT_SLACK && line.x1 <= b.x1 + CUT_SLACK && line.y0 >= b.y0 - CUT_SLACK && line.y1 <= b.y1 + CUT_SLACK

          # (a line's box is about its capitals' height: one only touching the edge still loses its letters' tops)
          l = line.padded(CUT_SLACK)
          shared = overlap(l, b)
          next [ b ] unless shared.positive?

          if !leave_out || shared >= l.width * l.height * 0.5
            # (a stroke font draws a little past its text box: drawing 66's "NOZZLE" kept a sliver at 1.5 points)
            whole << line.padded([ 1.5, line.height * 0.25 ].max).with(kind: b.kind)
            next [ b ]
          end
          options = []
          options << b.with(x0: l.x1 + 1.5) if l.x0 < b.x0 && l.x1 < b.x1
          options << b.with(x1: l.x0 - 1.5) if l.x1 > b.x1 && l.x0 > b.x0
          options << b.with(y0: l.y1 + 1.5) if l.y0 < b.y0 && l.y1 < b.y1
          options << b.with(y1: l.y0 - 1.5) if l.y1 > b.y1 && l.y0 > b.y0
          best = options.select { |o| o.width.positive? && o.height.positive? && lines.none? { |m| !m.equal?(line) && overlap(m, o) < overlap(m, b) - 0.01 } }
                        .max_by { |o| o.width * o.height }
          best ? [ best ] : carve(b, line.padded(1.5))
        end
      end
      boxes + whole.uniq
    end

    # `box` without the rectangle `hole`: up to four boxes round it.
    def self.carve(box, hole)
      h = hole.with(x0: [ hole.x0, box.x0 ].max, y0: [ hole.y0, box.y0 ].max, x1: [ hole.x1, box.x1 ].min, y1: [ hole.y1, box.y1 ].min)
      [ box.with(y1: h.y0), box.with(y0: h.y1), box.with(y0: h.y0, y1: h.y1, x1: h.x0), box.with(y0: h.y0, y1: h.y1, x0: h.x1) ]
        .select { |b| b.width > 0.5 && b.height > 0.5 }
    end

    def self.overlap(a, b)
      [ [ a.x1, b.x1 ].min - [ a.x0, b.x0 ].max, 0 ].max * [ [ a.y1, b.y1 ].min - [ a.y0, b.y0 ].max, 0 ].max
    end

    # "27x E76370" → ["27x", "E76370"] for a word that is (or ends in) a child part's Deere number; nil otherwise.
    # `before`: the word in front of it on its line.
    def self.child_number(text, before = nil)
      return nil if before.to_s.strip.match?(STANDARD_BODY)

      word = text.to_s.strip.gsub(/\A[[:punct:]]+|[[:punct:]]+\z/, "")
      prefix = word[/\A\d{1,3}[xX](?=[A-Za-z])/]
      core = (prefix ? word.delete_prefix(prefix) : word).upcase
      core.match?(CHILD_PN) && !core.match?(NOT_CHILD) ? [ prefix, core ] : nil
    end

    # The child parts' Deere numbers in the text layer (not this part's own number, nor its mirror part's: those are
    # #part_number_boxes and #sibling_boxes). Each is blanked and gets its SASH PN written in its place (#number_children).
    # Its white box reaches no further to the sides than halfway to the next word (it sits inside a note's sentence).
    def child_boxes
      core = @deere_pn.delete_prefix("JX")
      @words.filter_map do |w|
        before = @words.select { |o| o.line == w.line && o.box.x1 <= w.box.x0 + 1 }.max_by { |o| o.box.x1 }
        prefix, number = self.class.child_number(w.text, before&.text)
        next unless number

        bare = number.delete_prefix("JX")
        next if bare.include?(core) || core.include?(bare) || sibling?(bare)

        row = @words.select { |o| o.line == w.line && !o.equal?(w) }
        gap = row.map { |o| o.box.x0 >= w.box.x1 ? o.box.x0 - w.box.x1 : w.box.x0 - o.box.x1 }.select { |g| g >= 0 }.min
        side = gap ? (gap / 2.0 - 0.3).clamp(0.6, PAD) : PAD
        box = w.box.with(kind: :child_number, x0: w.box.x0 - side, x1: w.box.x1 + side, y0: w.box.y0 - PAD, y1: w.box.y1 + PAD)
        box = clear_of_neighbours(box, [ w ])
        room = row.map { |o| o.box.x0 - w.box.x1 }.select { |g| g >= 0 }.min
        @children << { number: number, prefix: prefix, word: w.box, blank: box, room: room }
        box
      end
    end

    # The SASH PN of each child part found (Rfqs::SashNumbers.children), and its stamp: none for one inside a region that
    # is blanked whole (the revision table, the title block): it is not on the cleaned drawing at all.
    def number_children(boxes)
      return {} if @children.empty?

      regions = boxes.select { |b| %i[title_block revision_table notice].include?(b.kind) }
      @children.reject! { |c| regions.any? { |r| inside?(c[:word], r) } }
      numbers = SashNumbers.children(@children.map { |c| c[:number] }, parent_pn: @deere_pn, parent_sash: @sash_pn, letter: @commodity_letter)
      @children.each { |c| c[:sash] = numbers[c[:number]] }
      # for the person who checks the drawing (not blocking): which child numbers were replaced, and by what
      @warnings << "Child part numbers replaced by SASH PNs: #{numbers.map { |d, n| "#{d} → #{n}" }.join(', ')}." if numbers.any?
      @children.to_h { |c| [ c[:number], c[:sash] ] }
    end

    def inside?(inner, outer)
      inner.x0 >= outer.x0 - 1 && inner.y0 >= outer.y0 - 1 && inner.x1 <= outer.x1 + 1 && inner.y1 <= outer.y1 + 1
    end

    # The title block's MATERIAL cell (SOP Part F: keep the material spec): the words just under the label, written back as
    # a plain note after the title block is blanked. Deere standard references and brand words are left out of it.
    def material_text
      # The title block's MATERIAL caption, not the word inside a drawing note ("RUBBER MATERIAL: NEOPRENE BLEND").
      # "MATL" on older sheets (RFQ 3902886: MATL / PURCHASE / 7/16-14 UNC-2A / SPECIAL … / HEX HEAD CAP SCREW).
      label = @words.select { |w| w.text.match?(/\A(?:MATERIAL|MATL)[[:punct:]]*\z/i) && w.box.x0 > @width * 0.55 && w.box.y0 > @height * 0.55 && caption?(w) }
                    .max_by { |w| w.box.x0 }
      return nil unless label

      # The cell ends at the next label to its right on the label's row (Unimil: MATERIAL | DIMENSÃO | PESO).
      right = @words.select { |w| (w.box.y0 - label.box.y0).abs < 3 && w.box.x0 > label.box.x1 && w.text.match?(TITLE_LABEL) }.map { |w| w.box.x0 }.min
      right = [ right || Float::INFINITY, label.box.x0 + 200 ].min
      # … and at the next label under it in its column (Unimil: MATERIAL above CÓDIGO / DESCRIÇÃO), below the value's first
      # row (the value itself can hold a label word: "MULTI MATERIAL ASSEMBLY SEE NOTES").
      column = ->(w) { w.box.x0 >= label.box.x0 - 3 && w.box.x0 < right }
      first_row = @words.select { |w| w.box.y0 > label.box.y1 - 1 && column.(w) && w.box.y0 < label.box.y1 + 40 }.map { |w| w.box.y0 }.min
      below = first_row && @words.select { |w| w.box.y0 > first_row + 2 && column.(w) && w.text.match?(TITLE_LABEL) && label_only_on_row?(w) }.map { |w| w.box.y0 }.min
      bottom = [ below || Float::INFINITY, label.box.y1 + 40 ].min
      value = @words.select { |w| w.box.y0 > label.box.y0 && w.box.y0 < bottom && column.(w) }
                    .reject { |w| w.text.match?(TITLE_LABEL) && label_only_on_row?(w) } # another cell's caption
      # A value on the caption's own row ("MATERIAL: STEEL") is the whole value: the rows under it are other cells (test
      # drawing JXA75275 printed the APPROVED cell under it, "C. ENGINEER DATE 03-NOV-2026", as the material).
      same_row = @words.select { |w| (w.box.y0 - label.box.y0).abs < 3 && w.box.x0 >= label.box.x1 - 1 && w.box.x0 < right }
      value = same_row.sort_by { |w| w.box.x0 } if same_row.any?
      # A person's name or a date is never printed: a line holding a person's caption or a date is another cell.
      other_cell = @words.group_by(&:line).select { |_, ws| ws.any? { |w| w.text.match?(PERSON_LABEL) || w.text.match?(DATE) || w.text.match?(/\ADATE[[:punct:]]*\z/i) } }.keys.to_set
      value = value.reject { |w| other_cell.include?(w.line) || w.text.match?(DATE) }
      kept = []
      value.each_with_index do |w, i|
        after_standard = i.positive? && value[i - 1].text.match?(STANDARD) && w.text.match?(STANDARD_CODE)
        next if w.text.match?(STANDARD) || after_standard || w.text.match?(BRAND) || normal(w.text).include?(@deere_pn)

        kept << w.text
      end
      kept.join(" ").squish.presence
    end

    RATIO = /\A(?:\d+(?:[.,]\d+)?:\d+(?:[.,]\d+)?|NTS|NONE|FULL)\z/i
    UNITS = /\A(?:METRIC|MILLIMET(?:ER|RE)S?|INCH(?:ES)?|INCH-POUND)[[:punct:]]*\z/i
    TOLERANCE = /TOLERANC|UNLESS\s+OTHERWISE|UNTOLERANCED|±/i

    # SASH feedback 25 Dec 2026, point 7: what a supplier needs from the title block — the part name, the scale, the units,
    # the general tolerances — is written back as notes when the title block was blanked (its Deere names, codes, people
    # and dates are not). Only what was blanked is written (a cell left on the sheet is not repeated). { part_name:,
    # scale:, units:, tolerances: [] }
    def title_facts(boxes)
      blanked = boxes.reject { |b| %i[part_number child_number].include?(b.kind) }
      covered = ->(w) { blanked.any? { |b| inside?(w.box, b) } }
      zone = @words.select { |w| w.box.x0 > @width * 0.45 && w.box.y0 > @height * 0.5 }
      facts = {}
      return facts if @report

      lines = zone.group_by(&:line)
      # the value beside its caption, else just under it
      value_of = lambda do |label, pattern = nil|
        right = lines[label.line].select { |w| w.box.x0 > label.box.x1 - 1 }.sort_by { |w| w.box.x0 }
        # "Under" starts below the caption's middle: a value tucked close under it can start a little above the
        # caption's bottom edge (RFQ 714253: "1:1" 1.3 pt above the bottom of "SCALE"), and was missed (point 7).
        right = zone.select { |w| w.box.y0 > label.box.y0 + label.box.height / 2.0 && w.box.y0 < label.box.y1 + 30 && (w.box.x0 - label.box.x0).between?(-3, 150) }
                    .sort_by { |w| [ w.box.y0.round, w.box.x0 ] } if right.empty?
        pattern ? right.find { |w| w.text.match?(pattern) }&.text : clean_words(right.take_while { |w| !(w.text.match?(TITLE_LABEL) && (caption?(w) || w.text.end_with?(":"))) })
      end
      scale = zone.find { |w| w.text.match?(/\ASCALE[[:punct:]]*\z/i) && caption?(w) && !view_label?(w) && covered.(w) }
      facts[:scale] = scale && value_of.(scale, RATIO)
      title = zone.find { |w| w.text.match?(/\ATITLE[[:punct:]]*\z/i) && caption?(w) && covered.(w) }
      facts[:part_name] = (title && value_of.(title)).presence
      facts[:part_name] ||= @part_name if blanked.any? { |b| b.kind == :title_block && b.x0 > @width * 0.5 && b.y1 >= @height * 0.95 }
      units = zone.select { |w| w.text.match?(UNITS) && covered.(w) && (lines[w.line].size <= 4 || lines[w.line].any? { |o| o.text.match?(/\ADIMENSION/i) }) }
      facts[:units] = units.map { |w| clean_words(lines[w.line]) }.uniq.join(", ").presence
      facts[:tolerances] = lines.values.select { |ws| ws.map(&:text).join(" ").match?(TOLERANCE) && ws.all?(&covered) }
                                .map { |ws| clean_words(ws) }.compact.uniq
      facts.compact
    end

    # Words of a kept title-block value as text, with Deere's codes, names, dates and part numbers left out.
    def clean_words(words)
      kept = []
      words.sort_by { |w| [ w.box.y0.round, w.box.x0 ] }.each_with_index do |w, i|
        after_standard = i.positive? && words[i - 1].text.match?(STANDARD) && w.text.match?(STANDARD_CODE)
        next if w.text.match?(STANDARD) || after_standard || w.text.match?(BRAND) || w.text.match?(DATE) || w.text.match?(PERSON_LABEL)
        next if normal(w.text).include?(@deere_pn) || self.class.child_number(w.text)

        kept << w.text
      end
      kept.join(" ").squish.sub(/\s+(?:PER|TO|SEE|IAW)[[:punct:]]*\z/i, "").presence
    end

    # The notes written for the title block's facts (#title_facts), before the material and the requirements.
    def fact_entries
      f = @facts.to_h
      entries = []
      entries << "PART NAME: #{f[:part_name].upcase}" if f[:part_name].present?
      entries << "SCALE: #{f[:scale].upcase}" if f[:scale].present?
      entries << (f[:units].to_s.match?(/\s/) ? f[:units].upcase : "UNITS: #{f[:units].upcase}") if f[:units].present?
      entries.concat(Array(f[:tolerances]).map(&:upcase))
      entries.map { |t| { heading: t, points: [] } }
    end

    # A label word that is the cell's own caption (alone on its pdftotext line), not a word inside a value.
    def label_only_on_row?(word)
      @words.count { |w| w.line == word.line } == 1
    end

    DEERE_PN_LIKE = /\A(?:JX)?[A-Z]{1,3}\d{4,}[A-Z]?\z/

    # Deere sometimes attaches the drawing of the part under another number (RFQ 725037: line JXAN231796, drawing
    # "PART NUMBER JXA22050"). When the line's number is nowhere on the drawing, the number in the drawing's own
    # PART NUMBER field is the Deere PN that is replaced by the SASH PN (so it does not stay readable).
    def use_drawing_part_number
      core = @deere_pn.delete_prefix("JX")
      return if @words.any? { |w| (t = normal(w.text)).include?(@deere_pn) || (core.length >= 5 && t.include?(core)) }

      label = @words.find do |w|
        w.text.casecmp?("PART") &&
          @words.any? { |n| (n.box.y0 - w.box.y0).abs < 3 && n.box.x0 > w.box.x0 && n.box.x0 < w.box.x1 + 30 && n.text.match?(/\A(NUMBER|NO\.?)\z/i) }
      end
      return unless label

      value = @words.select { |w| w.box.y0 > label.box.y0 - 2 && w.box.y0 < label.box.y1 + 40 && w.box.x1 > label.box.x0 - 20 &&
                                 w.box.x0 < label.box.x1 + 200 && normal(w.text).match?(DEERE_PN_LIKE) }
                    .min_by { |w| [ (w.box.y0 - label.box.y0).abs, (w.box.x0 - label.box.x0).abs ] }
      return unless value

      @warnings << "The drawing shows Deere part number #{normal(value.text)} (the RFQ line says #{@deere_pn}): it was replaced by the SASH PN."
      @deere_pn = normal(value.text)
    end

    def part_number_boxes
      core = @deere_pn.delete_prefix("JX")
      found = @words.select do |w|
        text = normal(w.text)
        text.include?(@deere_pn) || (core.length >= 5 && text.include?(core))
      end
      @warnings << "The Deere part number was not found on the drawing, so the SASH PN could not be placed." if found.empty?
      found.map { |w| w.box.with(kind: :part_number).padded(PAD) }
    end

    # The Deere number of the mirror part drawn on the same sheet (N130194 R.H. beside N130195 L.H., RFQ 705250): same
    # letters and length, only the last two digits differ. It is blanked, not replaced: it is not this part.
    def sibling_boxes
      @words.filter_map do |w|
        text = normal(w.text)[/[A-Z]{1,3}\d{4,}[A-Z]?/]
        next unless text && sibling?(text)

        w.box.with(kind: :sibling).padded(PAD)
      end
    end

    # The mirror part's number (see #sibling_boxes): same letters and length as this part's, only the last two digits differ.
    def sibling?(text)
      core = @deere_pn.delete_prefix("JX")
      return false unless (m = core.match(/\A([A-Z]{1,3})(\d{4,})([A-Z]?)\z/))

      text != core && text.size == core.size && text.start_with?("#{m[1]}#{m[2][0..-3]}") && !text.include?(core)
    end

    # A brand word: the word itself; a short line with one (a label such as "Essentials by John Deere" or "Deere &
    # Company"): the whole line.
    def brand_boxes
      @words.select { |w| w.text.match?(BRAND) }.flat_map do |w|
        line = @words.select { |o| o.line == w.line }
        next [ line.map(&:box).reduce(:union).with(kind: :brand).padded(PAD * 4) ] if line.any? { |o| o.text.match?(/\Aessentials/i) } # and its frame

        line.size <= 5 ? line.map { |o| o.box.with(kind: :brand).padded(PAD) } : [ w.box.with(kind: :brand).padded(PAD) ]
      end
    end

    # A notice (confidential, proprietary, copyright …): its whole text block.
    def notice_boxes
      @words.group_by(&:block).filter_map do |_, words|
        next unless words.map(&:text).join(" ").match?(NOTICE)

        words.map(&:box).reduce(:union).with(kind: :notice).padded(PAD)
      end
    end

    # "JDM H30", "JDS-G113", "JDH 612": the standard word and the code after it on the same line.
    # The box cut back, above and below, to halfway between it and any word on another line that it would overlap.
    def clear_of_neighbours(box, own)
      full = box
      @words.each do |w|
        next if own.include?(w)

        b = w.box
        next unless b.x1 > box.x0 && b.x0 < box.x1 && b.y1 > box.y0 && b.y0 < box.y1 # overlaps the padded box

        mid_own = (box.y0 + box.y1) / 2
        mid_other = (b.y0 + b.y1) / 2
        next if (mid_other - mid_own).abs < 2 # same line: a neighbour word to the side, left as it is

        if mid_other > mid_own
          box = box.with(y1: [ box.y1, (own.map { |o| o.box.y1 }.max + b.y0) / 2.0 ].min)
        else
          box = box.with(y0: [ box.y0, (own.map { |o| o.box.y0 }.min + b.y1) / 2.0 ].max)
        end
      end
      clipped[box] = full unless box == full
      box
    end

    # Boxes cut back for a neighbouring line, with the box they had before (see #fit_to_ink).
    def clipped = (@clipped ||= {})

    INK_SEARCH = 6.0 # points an edge may move to reach white
    INK_LEVEL = 160  # grey value below which a pixel is ink

    # pdftotext's word boxes are taller than the letters and the letters do not sit in their middle, so a box cut back
    # halfway between two lines can leave the tops of its letters and cut into the next line (RFQ 700285, "JDHZ 613").
    # Here the image decides: each cut edge moves to the nearest row with no ink across the box (never past the box it had
    # before), and each side moves out while the letters' strokes go on (a stroke font draws wider than its text box).
    def fit_to_ink(png, dpi, box, full)
      scale = dpi / 72.0
      x0 = (box.x0 * scale).floor; x1 = (box.x1 * scale).ceil
      reach = (INK_SEARCH * scale).ceil
      cx0 = [ x0 - reach, 0 ].max
      cx1 = [ x1 + reach, (@width * scale).ceil - 1 ].min
      cy0 = [ (full.y0 * scale).floor, 0 ].max
      cy1 = [ (full.y1 * scale).ceil, (@height * scale).ceil - 1 ].min
      w = cx1 - cx0 + 1
      h = cy1 - cy0 + 1
      return box if w <= 0 || h <= 0

      raw = IO.popen([ "stream", "-map", "i", "-storage-type", "char", "-extract", "#{w}x#{h}+#{cx0}+#{cy0}", png, "-" ], "rb", err: File::NULL, &:read)
      return box unless raw && raw.bytesize >= w * h

      ink = ->(x, y) { raw.getbyte((y - cy0) * w + (x - cx0)) < INK_LEVEL }
      white_row = ->(y) { (x0..x1).none? { |x| x >= cx0 && x <= cx1 && ink.(x, y) } }
      top = (box.y0 * scale).floor.clamp(cy0, cy1)
      bottom = (box.y1 * scale).ceil.clamp(cy0, cy1)
      nearest = ->(edge) { (0..reach).flat_map { |d| [ edge - d, edge + d ] }.find { |y| y.between?(cy0, cy1) && white_row.(y) } }
      top = nearest.(top) || top if box.y0 > full.y0
      bottom = nearest.(bottom) || bottom if box.y1 < full.y1
      return box if bottom <= top

      ink_col = ->(x) { (top..bottom).any? { |y| ink.(x, y) } }
      right = x1
      right += 1 while right < cx1 && ink_col.(right + 1)
      left = x0
      left -= 1 while left > cx0 && ink_col.(left - 1)
      box.with(x0: left / scale, y0: top / scale, x1: (right + 1) / scale, y1: bottom / scale)
    end

    MARGIN = 0.05       # the right part of the sheet searched for the drawing frame
    FRAME_INK = 0.7     # share of the rows a column must be inked in to be the frame's line
    STRIP_HEIGHT = 0.06 # share of the sheet's height from which a block of ink in the margin is a title strip
    STRIP_GAP = 6.0     # points of white a strip may have inside it

    # Deere sheets repeat the part number, version and sheet in a strip turned on its side in the right margin, outside the
    # frame. Often it is outlines, not text (RFQ 705250, "N130194 & 195 JD90 1/1 V"), so no word box finds it: the image
    # does. Right of the frame's line only the zone letters and their ticks are short; any tall block of ink there is the
    # strip and is blanked. A sheet without a frame line near the right edge is left as it is.
    def margin_strips(png, dpi)
      scale = dpi / 72.0
      full_w = (@width * scale).ceil
      h = (@height * scale).ceil
      x_from = (full_w * (1 - MARGIN)).floor
      w = full_w - x_from
      raw = IO.popen([ "stream", "-map", "i", "-storage-type", "char", "-extract", "#{w}x#{h}+#{x_from}+0", png, "-" ], "rb", err: File::NULL, &:read)
      return [] unless raw && raw.bytesize >= w * h

      ink = ->(x, y) { raw.getbyte(y * w + x) < INK_LEVEL }
      inked = (0...w).map { |x| (0...h).step(2).count { |y| ink.(x, y) } }
      frame = (0...w).select { |x| inked[x] * 2 >= h * FRAME_INK }.max
      return [] unless frame

      x0 = frame + 1
      x0 += 1 while x0 < w && inked[x0] * 2 >= h * FRAME_INK # the frame line's own width
      return [] if x0 >= w - 2

      rows = (0...h).select { |y| (x0...w).any? { |x| ink.(x, y) } }
      gap = (STRIP_GAP * scale).ceil
      runs = rows.chunk_while { |a, b| b - a <= gap }.select { |r| r.last - r.first >= h * STRIP_HEIGHT }
      runs.map do |r|
        Box.new(kind: :title_block, x0: (x_from + x0) / scale, y0: r.first / scale, x1: @width, y1: (r.last + 1) / scale).padded(PAD)
      end
    end

    def standard_boxes
      @words.each_with_index.flat_map do |w, i|
        following = @words[i + 1]
        # "STD A17F" (a Spec Callout's "JDM A17F" without its prefix) is a Deere code too
        std = w.text.match?(/\ASTD\z/) && following && following.line == w.line && following.text.match?(STANDARD_CODE)
        next [] unless w.text.match?(STANDARD) || std

        parts = [ w ]
        if following && following.line == w.line && following.text.match?(STANDARD_CODE)
          parts << following
          # a two-part code: "JDM F15 A2C" (class A2C of JDM F15)
          after = @words[i + 2]
          parts << after if after && after.line == w.line && after.text.match?(/\A[A-Z]\d[A-Z]\z/)
        end
        # A code inside a note sits between other lines of the note: its white box stops halfway to them, as full
        # padding clipped them ("1.35 ± 0.15 EFFECTIVE CASE DEPTH", RFQ 700285). The OCR check catches any trace left.
        parts.map { |p| clear_of_neighbours(p.box.with(kind: :standard).padded(PAD), parts) }
      end
    end

    # Each person/date label in the title area (Originator, Drawn, Checked, Approved …, on the right side of the sheet),
    # with the name or date that sits beside and just below it: blanked from a little left of the label to the sheet's
    # right edge, and down far enough to cover the value rows under it (about four lines). These labels never appear in
    # the engineering notes, so blanking rightward from them does not touch the kept content.
    def person_boxes
      @words.select { |w| w.text.match?(PERSON_LABEL) && w.box.x0 > @width * 0.45 }.map do |w|
        rows = [ w.box.height, 8 ].max
        Box.new(kind: :title_block, x0: w.box.x0 - 4, y0: w.box.y0 - 2, x1: @width, y1: [ w.box.y1 + rows * 4, @height ].min)
      end
    end

    # The title block(s): the clusters of title-block labels (Drawn, Checked, Approved, Description, Zone, Sym, Material,
    # Sheet, Rev …) in the right part of the sheet. A Creo drawing often has two — a strip along the top right and a block
    # in the bottom right — so each cluster is blanked, from its label rows out to the nearest top/bottom edge and the
    # right edge. The SASH PN is drawn back on afterwards (build_pdf), so blanking the strip it sits in is fine.
    SENTENCE_WORDS = 6 # words on one pdftotext line from which it is a note, not a title-block caption row

    def title_blocks
      # A caption stands alone; the same word inside a sentence is drawing text ("… ON FINISH MACHINED AREAS", "CENTER 80%
      # OF FACE WIDTH", RFQ 700285: they pulled the title block over a heat-treatment note and a chart).
      # A row of captions (pdftotext often puts DRAWN CHECKED SCALE … on one line) is mostly captions: it still counts.
      sentence = @words.group_by(&:line).select do |_, ws|
        ws.size >= SENTENCE_WORDS && ws.count { |w| w.text.match?(TITLE_LABEL) } * 2 < ws.size
      end.keys.to_set
      labels = @words.select { |w| w.text.match?(TITLE_LABEL) && !sentence.include?(w.line) }
      return [] if @report # a one-line report page has no title block
      if labels.select { |w| w.box.x0 > @width * 0.55 }.size < 3
        @warnings << "No title block was found (right side), so nothing was blanked there."
        return []
      end

      # The top strip (a header band across the top) and the bottom block (bottom-right corner) are each their own band,
      # so growing one never reaches the other or the Notes block that sits to the left of the bottom corner.
      # Only labels on the right side count for it, and it never reaches left of them: a label word inside the drawing's
      # own tables at the top left ("DESIGN DATA SHEET", RFQ 700285) pulled the strip over the gear data.
      # The labels of the strip sit together from the right edge: a label far left of the others (gap over 25 % of the
      # width) belongs to the drawing.
      top_labels = labels.select { |w| w.box.y0 < @height * 0.1 && !w.text.match?(/\AOF\z/i) }.sort_by { |w| -w.box.x0 }
                         .slice_when { |a, b| a.box.x0 - b.box.x1 > @width * 0.25 }.first.to_a
      top_left = top_labels.map { |w| w.box.x0 }.min.to_f - 6
      top = title_box(top_labels, ->(b) { b.y0 < @height * 0.12 && b.x0 > top_left }, :top)
      # The bottom block: only the labels stacked together at the very bottom (a view's "SECTION A-A / SCALE 3:2" higher
      # up is drawing content, not title block: on 8 Dec 2026 it pulled the block up over a section view). The block never
      # grows above its top label row.
      # The brand ("DEERE & COMPANY / Moline, Illinois") sits inside the block and links its upper rows (MATERIAL, the
      # title) to the caption rows below: without it the gap left them out (RFQ 705250).
      # Those upper rows are a box of their own, no wider than they are: one rectangle from the caption rows' left edge
      # would cut the end of a drawing note beside them ("…ADDITIONAL REQUIREMENTS.").
      corner = ->(w) { w.box.x0 > @width * 0.65 && w.box.y0 > @height * 0.55 && !view_label?(w) }
      bottom_labels = bottom_cluster(labels.select(&corner))
      top_row = bottom_labels.map { |w| w.box.y0 }.min
      bottom_labels = extend_left(bottom_labels, labels, top_row) if top_row
      left = [ bottom_labels.map { |w| w.box.x0 }.min.to_f - 6, @width * 0.6 ].min
      bottom = top_row && title_box(bottom_labels, ->(b) { b.y0 >= top_row - 4 && b.x0 > left }, :bottom)
      # Only words over the caption rows count (never a banner such as "ESSENTIALS BY JOHN DEERE" beside the block).
      inside = ->(w) { corner.(w) && w.box.x0 >= bottom_labels.map { |b| b.box.x0 }.min - 6 }
      lines = @words.group_by(&:line)
      logo = ->(w) { (ws = lines[w.line]).size <= 4 && ws.any? { |o| o.text.match?(/\Acompany\z/i) } }
      upper = top_row && upper_rows(labels.select(&inside) + @words.select { |w| w.text.match?(BRAND) && logo.(w) && inside.(w) }, top_row)
      title_core[bottom] = bottom_labels.map { |w| w.box.x0 }.min if bottom
      [ top, bottom, upper, side_strip ].compact
    end

    # Bottom title-block boxes with the left edge of their own labels (see #snap_to_rules).
    def title_core = (@title_core ||= {})

    # The rows of the bottom block above its caption rows, found through the brand words (see #title_blocks).
    def upper_rows(anchors, top_row)
      stacked = bottom_cluster(anchors).select { |w| w.box.y0 < top_row - 4 }
      return nil if stacked.empty?

      upper_top = stacked.map { |w| w.box.y0 }.min
      upper_left = stacked.map { |w| w.box.x0 }.min - 6
      title_box(stacked, ->(b) { b.y0 >= upper_top - 4 && b.x0 > upper_left }, :bottom)
    end

    # A title block that starts left of 65 % of the width (Unimil's: its DESENHADO / MATERIAL / CÓDIGO column sits at about
    # 57 %): the label columns right next to the block's left edge, within its rows, join it. Never left of half the sheet.
    #
    # A label word after an ordinary word on its line is part of a note ("RUBBER MATERIAL: NEOPRENE BLEND", RFQ 4784968),
    # not a caption: it never joins.
    def extend_left(cluster, labels, top_row)
      cluster = cluster.dup
      labels = labels.select { |w| caption?(w) }
      loop do
        left = cluster.map { |w| w.box.x0 }.min
        more = labels.reject { |w| cluster.include?(w) }.select do |w|
          w.box.x0 > @width * 0.5 && w.box.y0 >= top_row - 4 && w.box.x1 <= left + 2 && left - w.box.x1 < @width * 0.08 && !view_label?(w)
        end
        break if more.empty?

        cluster.concat(more)
      end
      cluster
    end

    # A label word that starts its line or follows another label: a caption. After an ordinary word it is part of a note
    # ("RUBBER MATERIAL: NEOPRENE BLEND").
    def caption?(word)
      @lines_by ||= @words.group_by(&:line)
      before = @lines_by[word.line].select { |o| o.box.x1 <= word.box.x0 + 1 }.max_by { |o| o.box.x1 }
      before.nil? || before.text.match?(TITLE_LABEL)
    end

    # Labels joined into one stack from the lowest one up, while the gap to the next label above is small (a title block's
    # rows sit close together; the drawing's own labels are far above it).
    def bottom_cluster(labels)
      sorted = labels.sort_by { |w| -w.box.y0 }
      return [] if sorted.empty?

      gap = [ @height * 0.045, 30 ].max
      cluster = [ sorted.first ]
      sorted.drop(1).each do |w|
        break if cluster.map { |c| c.box.y0 }.min - w.box.y1 > gap

        cluster << w
      end
      cluster
    end

    # "SCALE" / "DETAIL" … under a view's name ("SECTION A-A", "DETAIL A", "VIEW B"): part of the drawing, never title
    # block.
    def view_label?(word)
      near = @words.select { |o| (o.box.x0 - word.box.x0).abs < 80 && o.box.y1 <= word.box.y1 && word.box.y0 - o.box.y1 < 25 }
      near.any? { |o| o.text.match?(/\A(?:section|detail|view)\z/i) }
    end

    # The vertical strip along the right border (Creo: PART NUMBER / VERSION / SHEET / REV, written upward): its words
    # only, not the drawing beside it.
    def side_strip
      words = @words.select { |w| w.box.x0 > @width * 0.95 && w.box.y0 > @height * 0.12 && w.box.y1 < @height * 0.9 }
      return nil if words.none? { |w| w.text.match?(TITLE_LABEL) || normal(w.text).include?(@deere_pn) }

      words.map(&:box).reduce(:union).with(kind: :title_block).padded(PAD * 2)
    end

    # One title-block region from its label words: the box around them, grown only over nearby words inside the same band
    # (`within`), out to the right edge and to the sheet's top (a top strip) or bottom (a bottom corner). The band keeps it
    # away from the drawing and from the Notes block.
    def title_box(labels, within, edge)
      return nil if labels.size < 2

      area = labels.map(&:box).reduce(:union)
      loop do
        grown = @words.map(&:box).select { |b| within.call(b) && b.near?(area, 14) }.reduce(area, :union)
        break if grown == area

        area = grown
      end
      left = area.x0 - 6
      edge == :top ? Box.new(kind: :title_block, x0: left, y0: 0, x1: @width, y1: area.y1 + 6)
                   : Box.new(kind: :title_block, x0: left, y0: area.y0 - 6, x1: @width, y1: @height)
    end

    # The revision table: a line whose words include REV and a column such as DATE / DESCRIPTION / BY, with the rows
    # under it (same columns, close below).
    ROW_GAP = 120 # points between two words of one table row; wider is another thing at the same height
    MAX_TABLE_HEIGHT = 0.35 # of the sheet

    ROW_STEP_MIN = 14 # points: the least gap a revision table grows across to its next row

    def revision_tables
      # Words on one row (same height), not pdftotext's lines: a table's cells are often separate lines (Unimil's).
      # The printed banner ("John Deere Confidential - Copies are uncontrolled - Printed … By …") is blanked as a notice;
      # it is never a table row (at the bottom edge it made a "table" grow up over the drawing, RFQ 700285).
      banner = @words.select { |w| w.text.match?(/\A(confidential|uncontrolled|printed)\z/i) }.map(&:line).to_set
      rows = @words.reject { |w| banner.include?(w.line) }.sort_by { |w| w.box.y0 }.chunk_while { |a, b| (b.box.y0 - a.box.y0).abs < 2 }.to_a
      # A row is cut where its words are far apart: a banner at the same height ("John Deere Confidential - Printed …",
      # RFQ 700285) is not part of the table's header, and joining it made the "table" the whole sheet wide.
      cells = rows.flat_map { |line| line.sort_by { |w| w.box.x0 }.chunk_while { |a, b| b.box.x0 - a.box.x1 < ROW_GAP }.to_a }
      cells.filter_map do |line|
        texts = line.map(&:text)
        next unless texts.any? { |t| t.match?(REV_HEADER) } && texts.any? { |t| t.match?(REV_COLUMN) }

        area = line.map(&:box).reduce(:union)
        row = area.height
        # A header in tiny letters (6 pt, RFQ 705250) under rows 18 pt apart still reaches the first row.
        step = [ row * 1.6, ROW_STEP_MIN ].max
        # Deere's table has its header on top and the rows below; a header in the lower half of the sheet (Unimil's) has
        # its rows above it, so the table grows upwards too.
        upwards = area.y0 > @height * 0.5
        loop do
          below = @words.map(&:box).select do |b|
            in_x = b.x0 >= area.x0 - row && b.x1 <= area.x1 + row
            down = b.y0 >= area.y0 && b.y0 <= area.y1 + step
            up = upwards && b.y1 <= area.y1 && b.y1 >= area.y0 - step
            in_x && (down || up)
          end
          grown = below.reduce(area, :union)
          break if grown == area
          # A revision table is a strip of rows, never most of the sheet: growing past MAX_TABLE_HEIGHT means it ran into
          # the drawing itself, so it stops there.
          break if grown.height > @height * MAX_TABLE_HEIGHT

          area = grown
        end
        # The columns left of the header's cell (SYM, DESCRIPTION: the header row was cut at a wide gap) are the same
        # rows: words inside the table's height, a table gap or less from its left edge, join it (RFQ 705250).
        loop do
          side = @words.map(&:box).select do |b|
            b.y0 >= area.y0 - 2 && b.y1 <= area.y1 + 2 && b.x1 <= area.x0 + 2 && area.x0 - b.x1 < ROW_GAP && b.x0 > @width * 0.55
          end
          break if side.empty?

          area = side.reduce(area, :union)
        end
        area.with(kind: :revision_table).padded(PAD * 2)
      end
    end

    def render(source, dir)
      dpi = [ @width, @height ].max > LARGE_SIDE ? LARGE_DPI : DPI
      base = File.join(dir, "page")
      run("pdftoppm", "-f", "1", "-l", "1", "-r", dpi.to_s, "-gray", "-png", "-singlefile", source, base)
      [ "#{base}.png", dpi ]
    end

    # Paints every box white in the image itself: the pixels are gone, nothing is left underneath. Then draws back the
    # ruled lines of the kept drawing that ran through a box (#kept_lines: the frame, a kept table's edge).
    def blank(png, boxes, dpi, lines = [])
      return if boxes.empty?

      args = [ "convert", png, "-fill", "white", "-stroke", "none", "-draw", boxes.map { |b| rectangle(b, dpi) }.join(" ") ]
      args += [ "-fill", "black", "-draw", lines.map { |x0, y0, x1, y1| "rectangle #{x0},#{y0} #{x1},#{y1}" }.join(" ") ] if lines.any?
      run(*args, png)
    end

    # A scan's frame (found from its own lines by Rfqs::ScanSanitiser, on a coarse copy): each side moved onto the real
    # line near it on the full page (the row or column within 4 points that is dark along most of the side), measured
    # there for its thickness, and drawn back whole, so the cleaned corners and margins keep the border.
    def frame_lines(grid, frame)
      w, h, raw, scale = grid.values_at(:w, :h, :raw, :scale)
      x0, y0, x1, y1 = [ frame.x0, frame.y0, frame.x1, frame.y1 ].map { |v| (v * scale).round }
      x1 = [ x1, w - 1 ].min
      y1 = [ y1, h - 1 ].min
      near = (4 * scale).ceil
      most = (LINE_THICK * scale).ceil
      dark = ->(x, y) { x.between?(0, w - 1) && y.between?(0, h - 1) && raw.getbyte(y * w + x) < INK_LEVEL }
      share = ->(cells) { cells.count(true).to_f / cells.size }
      xs = (x0..x1).step(3).to_a
      ys = (y0..y1).step(3).to_a
      # the rows (or columns) of the real line: the darkest one near the found side, and its neighbours as dark
      line_at = lambda do |found, along, horizontal|
        cover = ((found - near)..(found + near)).to_h do |c|
          [ c, share.(along.map { |a| horizontal ? dark.(a, c) : dark.(c, a) }) ]
        end
        best, value = cover.max_by { |_, v| v }
        next [ found, found ] if value < 0.3

        lo = best
        lo -= 1 while lo > found - near && cover[lo - 1].to_f >= value * 0.6 && best - lo < most
        hi = best
        hi += 1 while hi < found + near && cover[hi + 1].to_f >= value * 0.6 && hi - lo < most
        [ lo, hi ]
      end
      top = line_at.(y0, xs, true)
      bottom = line_at.(y1, xs, true)
      left = line_at.(x0, ys, false)
      right = line_at.(x1, ys, false)
      l, r, t, b = left.first, right.last, top.first, bottom.last
      [ [ l, top[0], r, top[1] ], [ l, bottom[0], r, bottom[1] ], [ left[0], t, left[1], b ], [ right[0], t, right[1], b ] ]
    end

    LINE_MIN = 36.0    # points: a straight ink run at least this long outside every box is a ruled line of the kept drawing
    LINE_THICK = 3.0   # points: a thicker run is a bar or a filled area, not a ruled line
    FRAME_SHARE = 0.4  # of the sheet's side: a ruled line this long is the drawing frame, kept even where a box covers it
    TOUCH = 3          # pixels: a line ending this close to another one meets it

    # A box drawn around Deere data (the title block reaching to the sheet's edge, the side strip) also takes the straight
    # lines that cross it: the drawing frame, and the edge a kept table shares with the title block (RFQ 3902881's model
    # rev table, left of the title block). Those lines carry no text, so they are drawn back:
    #
    # * a thin straight run of ink (horizontal or vertical) of which at least LINE_MIN lies outside every box: a line of
    #   the kept drawing that runs into a box (the frame's bottom line, a kept table's rows), with its part inside;
    # * a thin run of FRAME_SHARE of the sheet's side or more: the frame line, even where a box covers all of it;
    # * a line inside a box that two or more of those lines meet: the shared edge, from the first to the last one meeting
    #   it (the model rev table's right edge; the rest of the title block's edge stays blank).
    #
    # Returns pixel rectangles [x0, y0, x1, y1] to paint black after the boxes are blanked (only their parts inside a box:
    # outside every box the page is as it was).
    def kept_lines(grid, boxes)
      return [] if boxes.empty?

      rects = boxes.map { |b| rectangle(b, grid[:dpi]).scan(/\d+/).map(&:to_i) }
      grid = grid.merge(rects: rects)
      across = ruled_lines(grid, :x, (FRAME_SHARE * grid[:w]).round)
      down = ruled_lines(grid, :y, (FRAME_SHARE * grid[:h]).round)
      shared = shared_edges(grid, across, :y) + shared_edges(grid, down, :x)
      (across + down + shared).flat_map do |a, b, c, d|
        rects.filter_map do |x0, y0, x1, y1|
          box = [ [ a, x0 ].max, [ b, y0 ].max, [ c, x1 ].min, [ d, y1 ].min ]
          box if box[0] <= box[2] && box[1] <= box[3]
        end
      end.uniq
    end

    # The rendered page's grey pixels (one byte each) with what the line steps need, or nil when it cannot be read.
    def pixels(png, dpi)
      w, h = IO.popen([ "identify", "-format", "%w %h", png ], err: File::NULL, &:read).to_s.split.map(&:to_i)
      return unless w.to_i.positive? && h.to_i.positive?

      raw = IO.popen([ "stream", "-map", "i", "-storage-type", "char", png, "-" ], "rb", err: File::NULL, &:read)
      return unless raw && raw.bytesize >= w * h

      scale = dpi / 72.0
      { w: w, h: h, raw: raw, dpi: dpi, scale: scale, min: (LINE_MIN * scale).round, thick: (LINE_THICK * scale).ceil }
    end

    # A title block or revision table box reaches PAD past the table's own border line, and so clips whatever touches
    # that line from outside (RFQ 3902881: the V of the model rev table's "MODEL REV", against the title block's left
    # edge). A side with a ruled line just inside it is moved onto that line: the table is still blanked to its border,
    # nothing outside it is touched.
    #
    # The bottom title block grows over words beside it within its band, and can reach the drawing's own notes left of
    # it (RFQ 4784968, MN166521: "NOTES: 1. BELT CONSTRUCTION …" sit on the title block's rows, one of them reads
    # "RUBBER MATERIAL:"). Its left edge goes no further left than the title block's own border: the first tall ruled
    # line left of its labels.
    def snap_to_rules(grid, box)
      return frame_of(grid, box) if box.kind == :brand
      return box unless %i[title_block revision_table].include?(box.kind)

      w, h, raw, scale = grid.values_at(:w, :h, :raw, :scale)
      x0, y0, x1, y1 = rectangle(box, grid[:dpi]).scan(/\d+/).map(&:to_i)
      x1 = [ x1, w - 1 ].min
      y1 = [ y1, h - 1 ].min
      return box if x1 <= x0 || y1 <= y0

      if (core = title_core[box]) && (core * scale).floor - x0 > ((PAD + 1.5) * scale).ceil
        tall_line = lambda do |x|
          best = run = 0
          (y0..y1).each { |y| run = raw.getbyte(y * w + x) < INK_LEVEL ? run + 1 : 0; best = run if run > best }
          best >= (y1 - y0) * 0.5
        end
        border = ((core * scale).floor - 1).downto(x0).find { |x| tall_line.(x) }
        if border
          box = box.with(x0: border / scale)
          x0 = border
        end
      end

      reach = ((PAD + 1.5) * scale).ceil
      ink = ->(x, y) { raw.getbyte(y * w + x) < INK_LEVEL }
      longest = lambda do |cells|
        best = run = 0
        cells.each { |c| run = c ? run + 1 : 0; best = run if run > best }
        best
      end
      tall = [ (y1 - y0) / 2, grid[:min] ].min
      wide = [ (x1 - x0) / 2, grid[:min] ].min
      column = ->(x) { longest.((y0..y1).map { |y| ink.(x, y) }) >= tall }
      row = ->(y) { longest.((x0..x1).map { |x| ink.(x, y) }) >= wide }
      left = (x0..[ x0 + reach, x1 ].min).find { |x| column.(x) }
      right = [ x1 - reach, x0 ].max.step(x1).reverse_each.find { |x| column.(x) }
      top = (y0..[ y0 + reach, y1 ].min).find { |y| row.(y) }
      bottom = [ y1 - reach, y0 ].max.step(y1).reverse_each.find { |y| row.(y) }
      snapped = box.with(x0: left ? left / scale : box.x0, x1: right ? (right + 1) / scale : box.x1,
                         y0: top ? top / scale : box.y0, y1: bottom ? (bottom + 1) / scale : box.y1)
      # The top strip's own wall just outside it (the revision table's left side, RFQ 4784968) goes with it.
      box.kind == :title_block && box.y0 < 1 ? frame_of(grid, snapped) : snapped
    end

    # A brand banner in a frame of its own ("ESSENTIALS BY JOHN DEERE" in a rectangle, RFQ 4784968): a side of the frame
    # just outside the box (within PAD + 2 points) is taken in too, else it is left standing as a stray stroke. Only a
    # line that ends near the box's corners counts: a longer line passing by is the drawing's.
    def frame_of(grid, box)
      w, h, raw, scale = grid.values_at(:w, :h, :raw, :scale)
      x0, y0, x1, y1 = rectangle(box, grid[:dpi]).scan(/\d+/).map(&:to_i)
      x1 = [ x1, w - 1 ].min
      y1 = [ y1, h - 1 ].min
      return box if x1 <= x0 || y1 <= y0

      reach = ((PAD + 2) * scale).ceil
      slack = reach * 2
      ink = ->(x, y) { x.between?(0, w - 1) && y.between?(0, h - 1) && raw.getbyte(y * w + x) < INK_LEVEL }
      # A side: the longest stroke along it (looked at a little past the box's ends) is long enough to be a frame side
      # (a third of the box, at least 8 points) and ends before the look-out does: it does not run on past the box.
      side = lambda do |along, at|
        cells = ((along.first - slack)..(along.last + slack)).map { |a| at.(a) }
        best = cur = 0
        stop = nil
        cells.each_with_index do |c, i|
          cur = c ? cur + 1 : 0
          (best = cur; stop = i) if cur > best
        end
        best >= [ along.size * 0.3, 8 * scale ].max && stop < cells.size - 1 && stop - best + 1 > 0
      end
      ys = (y0..y1).to_a
      xs = (x0..x1).to_a
      left = (x0 - 1).downto(x0 - reach).find { |x| side.(ys, ->(y) { ink.(x, y) }) }
      right = (x1 + 1).upto(x1 + reach).find { |x| side.(ys, ->(y) { ink.(x, y) }) }
      top = (y0 - 1).downto(y0 - reach).find { |y| side.(xs, ->(x) { ink.(x, y) }) }
      bottom = (y1 + 1).upto(y1 + reach).find { |y| side.(xs, ->(x) { ink.(x, y) }) }
      thick = (LINE_THICK * scale).ceil
      box.with(x0: left ? (left - thick) / scale : box.x0, x1: right ? (right + thick) / scale : box.x1,
               y0: top ? (top - thick) / scale : box.y0, y1: bottom ? (bottom + thick) / scale : box.y1)
    end

    # The kept lines along `axis` (:x horizontal runs, :y vertical ones) that pass through a box: [x0, y0, x1, y1] each,
    # one per line (its rows joined; a group thicker than LINE_THICK is no line and is left out).
    def ruled_lines(grid, axis, frame_length)
      w, h, raw, rects = grid.values_at(:w, :h, :raw, :rects)
      ink = axis == :x ? ->(a, b) { raw.getbyte(b * w + a) < INK_LEVEL } : ->(a, b) { raw.getbyte(a * w + b) < INK_LEVEL }
      along_max = axis == :x ? w : h
      covered = lambda do |a, b|
        x, y = axis == :x ? [ a, b ] : [ b, a ]
        rects.any? { |x0, y0, x1, y1| x.between?(x0, x1) && y.between?(y0, y1) }
      end
      runs = {}
      rects.each do |x0, y0, x1, y1|
        from, to, across_from, across_to = axis == :x ? [ x0, x1, y0, y1 ] : [ y0, y1, x0, x1 ]
        (across_from..[ across_to, (axis == :x ? h : w) - 1 ].min).each do |b|
          a = from
          while a <= [ to, along_max - 1 ].min
            unless ink.(a, b)
              a += 1
              next
            end
            start = a
            start -= 1 while start.positive? && ink.(start - 1, b)
            stop = a
            stop += 1 while stop < along_max - 1 && ink.(stop + 1, b)
            a = stop + 1
            next if runs[[ b, start ]]

            length = stop - start + 1
            next if length < grid[:min]

            outside = (start..stop).step(2).count { |i| !covered.(i, b) } * 2
            runs[[ b, start ]] = [ start, stop ] if outside >= grid[:min] || length >= frame_length
          end
        end
      end
      # Neighbouring rows of one line become one rectangle; too thick is a bar, not a line.
      found = runs.map { |(b, _), (start, stop)| [ b, start, stop ] }.sort
      groups = []
      found.each do |b, start, stop|
        group = groups.find { |g| g[:b1] >= b - 1 && start <= g[:stop] && stop >= g[:start] }
        if group
          group.merge!(b1: b, start: [ group[:start], start ].min, stop: [ group[:stop], stop ].max)
        else
          groups << { b0: b, b1: b, start: start, stop: stop }
        end
      end
      groups.reject { |g| g[:b1] - g[:b0] + 1 > grid[:thick] }.map do |g|
        axis == :x ? [ g[:start], g[:b0], g[:stop], g[:b1] ] : [ g[:b0], g[:start], g[:b1], g[:stop] ]
      end
    end

    # A line inside a box that kept `lines` (horizontal when `axis` is :y, i.e. the line runs along y) end at or cross:
    # drawn back from the first to the last of them, when two or more meet it.
    def shared_edges(grid, lines, axis)
      w, h, raw = grid.values_at(:w, :h, :raw)
      ink = ->(x, y) { x.between?(0, w - 1) && y.between?(0, h - 1) && raw.getbyte(y * w + x) < INK_LEVEL }
      ends = lines.flat_map do |x0, y0, x1, y1|
        axis == :y ? [ [ x0, (y0 + y1) / 2 ], [ x1, (y0 + y1) / 2 ] ] : [ [ (x0 + x1) / 2, y0 ], [ (x0 + x1) / 2, y1 ] ]
      end
      edges = []
      ends.each do |ex, ey|
        # The perpendicular line at this end: the nearest inked column (row) within TOUCH.
        spot = (-TOUCH..TOUCH).map { |d| axis == :y ? [ ex + d, ey ] : [ ex, ey + d ] }.find { |x, y| ink.(x, y) } or next
        x, y = spot
        next if edges.any? { |e| axis == :y ? (e[0]..e[2]).cover?(x) && (e[1]..e[3]).cover?(y) : (e[1]..e[3]).cover?(y) && (e[0]..e[2]).cover?(x) }

        step = axis == :y ? ->(t) { ink.(x, t) } : ->(t) { ink.(t, y) }
        pos = axis == :y ? y : x
        lo = pos
        lo -= 1 while step.(lo - 1)
        hi = pos
        hi += 1 while step.(hi + 1)
        meets = lines.select do |lx0, ly0, lx1, ly1|
          if axis == :y
            ly1 >= lo && ly0 <= hi && lx0 <= x + TOUCH && lx1 >= x - TOUCH
          else
            lx1 >= lo && lx0 <= hi && ly0 <= y + TOUCH && ly1 >= y - TOUCH
          end
        end
        next if meets.size < 2

        first = meets.map { |l| axis == :y ? l[1] : l[0] }.min
        last = meets.map { |l| axis == :y ? l[3] : l[2] }.max
        # The line's own width: the narrowest of a few places along it (where another line crosses it, it looks wide).
        c = axis == :y ? x : y
        spans = [ 0.25, 0.5, 0.75 ].map do |f|
          at = (first + (last - first) * f).round
          across = axis == :y ? ->(t) { ink.(t, at) } : ->(t) { ink.(at, t) }
          next unless across.(c)

          c0 = c
          c0 -= 1 while c - c0 < grid[:thick] && across.(c0 - 1)
          c1 = c
          c1 += 1 while c1 - c < grid[:thick] && across.(c1 + 1)
          [ c0, c1 ]
        end.compact
        next if spans.empty?

        c0, c1 = spans.min_by { |a, b| b - a }
        edges << (axis == :y ? [ c0, first, c1, last ] : [ first, c0, last, c1 ])
      end
      edges
    end

    # A copy of the original page with each box outlined in its kind's colour (for the person who checks the result).
    def outline(png, boxes, dpi, dir)
      marked = File.join(dir, "preview.png")
      args = [ "convert", png, "-colorspace", "sRGB", "-fill", "none", "-strokewidth", (dpi / 60.0).ceil.to_s ]
      boxes.group_by(&:kind).each do |kind, list|
        args += [ "-stroke", PREVIEW_COLOURS.fetch(kind, "red"), "-draw", list.map { |b| rectangle(b, dpi) }.join(" ") ]
      end
      run(*args, marked)
      File.binread(marked)
    end

    def rectangle(box, dpi)
      scale = dpi / 72.0
      x0 = (box.x0 * scale).floor.clamp(0, (@width * scale).ceil)
      y0 = (box.y0 * scale).floor.clamp(0, (@height * scale).ceil)
      x1 = (box.x1 * scale).ceil.clamp(0, (@width * scale).ceil)
      y1 = (box.y1 * scale).ceil.clamp(0, (@height * scale).ceil)
      "rectangle #{x0},#{y0} #{x1},#{y1}"
    end

    # One page the size of the original: the cleaned image, and the SASH PN where each Deere PN was. Empty metadata.
    def build_pdf(png, part_number_boxes, notes_area)
      doc = Prawn::Document.new(page_size: [ @width, @height ], margin: 0,
                                info: { Title: "", Author: "", Subject: "", Keywords: "", Creator: "", Producer: "" })
      doc.image png, at: [ 0, @height ], width: @width, height: @height
      doc.fill_color "000000"
      part_number_boxes.each { |b| stamp(doc, b.padded(-PAD)) }
      # each child part's SASH PN where its Deere number was, after the quantity glued to it ("27x"), if any
      @children.each { |c| stamp_child(doc, c) if c[:sash] }
      requirement_notes(doc, notes_area)
      doc.render
    end

    # SOP Part F: in place of the removed Deere standard references, a plain "NOTES (REQUIREMENTS)" block in the cleared
    # bottom-right title-block area — the requirement text where given, or a "to be added" skeleton line otherwise. Added
    # whenever the drawing referenced a standard, so the checker always sees what still needs filling. No Deere standard
    # number is written. (`area` is a Box in Prawn's bottom-left origin: y1 is the top, y0 the bottom.)
    def requirement_notes(doc, area)
      # One entry per standard: its title, then its points as the standard gives them (Rfqs::RequirementNote). A standard
      # with no usable text adds nothing (SASH's decision: no placeholder, no warning; its reference is still removed).
      entries = @requirements.filter_map { |r| RequirementNote.call(title: r[:title], text: r[:text]) }.uniq
      if @material.present? && entries.none? { |e| e[:heading].start_with?("MATERIAL:") }
        entries.unshift({ heading: "MATERIAL: #{@material.upcase}", points: [] })
      end
      entries = fact_entries + entries
      # Last check before anything is printed (SOP "Check every drawing": zero hits for DEERE, JOHN, JX, JD, the Deere PN,
      # CONFIDENTIAL …): a heading or point that would bring one back is left off, with a warning.
      dropped = 0
      entries = entries.filter_map do |e|
        next (dropped += 1) && nil if unsafe_note?(e[:heading])

        safe = e[:points].reject { |t| unsafe_note?(t) }
        dropped += e[:points].size - safe.size
        e.merge(points: safe)
      end
      @warnings << "#{dropped} requirement point(s) were left off: they named Deere or a Deere standard." if dropped.positive?
      return if entries.empty?

      # On the drawing when the notes fit there at a readable size; else on a continuation sheet (as a drafter does), with
      # a reference to it in the cleared title-block area.
      edges = notes_edges(area)
      width = (edges[:right] || area.x1 - 4) - (edges[:left] || area.x0 + 4)
      place = notes_area(doc, area, entries)
      # (a cleared area narrower than a word cannot take the notes at all: Prawn cannot lay a word out in it)
      size = width >= 60 ? notes_size_for(doc, place, entries, width: width) : 0
      if size >= READABLE && notes_layout(doc, entries, width, size)[:height] <= place.height - 2
        notes_block(doc, place, entries, size: size, edges: edges, fill_top: area.y0 - 4)
      else
        notes_block(doc, area, [ { heading: "REQUIREMENT NOTES: SEE CONTINUATION SHEET", points: [] } ], heading: false, edges: edges)
        notes_sheet(doc, entries)
      end
    end

    READABLE = 7.0 # points: notes that would be lettered smaller go on a continuation sheet

    # A second page of the drawing's size with the notes at a comfortable size, headed as the continuation sheet of the
    # SASH PN, in a frame like the drawing's.
    def notes_sheet(doc, entries)
      doc.start_new_page(size: [ @width, @height ], margin: 0)
      margin = [ @width, @height ].min * 0.04
      doc.stroke_color "000000"
      doc.line_width = 1
      doc.stroke_rectangle [ margin, @height - margin ], @width - margin * 2, @height - margin * 2
      title = [ @sash_pn, @revision && "REV #{@revision}" ].compact.join("  ")
      size = [ note_size * 1.25, 10 ].max
      doc.font("Helvetica", style: :bold) do
        doc.draw_text("REQUIREMENT NOTES (CONTINUATION SHEET)", at: [ margin * 2, @height - margin * 2 - size * 1.4 ], size: size * 1.4)
      end
      doc.font("Helvetica") { doc.draw_text(title, at: [ @width - margin * 2 - doc.width_of(title, size: size * 1.4), margin * 2 ], size: size * 1.4) }
      area = Box.new(kind: :title_block, x0: margin * 2, y0: margin * 2 + size * 3, x1: @width - margin * 2, y1: @height - margin * 3 - size * 2)
      # As large as the sheet allows, up to drawing-title lettering.
      fit = 16.0
      fit -= 0.5 while fit > size && notes_layout(doc, entries, area.width - 8, fit, heading: false)[:height] > area.height - 2
      notes_block(doc, area, entries, size: fit, align: :top, heading: false)
    end

    NOTE_GAP = 8.0       # points kept clear between the notes block and the drawing above it
    NOTE_REACH = 0.5     # of the sheet's height: how far above the cleared area the block may grow

    # The cleared title-block area is often low (one row of the sheet): the block may grow upward from it, its full
    # width, into page that is empty after cleaning, never onto a line, letter or the SASH PN (NOTE_GAP clear of them).
    def notes_area(doc, area, entries)
      return area unless @grid

      free = free_above(area).min.to_f
      grown = area.with(y0: area.y0 - free)
      free.positive? && notes_size_for(doc, grown, entries) > notes_size_for(doc, area, entries) ? grown : area
    end

    # The lines the notes box sits on (#kept_lines, in points): the kept table's wall on its left, the frame on its right
    # and below (under the SASH PN). nil for a side with no such line close by (the box then has its own edge there).
    def notes_edges(area)
      return {} unless @grid

      g = @grid
      w, h, raw, scale = g.values_at(:w, :h, :raw, :scale)
      # Ink left on the cleaned page: not under a white box, or a kept line drawn back.
      inked = lambda do |px, py|
        next false unless px.between?(0, w - 1) && py.between?(0, h - 1)
        next true if g[:lines].any? { |x0, y0, x1, y1| px.between?(x0, x1) && py.between?(y0, y1) }

        raw.getbyte(py * w + px) < INK_LEVEL && g[:blanked].none? { |x0, y0, x1, y1| px.between?(x0, x1) && py.between?(y0, y1) }
      end
      covers = ->(cells) { cells.count(true) >= cells.size * 0.9 }
      px = ->(pt) { (pt * scale).round }
      near = 14.0
      rows = (px.(area.y0 + 2)..px.(area.y1 - 2)).step(2).to_a
      # A wall: a line standing on the area's bottom, at least a third of its height (the model-rev table beside the
      # title block is lower than the cleared area: RFQ 3902881). Its top, in points.
      wall_top = lambda do |x_pt|
        qx = px.(x_pt)
        up = rows.reverse.take_while { |py| inked.(qx, py) || inked.(qx, py - 1) }
        up.size >= rows.size / 3.0 ? up.last / scale : nil
      end
      left_at = (area.x0 + 1).step(area.x0 - near, -0.36).find { |x| wall_top.(x) }
      right_at = (area.x1 - 1).step(area.x1 + near, 0.36).find { |x| wall_top.(x) }
      left = left_at
      right = right_at
      cols = (px.((left || area.x0) + 3)..px.((right || area.x1) - 3)).step(3).to_a
      rule = ->(y_pt) { covers.(cols.map { |qx| inked.(qx, px.(y_pt)) }) }
      bottom = (area.y1 - 1).step(area.y1 + 60, 0.36).find { |y| rule.(y) }
      top = (area.y0 + 2).step(area.y0 - near, -0.36).find { |y| rule.(y) }
      { left: left, right: right, bottom: bottom, top: top,
        left_top: left && wall_top.(left), right_top: right && wall_top.(right) }
    end

    # Points free above the area, column by column (every 2 points across it), in the cleaned page.
    def free_above(area)
      g = @grid
      w, raw, scale = g.values_at(:w, :raw, :scale)
      reach = @height * NOTE_REACH
      (0...((area.x1 - area.x0) / 2.0).floor).map do |i|
        x_pt = area.x0 + i * 2.0 + 1
        px = (x_pt * scale).round.clamp(0, w - 1)
        blanks = g[:blanked].select { |x0, _, x1, _| px.between?(x0, x1) }.map { |_, y0, _, y1| (y0..y1) }
        lines = g[:lines].select { |x0, _, x1, _| px.between?(x0, x1) }.map { |_, y0, _, y1| (y0..y1) }
        stamps = @stamps.select { |s| x_pt.between?(s.x0, s.x1) }
        y_pt = area.y0
        y_pt -= 1 while y_pt > area.y0 - reach && y_pt > 1 && begin
          py = (y_pt * scale).round
          ink = raw.getbyte(py * w + px) < INK_LEVEL && blanks.none? { |r| r.cover?(py) }
          !(ink || lines.any? { |r| r.cover?(py) } || stamps.any? { |s| y_pt.between?(s.y0, s.y1) })
        end
        [ area.y0 - y_pt - NOTE_GAP, 0 ].max
      end
    end

    NOTE_SCALE = 0.8 # the notes are lettered this much smaller than the drawing's own notes (they are secondary)

    def notes_size_for(doc, area, entries, width: area.width - 8)
      size = (note_size * NOTE_SCALE).round(1)
      size -= 0.5 while size > SMALLEST && notes_layout(doc, entries, width, size)[:height] > area.height - 2
      size
    end

    NOTE_HEADING = "REQUIREMENT NOTES".freeze
    SMALLEST = 5.5 # points: the notes are never lettered smaller

    # The notes as a drafted block: a ruled box at the BOTTOM of the cleared area (just above the SASH PN / the frame),
    # NOTE_HEADING over a rule, then each standard numbered (1., 2. …) with its points under it (1.1, 1.2 …), hanging
    # indents, capitals, at the size of the drawing's own note lettering; smaller only as far as needed to fit, and only
    # below SMALLEST are the last points left off (with a warning). `area` is in our top-left coordinates.
    def notes_block(doc, area, entries, size: nil, align: :bottom, heading: true, edges: {}, fill_top: nil)
      left = edges[:left] || area.x0 + 4
      right = edges[:right] || area.x1 - 4
      width = right - left
      return if width < 60 || area.height < 16

      size ||= notes_size_for(doc, area, entries, width: width)
      layout = notes_layout(doc, entries, width, size, heading: heading)
      shown = entries.map(&:dup)
      left_off = 0
      while layout[:height] > area.height - 2
        longest = shown.select { |e| e[:points].any? }.max_by { |e| e[:points].size } or break
        longest[:points] = longest[:points][0...-1]
        left_off += 1
        layout = notes_layout(doc, shown, width, size, heading: heading)
      end
      @warnings << "#{left_off} requirement point(s) did not fit on the drawing." if left_off.positive?

      # Prawn y of the block's top edge: resting on the area's bottom, or hanging from its top. The box goes down to the
      # frame line below when there is one (the SASH PN then sits inside it, under the notes).
      top = align == :top ? @height - area.y0 : @height - (area.y1 - 1) + layout[:height]
      # Sitting on the walls of the cleared title block: it fills that corner up to its top (text from the top), rather
      # than leaving the old block's walls standing above it.
      if fill_top && (edges[:left] || edges[:right]) && @height - fill_top > top
        top = @height - (edges[:top] || fill_top)
        align = :top
      end
      bottom = edges[:bottom] ? @height - edges[:bottom] : top - layout[:height]
      doc.stroke_color "000000"
      doc.fill_color "000000"
      doc.line_width = 0.6
      # A side that sits on a line already on the sheet (the frame, the table's wall) is that line: only the other sides
      # are drawn, so no double line shows.
      on_top = edges[:top] && (top - (@height - edges[:top])).abs < 1.5
      doc.stroke_horizontal_line left, right, at: top unless on_top
      doc.stroke_horizontal_line left, right, at: bottom unless edges[:bottom]
      # A wall lower than the box (the model-rev table) is carried on up to the box's top.
      { left => edges[:left_top], right => edges[:right_top] }.each do |x, wall|
        from = wall ? @height - wall : bottom
        doc.stroke_vertical_line from, top, at: x if top - from > 1
      end
      pad = layout[:pad]
      y = top - pad
      if heading
        doc.font("Helvetica", style: :bold) { doc.draw_text(NOTE_HEADING, at: [ left + pad, y - size ], size: size) }
        y -= size * 1.45
        doc.stroke_horizontal_line left, left + width, at: y
        y -= pad
      end
      doc.font("Helvetica")
      layout[:rows].each do |row|
        doc.text_box(row[:number], at: [ left + pad + row[:at], y ], width: row[:indent], height: size * 1.5, size: size)
        doc.text_box(row[:text], at: [ left + pad + row[:at] + row[:indent], y ], width: row[:width], height: row[:height] + 1,
                                 size: size, leading: size * 0.25)
        y -= row[:height] + row[:gap]
      end
    end

    # Rows of the block (a standard's heading, then its points) with their indents and heights at `size`.
    def notes_layout(doc, entries, width, size, heading: true)
      doc.font("Helvetica")
      pad = size * 0.6
      inner = width - pad * 2
      main = doc.width_of("#{entries.size}.  ", size: size)
      sub = doc.width_of("#{entries.size}.#{entries.map { |e| e[:points].size }.max.to_i}  ", size: size)
      line = ->(t, w) { doc.height_of(t, width: w, size: size, leading: size * 0.25) }
      rows = []
      entries.each_with_index do |e, i|
        title = e[:points].any? ? "#{e[:heading]}:" : e[:heading]
        number = entries.size == 1 && e[:points].empty? ? "" : "#{i + 1}."
        main_at = number.empty? ? 0 : main
        rows << { number: number, at: 0, indent: main_at, width: inner - main_at, text: title,
                  height: line.(title, inner - main_at), gap: size * (e[:points].any? ? 0.2 : 0.45) }
        e[:points].each_with_index do |p, j|
          w = inner - main - sub
          rows << { number: "#{i + 1}.#{j + 1}", at: main, indent: sub, width: w, text: p, height: line.(p, w),
                    gap: size * (j == e[:points].size - 1 ? 0.45 : 0.2) }
        end
      end
      head = heading ? size * 1.45 + pad : 0
      { rows: rows, pad: pad, height: pad + head + rows.sum { |r| r[:height] + r[:gap] } + pad * 0.5 }
    end

    # The drawing's own note lettering: the usual height of its text-layer words; for a scan (no text layer) one tied to
    # the sheet.
    def note_size
      heights = @words.to_a.map { |w| w.box.height }.select { |h| h.between?(4, 30) }.sort
      base = heights.any? ? heights[heights.size / 2] * 0.8 : @height * 0.009
      base.clamp(7, 12)
    end

    # The notes area kept inside the lines drawn back (#kept_lines: the frame, a kept table's edge) and above the SASH PN
    # written in the title block, so the block never runs over them.
    def inside_lines(area, lines, scale, stamps)
      a = area
      lines.each do |x0, y0, x1, y1|
        lx0, ly0, lx1, ly1 = x0 / scale, y0 / scale, (x1 + 1) / scale, (y1 + 1) / scale
        next unless lx1 > a.x0 && lx0 < a.x1 && ly1 > a.y0 && ly0 < a.y1

        if ly1 - ly0 > lx1 - lx0 # vertical
          lx0 > (a.x0 + a.x1) / 2 ? a = a.with(x1: [ a.x1, lx0 - 3 ].min) : a = a.with(x0: [ a.x0, lx1 + 3 ].max)
        else
          ly0 > (a.y0 + a.y1) / 2 ? a = a.with(y1: [ a.y1, ly0 - 3 ].min) : a = a.with(y0: [ a.y0, ly1 + 3 ].max)
        end
      end
      stamps.each do |s|
        next unless s.x1 > a.x0 && s.x0 < a.x1 && s.y1 > a.y0 && s.y0 < a.y1

        # Above it, else below or beside it (a low title block row with the SASH PN in its upper half, the JXAE49261
        # look-alike, had the notes reference written over the SASH PN): the first that leaves room for a line of notes.
        above = a.with(y1: [ a.y1, s.y0 - 4 ].min)
        if s.y0 > (a.y0 + a.y1) / 2
          a = above
        else
          a = [ above, a.with(y0: [ a.y0, s.y1 + 4 ].max), a.with(x0: [ a.x0, s.x1 + 6 ].max) ].find { |c| c.height >= 16 && c.width >= 60 } || a
        end
      end
      a
    end

    def unsafe_note?(text)
      up = text.upcase
      up.match?(/DEERE|JOHN|CONFIDENTIAL|PROPRIETARY|COPYRIGHT|\bJ[XD]/) || up.match?(/\.{4,}/) ||
        (@deere_pn.present? && normal(text).include?(@deere_pn))
    end

    # The SASH PN at the Deere PN's place and size: horizontal, or reading bottom to top for a vertical one. A child
    # part's number (`text`, in a balloon or a note's sentence) may only run a little past the old number's width, so it
    # does not write over the next word.
    def stamp(doc, box, text = @sash_pn, stretch: 1.3)
      length = box.vertical? ? box.height : box.width
      size = [ (box.vertical? ? box.width : box.height) * 0.82, 4 ].max
      doc.font("Helvetica")
      width = doc.width_of(text, size: size)
      size *= (length * stretch) / width if width > length * stretch
      bottom = @height - box.y1
      if box.vertical?
        origin = [ box.x1 - size * 0.2, bottom ]
        doc.rotate(90, origin: origin) { doc.draw_text(text, at: origin, size: size) }
      else
        doc.draw_text(text, at: [ box.x0, bottom + size * 0.2 ], size: size)
      end
    end

    # A child part's SASH PN (with its quantity, "27x") where its Deere number was, its capitals as tall as the Deere
    # number's lettering (`ink`, measured on the page) and on the same baseline; narrower when it would run into the next
    # word (`room`: the gap to it).
    def stamp_child(doc, child)
      text = "#{child[:prefix]}#{child[:sash]}"
      word = child[:word]
      ink = child[:ink]
      return stamp(doc, word, text) if word.vertical? || !ink || ink.height < 2

      doc.font("Helvetica")
      size = ink.height / 0.718 # Helvetica's capitals and digits are 0.718 of its size
      room = [ word.width + [ (child[:room] || Float::INFINITY) - size * 0.3, 0 ].max, word.width * 1.3 ].min
      width = doc.width_of(text, size: size)
      size *= room / width if width > room
      doc.draw_text(text, at: [ ink.x0, @height - ink.y1 ], size: size)
    end

    # The box of the ink inside `box` (points), from the page's pixels; nil when there is none.
    def ink_extent(grid, box)
      w, h, raw, scale = grid.values_at(:w, :h, :raw, :scale)
      x0 = (box.x0 * scale).floor.clamp(0, w - 1)
      x1 = (box.x1 * scale).ceil.clamp(0, w - 1)
      y0 = (box.y0 * scale).floor.clamp(0, h - 1)
      y1 = (box.y1 * scale).ceil.clamp(0, h - 1)
      rows = (y0..y1).select { |y| (x0..x1).any? { |x| raw.getbyte(y * w + x) < INK_LEVEL } }
      return nil if rows.empty?

      cols = (x0..x1).select { |x| rows.any? { |y| raw.getbyte(y * w + x) < INK_LEVEL } }
      Box.new(kind: nil, x0: cols.first / scale, y0: rows.first / scale, x1: cols.last / scale, y1: (rows.last + 1) / scale)
    end

    # "<SASH PN>_<revision>.pdf" (SOP Section 4: nothing in the sanitised folder carries a Deere part number).
    def filename
      @warnings << "No drawing revision known: the file name has none; add it before handover." unless @revision
      "#{[ @sash_pn, @revision ].compact.join('_').tr('/\\', '--')}.pdf"
    end

    def report(boxes)
      { boxes: boxes.map(&:kind).tally, title_block: boxes.any? { |b| b.kind == :title_block },
        revision_table: boxes.any? { |b| b.kind == :revision_table }, page_size: [ @width, @height ], warnings: @warnings,
        child_numbers: @child_numbers.to_h }
    end

    def normal(text)
      text.to_s.upcase.gsub(/[^A-Z0-9]/, "")
    end

    def run(*command)
      _out, err, status = Open3.capture3(*command)
      raise Error, "#{command.first} failed: #{err.lines.first&.strip}" unless status.success?
    end
  end
end
