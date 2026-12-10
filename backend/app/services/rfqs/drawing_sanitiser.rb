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
  # * "John Deere", "Deere & Company", the "Essentials by John Deere" box, PERMA-LOC and the like;
  # * confidentiality / proprietary / copyright notices (their whole text block);
  # * Deere standard references (JDM H30, JDS-G113 …): removed here; the requirement note is added by a later step;
  # * dates (origination dates);
  # * the title block (found by its labels, bottom right): blanked entirely, as the SOP says, its people's names and
  #   internal codes with it; and the revision table (its header REV + DATE / DESCRIPTION / BY …): names, dates and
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
    # Unimil (Brazil) is a John Deere company: its name and logo come off too.
    BRAND = /\A(?:john|deere|deere's|deere&|essentials|perma-?loc|unimil)[[:punct:]®]*\z/i
    # Any word that starts with JD is a Deere code: JDM A4, JDS-G113, JD90, and longer ones such as "JDV2-HT4" (heat
    # treatment, RFQ 700285) that the old pattern let through into the material line.
    STANDARD = /\A[[:punct:]]*JD[A-Z0-9-]*[[:punct:]]*\z/ # also "(JDV" in "(JDV 21 INSPECTION)"
    STANDARD_CODE = /\A[A-Z]{0,2}-?\d{1,5}[A-Z]?[[:punct:]]*\z/
    DATE = %r{\A(?:\d{1,2}[-/.](?:\d{1,2}|[A-Z]{3})[-/.]\d{2,4}|\d{4}-\d{2}-\d{2}|\d{1,2}[A-Z]{3}\d{2,4})[[:punct:]]*\z}i
    TITLE_LABEL = /\A(?:drawn|drafter|draftsman|checked|checker|approved|approver|designed|designer|originator|title|scale|sheet|dwg|release|
                      zone|sym|description|change|doc|date|material|part|rev|revision|qty|size|cage|fscm|weight|finish|appr|unit|units|dr|chk|
                      app|eng|mfg|sheets|of|no|number|
                      desenhado|verificado|aprovado|c[óo]digo|descri[çc][ãa]o|revis[ãa]o|nome|data|escala|formato|dimens[ãa]o|peso|folha|
                      opera[çc][ãa]o|di[ée]dro)[[:punct:]]*\z/ix # the English labels, and the Portuguese of Brazilian (Unimil) drawings
    REV_HEADER = /\A(?:rev|revision|revis[ãa]o)[[:punct:]]*\z/i
    REV_COLUMN = /\A(?:date|description|descr|ecn|eco|zone|by|appr|approved|nome|data|descri[çc][ãa]o)[[:punct:]]*\z/i
    # Title-block labels that sit next to a person's name or a date and never appear in engineering notes; the text on the
    # same line and just below (the name/date value) is blanked with the label.
    PERSON_LABEL = /\A(?:originator|drawn|drafter|draftsman|checked|checker|approved|approver|designed|designer|dwg|eng|mfg|appr|released|release|desenhado|verificado|aprovado|nome)[[:punct:]]*\z/i
    PREVIEW_COLOURS = { part_number: "blue", brand: "red", notice: "red", standard: "orange", date: "magenta",
                        title_block: "green", revision_table: "purple", sibling: "blue" }.freeze

    def self.call(...)
      new(...).call
    end

    def initialize(pdf_data, deere_pn:, sash_pn:, revision: nil, preview: false, requirements: nil)
      raise Error, "No SASH PN for this part yet: give it one first." if sash_pn.blank?

      @pdf_data = pdf_data
      @deere_pn = normal(deere_pn)
      @sash_pn = sash_pn.to_s.strip
      @revision = revision.to_s.strip.presence
      @preview = preview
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
          boxes = scan_boxes(png, dpi)
        else
          boxes = boxes.map { |b| clipped.include?(b) ? fit_to_ink(png, dpi, b, clipped[b]) : b }
          boxes += margin_strips(png, dpi)
        end
        preview = outline(png, boxes, dpi, dir) if @preview
        blank(png, boxes, dpi)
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
        pdf = build_pdf(png, boxes.select { |b| b.kind == :part_number }, area)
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
    def scan_boxes(png, dpi)
      scan = ScanSanitiser.new(png: png, dpi: dpi, width: @width, height: @height, deere_pn: @deere_pn).call
      @warnings.concat(scan.warnings)
      @scan_area = scan.notes_area
      core = @deere_pn.delete_prefix("JX")
      text_pn = @words.select { |w| normal(w.text).include?(@deere_pn) || (core.length >= 5 && normal(w.text).include?(core)) }
                      .map { |w| w.box.with(kind: :part_number).padded(PAD) }
      dates = @words.select { |w| w.text.match?(DATE) }.map { |w| w.box.with(kind: :date).padded(PAD) }
      text_pn + brand_boxes + notice_boxes + standard_boxes + dates + scan.boxes
    end

    def box_of(node, kind = nil)
      Box.new(kind: kind, x0: node["xmin"].to_f, y0: node["ymin"].to_f, x1: node["xmax"].to_f, y1: node["ymax"].to_f)
    end

    def find_boxes
      boxes = []
      boxes.concat(part_number_boxes)
      boxes.concat(sibling_boxes)
      boxes.concat(brand_boxes)
      boxes.concat(notice_boxes)
      boxes.concat(standard_boxes)
      boxes.concat(@words.select { |w| w.text.match?(DATE) }.map { |w| w.box.with(kind: :date).padded(PAD) })
      boxes.concat(person_boxes)
      boxes.concat(title_blocks)
      boxes.concat(revision_tables)
      boxes
    end

    # The title block's MATERIAL cell (SOP Part F: keep the material spec): the words just under the label, written back as
    # a plain note after the title block is blanked. Deere standard references and brand words are left out of it.
    def material_text
      label = @words.find { |w| w.text.match?(/\AMATERIAL[[:punct:]]*\z/i) && w.box.x0 > @width * 0.55 && w.box.y0 > @height * 0.55 }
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
      kept = []
      value.each_with_index do |w, i|
        after_standard = i.positive? && value[i - 1].text.match?(STANDARD) && w.text.match?(STANDARD_CODE)
        next if w.text.match?(STANDARD) || after_standard || w.text.match?(BRAND) || normal(w.text).include?(@deere_pn)

        kept << w.text
      end
      kept.join(" ").squish.presence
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
      core = @deere_pn.delete_prefix("JX")
      return [] unless (m = core.match(/\A([A-Z]{1,3})(\d{4,})([A-Z]?)\z/))

      head = "#{m[1]}#{m[2][0..-3]}"
      @words.filter_map do |w|
        text = normal(w.text)[/[A-Z]{1,3}\d{4,}[A-Z]?/]
        next unless text && text != core && text.size == core.size && text.start_with?(head) && !text.include?(core)

        w.box.with(kind: :sibling).padded(PAD)
      end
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
      [ top, bottom, upper, side_strip ].compact
    end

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
    def extend_left(cluster, labels, top_row)
      cluster = cluster.dup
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

    # Paints every box white in the image itself: the pixels are gone, nothing is left underneath.
    def blank(png, boxes, dpi)
      return if boxes.empty?

      run("convert", png, "-fill", "white", "-stroke", "none", "-draw", boxes.map { |b| rectangle(b, dpi) }.join(" "), png)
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
      requirement_notes(doc, notes_area)
      doc.render
    end

    # SOP Part F: in place of the removed Deere standard references, a plain "NOTES (REQUIREMENTS)" block in the cleared
    # bottom-right title-block area — the requirement text where given, or a "to be added" skeleton line otherwise. Added
    # whenever the drawing referenced a standard, so the checker always sees what still needs filling. No Deere standard
    # number is written. (`area` is a Box in Prawn's bottom-left origin: y1 is the top, y0 the bottom.)
    def requirement_notes(doc, area)
      notes = @requirements.map { |r| r[:text].to_s.strip }
      material = @material.present? ? [ "MATERIAL: #{@material}" ] : []
      return if notes.empty? && material.empty?

      # Points come from the downloaded standards (one standard's note can be several lines). A standard with no usable
      # note adds nothing (SASH's decision: no placeholder, no warning; its reference is still removed).
      points = notes.flat_map { |t| t.split(/\n+/) }.map { |l| l.strip.sub(/\A\d+[.)]\s*/, "") }.reject(&:blank?)
      # Last check before anything is printed (SOP "Check every drawing": zero hits for DEERE, JOHN, JX, JD, the Deere PN,
      # CONFIDENTIAL …): a point that would bring one back is left off, with a warning.
      unsafe, points = points.partition { |t| unsafe_note?(t) }
      @warnings << "#{unsafe.size} requirement point(s) were left off: they named Deere or a Deere standard." if unsafe.any?
      lines = material + (points.any? ? [ "NOTES (REQUIREMENTS):" ] + points.each_with_index.map { |t, i| "#{i + 1}. #{t}" } : [])
      # A readable size tied to the sheet (not the box, which is tall and would force a tiny shrink_to_fit), to match the
      # drawing's own note lettering.
      size = (@height * 0.012).clamp(11, 16)
      doc.font("Helvetica")
      doc.fill_color "000000"
      # Our boxes use a top-left origin (y0 = top edge from the top of the sheet); Prawn's origin is bottom-left and
      # text_box places its top-left at (x, y) measured from the bottom, so the top edge is @height - area.y0.
      doc.text_box(lines.join("\n"), at: [ area.x0 + 4, @height - area.y0 - 2 ], width: area.width - 8, height: area.height - 6,
                   size: size, leading: size * 0.5, overflow: :shrink_to_fit)
    end

    def unsafe_note?(text)
      up = text.upcase
      up.match?(/DEERE|JOHN|CONFIDENTIAL|PROPRIETARY|COPYRIGHT|\bJ[XD]/) || up.match?(/\.{4,}/) ||
        (@deere_pn.present? && normal(text).include?(@deere_pn))
    end

    # The SASH PN at the Deere PN's place and size: horizontal, or reading bottom to top for a vertical one.
    def stamp(doc, box)
      length = box.vertical? ? box.height : box.width
      size = [ (box.vertical? ? box.width : box.height) * 0.82, 4 ].max
      doc.font("Helvetica")
      width = doc.width_of(@sash_pn, size: size)
      size *= (length * 1.3) / width if width > length * 1.3
      bottom = @height - box.y1
      if box.vertical?
        origin = [ box.x1 - size * 0.2, bottom ]
        doc.rotate(90, origin: origin) { doc.draw_text(@sash_pn, at: origin, size: size) }
      else
        doc.draw_text(@sash_pn, at: [ box.x0, bottom + size * 0.2 ], size: size)
      end
    end

    # "<SASH PN>_<revision>.pdf" (SOP Section 4: nothing in the sanitised folder carries a Deere part number).
    def filename
      @warnings << "No drawing revision known: the file name has none; add it before handover." unless @revision
      "#{[ @sash_pn, @revision ].compact.join('_').tr('/\\', '--')}.pdf"
    end

    def report(boxes)
      { boxes: boxes.map(&:kind).tally, title_block: boxes.any? { |b| b.kind == :title_block },
        revision_table: boxes.any? { |b| b.kind == :revision_table }, page_size: [ @width, @height ], warnings: @warnings }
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
