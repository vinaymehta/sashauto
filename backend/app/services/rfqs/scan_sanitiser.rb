require "open3"

module Rfqs
  # The scan path of Rfqs::DrawingSanitiser: a drawing whose lettering is a picture (a scanned sheet, or a Creo export
  # with its lettering drawn as lines and only the "John Deere Confidential … Printed …" banner as text), so there are no
  # word boxes to find things by.
  #
  # Reading every name and code of a scan's small title-block lettering by OCR is not reliable (tried 9 Dec 2026: the
  # Moline address and the drafters' names were left), so the Deere parts of the sheet are found by the drawing's own
  # LINES, as whole regions, and OCR only adds the loose words:
  #
  # * the title block: the horizontal lines that branch off the frame's right edge in the lower half of the sheet, from
  #   the bottom frame up while they stay close together; each one's left end marks how far left the block reaches on
  #   that row (a block can be stepped: 54's H-86759 is wider at the bottom). Blanked from there to the sheet's right and
  #   bottom edges, so its names, dates, address, notice and the Deere PN all go at once;
  # * the revision table: the same in the upper half (lines branching off the right frame, from the top frame down), and
  #   any other table whose header row OCR reads (REVISION / DATE / BY …: 15's table sits bottom left): blanked whole;
  # * the margins outside the frame (banner, side strip with the part number written upward, zone letters);
  # * by OCR (tesseract, word boxes): DEERE / JOHN / MOLINE / ILLINOIS / 61265 / CONFIDENTIAL / PROPRIETARY / COPYRIGHT
  #   (the cell they are in when it is a small box such as "RESTRICTED … DEERE & CO. PERSONNEL ONLY", else the phrase),
  #   JD standard codes (JDM A4-3, JDS-G113: the code with them) and the Deere PN (read leniently: OCR's I for 1, O for 0).
  #
  # Boxes are in points, origin top left, as DrawingSanitiser's. Whatever OCR cannot read is still blanked when it lies
  # in one of those regions; what lies elsewhere and OCR cannot read is the residual risk, and Rfqs::SanitiseDrawing's
  # OCR check of the result stays the gate.
  #
  #   scan = Rfqs::ScanSanitiser.new(png: path, dpi: 300, width: 1584.0, height: 1224.0, deere_pn: "N199131").call
  #   scan.boxes        # => [Box(kind: :title_block …), …]
  #   scan.notes_area   # => the cleared title block (where the requirement notes go) or nil
  #   scan.warnings     # => why it could not be cleaned (blocking), else []
  class ScanSanitiser
    Box = DrawingSanitiser::Box
    OcrWord = Data.define(:text, :box, :conf)

    ANALYSIS_DPI = 100 # the line search runs on a 100 dpi black/white copy (a 1 px line at 300 dpi still shows)
    BRAND = /\A(?:JOHN|DEERE|DEERES|MOLINE|ILLINOIS|61265|CONFIDENTIAL|PROPRIETARY|COPYRIGHT|COPYRIGHTED|UNPUBLISHED|UNIMIL)\z/
    FUZZY_BRAND = %w[DEERE MOLINE ILLINOIS CONFIDENTIAL PROPRIETARY COPYRIGHT].freeze
    # JDM, JDS-G113, JDS19, JD90; OCR reads a scan's J as I and its D as O at times (42's "JDN 200" came out "JON 200")
    # (and glues a stray mark before it: 225's "JDS 19" came out "UJDS 19")
    STANDARD = /\A(?:[A-Z]?JD[A-Z]{0,2}(?:-?[A-Z0-9]{0,6})?|[JIU]D[A-Z]{0,2}(?:-?[A-Z0-9]{0,6})?|[JI][O0][MSNHQ](?:-?[A-Z]?\d[A-Z0-9]{0,5})?)\z/
    CODE = /\A(?=[A-Z0-9.\-]*\d)[A-Z0-9][A-Z0-9.\-]{0,9}\z/ # the code after "JDM": A4-3, F11A3 (OCR: FIIA3), G113, 5160H
    REV_WORD = /\A(?:REV|REVISION|REVISIONS|DESCRIPTION|DATE|BY|APPR|APPROVED|DECISION|ZONE|SYM|CHANGE|ECN|DOC)\z/

    attr_reader :boxes, :notes_area, :warnings, :part_number_boxes

    def initialize(png:, dpi:, width:, height:, deere_pn:)
      @png = png
      @dpi = dpi.to_f
      @width = width.to_f   # points
      @height = height.to_f
      @deere_pn = deere_pn.to_s.upcase.gsub(/[^A-Z0-9]/, "")
      @boxes = []
      @part_number_boxes = []
      @warnings = []
      @notes_area = nil
    end

    def call
      load_raster
      @ocr = read_ocr
      find_frame
      title = title_block
      if title.empty?
        @warnings << "Scanned drawing held back: its title block could not be found, so it could not be cleaned."
        return self
      end

      @boxes.concat(title)
      @boxes.concat(revision_tables)
      @boxes.concat(margins)
      @boxes.concat(brand_boxes(@boxes.dup))
      @boxes.concat(standard_boxes)
      @part_number_boxes = part_numbers
      @boxes.concat(@part_number_boxes)
      @boxes.concat(person_rows)
      @notes_area = notes_area_of(title)
      if @part_number_boxes.empty?
        @warnings << "Scanned drawing held back: the Deere part number could not be read on it, so the SASH PN could not be placed."
      end
      self
    end

    private

    # ---- the black/white copy ------------------------------------------------------------------------------------

    def load_raster
      scale = ANALYSIS_DPI / @dpi
      out, err, status = Open3.capture3("convert", @png, "-filter", "Box", "-resize", "#{(scale * 100).round(4)}%",
                                        "-threshold", "75%", "-depth", "8", "pgm:-", binmode: true)
      raise DrawingSanitiser::Error, "convert failed: #{err.lines.first&.strip}" unless status.success?

      header = out.match(/\AP5\s+(\d+)\s+(\d+)\s+(\d+)\s/) or raise DrawingSanitiser::Error, "Could not read the scan."
      @w = header[1].to_i
      @h = header[2].to_i
      @pixels = out.byteslice(header[0].bytesize, @w * @h)
      @pt = 72.0 / ANALYSIS_DPI # points per analysis pixel
    end

    def dark?(x, y)
      x >= 0 && y >= 0 && x < @w && y < @h && @pixels.getbyte(y * @w + x) < 128
    end

    # Follows a line from (x, y) along x (dir -1 / +1), letting it drift a pixel at a time (a scan is seldom straight) but
    # never far (so it does not climb a letter or a leader), across gaps of up to `gap` pixels. Returns the x it ends at.
    def follow_h(x, y, dir, gap: 5)
      cx, cy, last, miss, steps = x, y, x, 0, 0
      loop do
        cx += dir
        steps += 1
        break unless cx.between?(0, @w - 1)

        off = [ 0, -1, 1 ].find { |d| dark?(cx, cy + d) && (cy + d - y).abs <= 2 + steps / 40 }
        if off
          cy += off
          last = cx
          miss = 0
        else
          miss += 1
          break if miss > gap
        end
      end
      last
    end

    def follow_v(x, y, dir, gap: 5)
      cx, cy, last, miss, steps = x, y, y, 0, 0
      loop do
        cy += dir
        steps += 1
        break unless cy.between?(0, @h - 1)

        off = [ 0, -1, 1 ].find { |d| dark?(cx + d, cy) && (cx + d - x).abs <= 2 + steps / 40 }
        if off
          cx += off
          last = cy
          miss = 0
        else
          miss += 1
          break if miss > gap
        end
      end
      last
    end

    def v_run(x, y) = follow_v(x, y, 1) - follow_v(x, y, -1)
    def h_run(x, y) = follow_h(x, y, 1) - follow_h(x, y, -1)

    # The frame: the long lines nearest each edge (nil when a side has none, as a sheet cut at its border).
    def find_frame
      rows = [ 0.35, 0.5, 0.65 ].map { |f| (@h * f).round }
      cols = [ 0.35, 0.5, 0.65 ].map { |f| (@w * f).round }
      # (a vector export often has a hairline round the page itself: the outer 1 % is skipped)
      ex = (@w * 0.01).ceil
      ey = (@h * 0.01).ceil
      @right = ((@w * 0.9).round...(@w - ex)).to_a.reverse.find { |x| rows.any? { |y| dark?(x, y) && v_run(x, y) > @h * 0.45 } }
      @left = (ex..(@w * 0.1).round).find { |x| rows.any? { |y| dark?(x, y) && v_run(x, y) > @h * 0.45 } }
      @bottom = ((@h * 0.88).round...(@h - ey)).to_a.reverse.find { |y| cols.any? { |x| dark?(x, y) && h_run(x, y) > @w * 0.45 } }
      @top = (ey..(@h * 0.12).round).find { |y| cols.any? { |x| dark?(x, y) && h_run(x, y) > @w * 0.45 } }
    end

    # The x of the frame's right line at row y (it can lean a little on a scan).
    def right_at(y)
      (-4..4).map { |d| @right + d }.select { |x| dark?(x, y) }.max
    end

    # The horizontal lines that leave the right frame line between rows y0 and y1, longer than `min` pixels: [y, left x].
    def branches(y0, y1, min)
      found = []
      (y0..y1).each do |y|
        # from the frame line, or from a second frame line just inside it (a double border)
        starts = ((@right - 25)..(@right + 4)).select { |x| dark?(x, y) }
        next if starts.empty?

        left = starts.map { |x| follow_h(x, y, -1, gap: 12) }.min # a scanned line is often broken for a few pixels
        found << [ y, left ] if @right - left >= min
      end
      # one entry per line (a line is a few rows thick): its leftmost reach
      found.chunk_while { |a, b| b[0] - a[0] <= 2 }.map { |group| [ group.first[0], group.map(&:last).min ] }
    end

    # ---- the regions ---------------------------------------------------------------------------------------------

    def title_block
      return anchor_block unless @right && @bottom

      lines = branches((@h * 0.45).round, @bottom - 3, [ @w * 0.12, 0.8 * ANALYSIS_DPI ].max).sort_by { |y, _| -y }
      max_gap = @h * 0.16
      kept = []
      previous = @bottom
      lines.each do |y, left|
        break if previous - y > max_gap
        # a second border line just above the frame's bottom (a double border) is no title block
        next if y > @bottom - @h * 0.012 && left <= (@left || 0) + @w * 0.05

        kept << [ y, left ]
        previous = y
      end
      blocks = kept.map { |y, left| box(:title_block, left - 3, y - 3, @w, @h) }
      # Deere words OCR read low on the right but outside the block found (a block with no line to the frame): the
      # anchors' area joins it.
      missed = anchors.reject { |a| blocks.any? { |b| inside?(a.box, b) } }
      blocks.concat(anchor_block(missed)) if missed.any?
      blocks
    end

    # Words that only a title block holds, read low on the right of the sheet.
    def anchors
      @anchors ||= @ocr.select do |w|
        w.box.x0 > @width * 0.45 && w.box.y0 > @height * 0.55 &&
          w.text.match?(/\A(?:DEERE|MOLINE|ILLINOIS|61265|ORIGINATOR|ORIGINATION|COPYRIGHT|PROPRIETARY)\z/)
      end
    end

    # Without lines: from the anchors out to the sheet's right and bottom edges, with a generous margin.
    def anchor_block(words = anchors)
      return [] if words.empty?

      area = words.map(&:box).reduce(:union)
      [ Box.new(kind: :title_block, x0: area.x0 - @width * 0.08, y0: area.y0 - @height * 0.04, x1: @width, y1: @height) ]
    end

    # Where the requirement notes go: the largest of the title block's parts, inside the frame, and above the SASH PN
    # when that is written inside it.
    def notes_area_of(blocks)
      block = blocks.max_by { |b| b.width * b.height }
      right = @right ? @right * @pt - 3 : @width * 0.985
      bottom = @bottom ? @bottom * @pt - 3 : @height * 0.985
      area = Box.new(kind: :title_block, x0: block.x0 + 4, y0: block.y0 + 4, x1: [ block.x1, right ].min, y1: [ block.y1, bottom ].min)
      pn_top = @part_number_boxes.select { |b| inside?(b, block) }.map(&:y0).min
      pn_top && pn_top - area.y0 > area.height * 0.4 ? area.with(y1: pn_top - 2) : area
    end

    # A person's label of a title block (DWN, CHK, ENGR, APVD, DRAWN, ORIGINATOR …) in the lower part of the sheet: its row
    # out to the right edge and the line under it, where the name or initials sit (a block whose lines were not all found
    # still loses its names).
    PERSON = /\A(?:DWN|DRN|DRAWN|DR|CHK|CHKD|CHECKED|ENGR|ENG|APVD|APPD|APPR|APPROVED|ORIGINATOR|DESIGNED|DRAFTER|RELEASED)\z/
    def person_rows
      @ocr.select { |w| w.text.gsub(/[^A-Z]/, "").match?(PERSON) && w.box.y0 > @height * 0.5 && w.box.x0 > @width * 0.2 }.map do |w|
        h = [ w.box.height, 5 ].max
        Box.new(kind: :title_block, x0: w.box.x0 - 3, y0: w.box.y0 - h * 0.6, x1: @width, y1: [ w.box.y1 + h * 2.2, @height ].min)
      end
    end

    # The table hanging from the top right (Deere's revision table), and any table whose header row OCR reads.
    def revision_tables
      tables = []
      if @right && @top
        lines = branches(@top + 3, (@h * 0.45).round, [ @w * 0.12, 0.8 * ANALYSIS_DPI ].max).sort_by(&:first)
        previous = @top
        kept = []
        lines.each do |y, left|
          break if y - previous > @h * 0.1
          next if @left && left <= @left + 3 # a line across the whole sheet is no table

          kept << [ y, left ]
          previous = y
        end
        tables.concat(kept.map { |y, left| box(:revision_table, left - 3, 0, @w, y + 3) })
      end
      tables.concat(header_tables)
    end

    # A row of revision-table column names (REV / DATE / DESCRIPTION / BY …: two or more on one row): the table around it,
    # from the horizontal line just under (or over) the header to the ends of the table's side line.
    def header_tables
      words = @ocr.select { |w| w.text.match?(REV_WORD) }
      rows = words.sort_by { |w| w.box.y0 }.chunk_while { |a, b| (b.box.y0 - a.box.y0).abs < [ a.box.height, 6 ].max }
      rows.filter_map do |row|
        next if row.size < 2
        # outside the frame (the MODEL RL / DRW REV strip under it): the margins are blanked anyway
        next if (@bottom && row.first.box.y0 > @bottom * @pt - 2) || (@top && row.first.box.y1 < @top * @pt + 2)

        area = row.map(&:box).reduce(:union)
        table_around(area) || (row.size >= 3 ? table_guess(area) : nil)
      end
    end

    def table_around(area)
      x0, y0, x1, y1 = px(area)
      cx = (x0 + x1) / 2
      min = [ (x1 - x0), 0.5 * ANALYSIS_DPI ].max
      # the nearest long horizontal line below the header, else above it
      line_y = (y1..[ y1 + 20, @h - 1 ].min).find { |y| dark?(cx, y) && h_run(cx, y) >= min } ||
               (([ y0 - 20, 0 ].max)..y0).to_a.reverse.find { |y| dark?(cx, y) && h_run(cx, y) >= min }
      return nil unless line_y
      # the frame (a header that sits on the border, as the MODEL RL / DRW RL strip) is no table line
      return nil if [ @top, @bottom ].compact.any? { |f| (line_y - f).abs <= 6 }

      left = follow_h(cx, line_y, -1)
      right = follow_h(cx, line_y, 1)
      return nil if right - left > @w * 0.6 # the frame, not a table

      # the table's height: its side lines, followed up and down from that line
      tops = []
      bottoms = []
      [ left, right ].each do |x|
        sx = (-2..2).map { |d| x + d }.find { |c| dark?(c, line_y + 2) || dark?(c, line_y - 2) } or next
        tops << follow_v(sx, line_y, -1)
        bottoms << follow_v(sx, line_y, 1)
      end
      top = [ tops.min || line_y, y0 ].min
      bottom = [ bottoms.max || line_y, y1 ].max
      return nil if bottom - top > @h * 0.6

      box(:revision_table, left - 3, top - 3, right + 3, bottom + 3)
    end

    # A header whose table lines could not be followed (a faint scan): its rows sit above or below it, so a band of
    # eight header heights each way, a little wider than the header.
    def table_guess(area)
      reach = area.height * 8
      area.with(kind: :revision_table, x0: area.x0 - area.height * 3, x1: area.x1 + area.height * 3,
                y0: area.y0 - reach, y1: area.y1 + reach)
    end

    # Outside the frame: the banner, the side strip (part number written upward), zone letters, the sheet's edge.
    def margins
      out = []
      out << box(:title_block, @right + 2, 0, @w, @h) if @right
      out << box(:title_block, 0, @bottom + 2, @w, @h) if @bottom
      out << box(:title_block, 0, 0, @w, @top - 2) if @top
      # the part-number strip straddles the top frame line on the right: a little under the line there too
      out << box(:title_block, @w * 0.45, 0, @w, @top + @h * 0.012) if @top
      out << box(:title_block, 0, 0, @left - 2, @h) if @left
      out
    end

    # ---- OCR -----------------------------------------------------------------------------------------------------

    def read_ocr
      out, _err, status = Open3.capture3("tesseract", @png, "-", "--psm", "11", "tsv")
      return [] unless status.success?

      scale = 72.0 / @dpi
      out.lines.drop(1).filter_map do |l|
        f = l.chomp.split("\t")
        next if f.size < 12 || f[11].to_s.strip.empty?

        x, y, w, h = f[6..9].map(&:to_i)
        text = f[11].upcase.gsub(/[^A-Z0-9&\-.\/]/, "").sub(/[.\-\/]+\z/, "")
        next if text.empty?

        OcrWord.new(text: text, box: Box.new(kind: nil, x0: x * scale, y0: y * scale, x1: (x + w) * scale, y1: (y + h) * scale),
                    conf: f[10].to_f)
      end
    end

    # A Deere word: the small box it sits in (a stamp such as "FOR USE OF DEERE & CO. PERSONNEL ONLY"), else the phrase on
    # its row.
    def brand_boxes(regions)
      @ocr.select { |w| brand?(w.text) }.map do |w|
        next w.box.with(kind: :brand).padded(2.5) if regions.any? { |r| inside?(w.box, r) } # already blanked with its region

        cell = cell_around(w.box)
        cell ? cell.with(kind: :brand) : phrase(w).with(kind: :brand)
      end
    end

    def brand?(text)
      word = text.gsub(/[^A-Z0-9]/, "")
      return true if word.match?(BRAND) || text.match?(/\A(?:DEERE|JOHN)/)

      word.length >= 5 && FUZZY_BRAND.any? { |b| (b.length - word.length).abs <= 1 && distance(b, word) <= 1 }
    end

    # The word and its neighbours on the same row (gaps under two letter heights), padded.
    def phrase(word)
      area = word.box
      h = word.box.height
      loop do
        # the word's own row only (its height, not the growing area's: that would snowball down the sheet)
        near = @ocr.select do |o|
          (o.box.y0 - word.box.y0).abs < h * 0.6 && o.box.height < h * 2 && o.box.x0 <= area.x1 + h * 2 && o.box.x1 >= area.x0 - h * 2
        end
        grown = near.map(&:box).reduce(area, :union)
        break if grown == area

        area = grown
      end
      area.padded([ word.box.height * 0.35, 2.5 ].max)
    end

    # The closed box around a word, when it is small (a stamp, a cell): its four lines, each within reach.
    def cell_around(word_box)
      x0, y0, x1, y1 = px(word_box)
      cy = (y0 + y1) / 2
      cx = (x0 + x1) / 2
      reach_x = (@w * 0.3).round
      reach_y = (@h * 0.15).round
      tall = [ (y1 - y0) * 1.5, 4 ].max
      wide = [ (x1 - x0), 8 ].max
      left = (x0 - 1).downto([ x0 - reach_x, 0 ].max).find { |x| dark?(x, cy) && v_run(x, cy) >= tall }
      right = (x1 + 1).upto([ x1 + reach_x, @w - 1 ].min).find { |x| dark?(x, cy) && v_run(x, cy) >= tall }
      top = (y0 - 1).downto([ y0 - reach_y, 0 ].max).find { |y| dark?(cx, y) && h_run(cx, y) >= wide }
      bottom = (y1 + 1).upto([ y1 + reach_y, @h - 1 ].min).find { |y| dark?(cx, y) && h_run(cx, y) >= wide }
      return nil unless left && right && top && bottom
      return nil if right - left > @w * 0.3 || bottom - top > @h * 0.15 # no small box: a phrase instead
      # four lines that really close a box: the top and bottom run from side to side, the sides from top to bottom
      closed = follow_h(left + 1, top, 1) >= right - 3 && follow_h(left + 1, bottom, 1) >= right - 3 &&
               follow_v(left, top + 1, 1) >= bottom - 3 && follow_v(right, top + 1, 1) >= bottom - 3
      return nil unless closed

      box(:brand, left, top, right, bottom).padded(1)
    end

    # JD standard codes: the code word and the code after it on the same row.
    def standard_boxes
      @ocr.each_with_index.flat_map do |w, i|
        next [] unless w.text.match?(STANDARD) && !part_number?(w.text)

        parts = [ w.box ]
        nxt = @ocr[i + 1]
        # the code read with OCR's letters for digits too ("FIOA" for F10A, 225), when short as codes are
        code = nxt && (nxt.text.match?(CODE) || (nxt.text.length <= 5 && fold(nxt.text).match?(CODE)))
        if code && (nxt.box.y0 - w.box.y0).abs < w.box.height * 0.6 && nxt.box.x0 - w.box.x1 < w.box.height * 1.5
          parts << nxt.box
        end
        [ parts.reduce(:union).with(kind: :standard).padded([ w.box.height * 0.3, 2.5 ].max) ]
      end
    end

    # The Deere PN wherever OCR reads it, leniently (I/L for 1, O for 0, S for 5, Z for 2, B for 8; one letter off).
    def part_numbers
      return [] if @deere_pn.length < 5

      targets = [ @deere_pn, @deere_pn.delete_prefix("JX") ].uniq.select { |t| t.length >= 5 }.map { |t| fold(t) }
      @ocr.filter_map do |w|
        text = fold(w.text.gsub(/[^A-Z0-9]/, ""))
        next if text.length < 5

        hit = targets.any? do |t|
          text.include?(t) || ((text.length - t.length).abs <= 1 && distance(text, t) <= 1 && t.length >= 6)
        end
        w.box.with(kind: :part_number).padded([ w.box.height * 0.2, 2.5 ].max) if hit
      end
    end

    def part_number?(text) = part_numbers_folded.any? { |t| fold(text.gsub(/[^A-Z0-9]/, "")).include?(t) }

    def part_numbers_folded
      @part_numbers_folded ||= [ @deere_pn, @deere_pn.delete_prefix("JX") ].uniq.select { |t| t.length >= 5 }.map { |t| fold(t) }
    end

    def fold(text) = text.tr("ILOSZBQD", "11052800")

    def distance(a, b)
      prev = (0..b.length).to_a
      a.each_char.with_index(1) do |ca, i|
        cur = [ i ]
        b.each_char.with_index(1) { |cb, j| cur << [ prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (ca == cb ? 0 : 1) ].min }
        prev = cur
      end
      prev.last
    end

    # ---- units ---------------------------------------------------------------------------------------------------

    # A box in points from analysis pixels.
    def box(kind, x0, y0, x1, y1)
      Box.new(kind: kind, x0: [ x0, 0 ].max * @pt, y0: [ y0, 0 ].max * @pt, x1: [ x1, @w ].min * @pt, y1: [ y1, @h ].min * @pt)
    end

    # A box in points to analysis pixels.
    def px(b)
      [ (b.x0 / @pt).floor, (b.y0 / @pt).floor, (b.x1 / @pt).ceil, (b.y1 / @pt).ceil ]
    end

    def inside?(inner, outer)
      inner.x0 >= outer.x0 - 1 && inner.y0 >= outer.y0 - 1 && inner.x1 <= outer.x1 + 1 && inner.y1 <= outer.y1 + 1
    end
  end
end
