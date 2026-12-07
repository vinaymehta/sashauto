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
    BRAND = /\A(?:john|deere|deere's|deere&|essentials|perma-?loc)[[:punct:]]*\z/i
    STANDARD = /\AJD[A-Z]{0,2}(?:-?[A-Z]?\d{1,5}[A-Z]?)?[[:punct:]]*\z/
    STANDARD_CODE = /\A[A-Z]{0,2}-?\d{1,5}[A-Z]?[[:punct:]]*\z/
    DATE = %r{\A(?:\d{1,2}[-/.](?:\d{1,2}|[A-Z]{3})[-/.]\d{2,4}|\d{4}-\d{2}-\d{2}|\d{1,2}[A-Z]{3}\d{2,4})[[:punct:]]*\z}i
    TITLE_LABEL = /\A(?:drawn|drafter|draftsman|checked|checker|approved|approver|designed|designer|originator|title|scale|sheet|dwg|release)[[:punct:]]*\z/i
    REV_HEADER = /\A(?:rev|revision)[[:punct:]]*\z/i
    REV_COLUMN = /\A(?:date|description|descr|ecn|eco|zone|by|appr|approved)[[:punct:]]*\z/i
    PREVIEW_COLOURS = { part_number: "blue", brand: "red", notice: "red", standard: "orange", date: "magenta",
                        title_block: "green", revision_table: "purple" }.freeze

    def self.call(...)
      new(...).call
    end

    def initialize(pdf_data, deere_pn:, sash_pn:, revision: nil, preview: false)
      raise Error, "No SASH PN for this part yet: give it one first (SOP Part E)." if sash_pn.blank?

      @pdf_data = pdf_data
      @deere_pn = normal(deere_pn)
      @sash_pn = sash_pn.to_s.strip
      @revision = revision.to_s.strip.presence
      @preview = preview
      @warnings = []
    end

    def call
      Dir.mktmpdir("sanitise") do |dir|
        source = File.join(dir, "original.pdf")
        File.binwrite(source, @pdf_data)
        read_layout(source)
        boxes = find_boxes
        png, dpi = render(source, dir)
        preview = outline(png, boxes, dpi, dir) if @preview
        blank(png, boxes, dpi)
        pdf = build_pdf(png, boxes.select { |b| b.kind == :part_number })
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
      @warnings << "The drawing has no text layer: nothing could be found to remove; check it by hand." if @words.empty?
    end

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
      title = title_block
      boxes << title if title
      boxes.concat(revision_tables)
      boxes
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

    # The title block: at least three of its labels (Drawn, Checked, Approved, Title, Scale, Sheet …) in the bottom right
    # of the sheet. Blanked from just above its top labels to the sheet's right and bottom edges, and left as far as the
    # words that sit in those rows.
    def title_block
      labels = @words.select { |w| w.text.match?(TITLE_LABEL) && w.box.x0 > @width * 0.45 && w.box.y0 > @height * 0.55 }
      if labels.size < 3
        @warnings << "No title block was found (bottom right): nothing was blanked there; check it by hand."
        return nil
      end

      area = labels.map(&:box).reduce(:union)
      top = area.y0 - 6
      loop do
        grown = @words.map(&:box).select { |b| b.y0 >= top && b.near?(area, 12) }.reduce(area, :union)
        break if grown == area

        area = grown
      end
      Box.new(kind: :title_block, x0: area.x0 - 6, y0: top, x1: @width, y1: @height)
    end

    # The revision table: a line whose words include REV and a column such as DATE / DESCRIPTION / BY, with the rows
    # under it (same columns, close below).
    def revision_tables
      @words.group_by(&:line).filter_map do |_, line|
        texts = line.map(&:text)
        next unless texts.any? { |t| t.match?(REV_HEADER) } && texts.any? { |t| t.match?(REV_COLUMN) }

        area = line.map(&:box).reduce(:union)
        row = area.height
        loop do
          below = @words.map(&:box).select { |b| b.y0 >= area.y0 && b.y0 <= area.y1 + row * 1.6 && b.x0 >= area.x0 - row && b.x1 <= area.x1 + row }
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
    def build_pdf(png, part_number_boxes)
      doc = Prawn::Document.new(page_size: [ @width, @height ], margin: 0,
                                info: { Title: "", Author: "", Subject: "", Keywords: "", Creator: "", Producer: "" })
      doc.image png, at: [ 0, @height ], width: @width, height: @height
      doc.fill_color "000000"
      part_number_boxes.each { |b| stamp(doc, b.padded(-PAD)) }
      doc.render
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
