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
    STANDARD = /\AJD[A-Z]{0,2}(?:-?[A-Z]?\d{1,5}[A-Z]?)?[[:punct:]]*\z/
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
                        title_block: "green", revision_table: "purple" }.freeze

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
        @material = material_text
        boxes = find_boxes
        png, dpi = render(source, dir)
        preview = outline(png, boxes, dpi, dir) if @preview
        blank(png, boxes, dpi)
        # The requirement notes go into the bottom-RIGHT corner we cleared (where the Deere title block / codes were). Use
        # the title-block boxes on the right side and anchor to their lower-right so the note sits in that corner, clear of
        # the kept engineering notes on the left; if none were found there, use a bottom-right rectangle.
        # The requirement notes (and the kept material) go inside the cleared bottom-right title block, never above it
        # where the drawing's own views are.
        block = boxes.select { |b| b.kind == :title_block && b.x0 >= @width * 0.55 && b.y1 >= @height * 0.95 }.max_by { |b| b.width * b.height }
        area = if block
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
      # A scanned drawing (its lettering is the picture, as 622953's N164595: only a printed banner is text) cannot be
      # cleaned automatically: OCR reads its small title-block lettering too poorly to find every name, address and code
      # (tried on 9 Dec 2026: the Moline address, the drafters' names and the JDM/JDS references were left). With no
      # approval step, it is never handed over half-cleaned (Rfqs::SanitiseDrawing treats this warning as blocking).
      if @words.size < SCAN_BELOW
        @warnings << "Scanned drawing (its lettering is a picture, not text): it cannot be cleaned automatically; ask Sajal or Deere for a CAD (text) PDF."
      end
    end

    SCAN_BELOW = 40 # text-layer words: fewer means a scan

    def box_of(node, kind = nil)
      Box.new(kind: kind, x0: node["xmin"].to_f, y0: node["ymin"].to_f, x1: node["xmax"].to_f, y1: node["ymax"].to_f)
    end

    def find_boxes
      boxes = []
      boxes.concat(part_number_boxes)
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

    def part_number_boxes
      core = @deere_pn.delete_prefix("JX")
      found = @words.select do |w|
        text = normal(w.text)
        text.include?(@deere_pn) || (core.length >= 5 && text.include?(core))
      end
      @warnings << "The Deere part number was not found on the drawing: the SASH PN could not be placed; check it by hand." if found.empty?
      found.map { |w| w.box.with(kind: :part_number).padded(PAD) }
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
    def standard_boxes
      @words.each_with_index.flat_map do |w, i|
        next [] unless w.text.match?(STANDARD)

        following = @words[i + 1]
        parts = [ w ]
        parts << following if following && following.line == w.line && following.text.match?(STANDARD_CODE)
        parts.map { |p| p.box.with(kind: :standard).padded(PAD) }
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
    def title_blocks
      labels = @words.select { |w| w.text.match?(TITLE_LABEL) }
      if labels.select { |w| w.box.x0 > @width * 0.55 }.size < 3
        @warnings << "No title block was found (right side): nothing was blanked there; check it by hand."
        return []
      end

      # The top strip (a header band across the top) and the bottom block (bottom-right corner) are each their own band,
      # so growing one never reaches the other or the Notes block that sits to the left of the bottom corner.
      top = title_box(labels.select { |w| w.box.y0 < @height * 0.1 },
                      ->(b) { b.y0 < @height * 0.12 }, :top)
      # The bottom block: only the labels stacked together at the very bottom (a view's "SECTION A-A / SCALE 3:2" higher
      # up is drawing content, not title block: on 8 Dec 2026 it pulled the block up over a section view). The block never
      # grows above its top label row.
      bottom_labels = bottom_cluster(labels.select { |w| w.box.x0 > @width * 0.65 && w.box.y0 > @height * 0.55 && !view_label?(w) })
      top_row = bottom_labels.map { |w| w.box.y0 }.min
      bottom_labels = extend_left(bottom_labels, labels, top_row) if top_row
      left = [ bottom_labels.map { |w| w.box.x0 }.min.to_f - 6, @width * 0.6 ].min
      bottom = top_row && title_box(bottom_labels, ->(b) { b.y0 >= top_row - 4 && b.x0 > left }, :bottom)
      [ top, bottom, side_strip ].compact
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
    def revision_tables
      # Words on one row (same height), not pdftotext's lines: a table's cells are often separate lines (Unimil's).
      rows = @words.sort_by { |w| w.box.y0 }.chunk_while { |a, b| (b.box.y0 - a.box.y0).abs < 2 }.to_a
      rows.filter_map do |line|
        texts = line.map(&:text)
        next unless texts.any? { |t| t.match?(REV_HEADER) } && texts.any? { |t| t.match?(REV_COLUMN) }

        area = line.map(&:box).reduce(:union)
        row = area.height
        # Deere's table has its header on top and the rows below; a header in the lower half of the sheet (Unimil's) has
        # its rows above it, so the table grows upwards too.
        upwards = area.y0 > @height * 0.5
        loop do
          below = @words.map(&:box).select do |b|
            in_x = b.x0 >= area.x0 - row && b.x1 <= area.x1 + row
            down = b.y0 >= area.y0 && b.y0 <= area.y1 + row * 1.6
            up = upwards && b.y1 <= area.y1 && b.y1 >= area.y0 - row * 1.6
            in_x && (down || up)
          end
          grown = below.reduce(area, :union)
          break if grown == area

          area = grown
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
      @warnings << "#{unsafe.size} requirement point(s) were left off: they named Deere or a Deere standard. Add the requirement by hand." if unsafe.any?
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
