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
  #   JD standard codes (JDM A4-3, JDS-G113: the code with them) and the Deere PN (read leniently: OCR's I for 1, O for 0);
  #   the child parts' Deere numbers (balloons, notes), which get SASH PNs in their place.
  #
  # The title block never takes more than its share of the sheet, its rows must end on its wall, and no edge of a region
  # runs through a line OCR reads (SASH feedback 25 Dec 2026, point 7: on a long sheet it grew over a view and cut a note).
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
    OcrWord = Data.define(:text, :box, :conf, :raw) # raw: as OCR read it ("1:2"; text keeps letters, digits, & - . /)

    ANALYSIS_DPI = 100 # the line search runs on a 100 dpi black/white copy (a 1 px line at 300 dpi still shows)
    BRAND = /\A(?:JOHN|DEERE|DEERES|MOLINE|ILLINOIS|61265|CONFIDENTIAL|PROPRIETARY|COPYRIGHT|COPYRIGHTED|UNPUBLISHED|UNIMIL)\z/
    FUZZY_BRAND = %w[DEERE MOLINE ILLINOIS CONFIDENTIAL PROPRIETARY COPYRIGHT].freeze
    # JDM, JDS-G113, JDS19, JD90; OCR reads a scan's J as I and its D as O at times (42's "JDN 200" came out "JON 200")
    # (and glues a stray mark before it: 225's "JDS 19" came out "UJDS 19")
    STANDARD = /\A(?:[A-Z]?JD[A-Z]{0,2}(?:-?[A-Z0-9]{0,6})?|[JIU]D[A-Z]{0,2}(?:-?[A-Z0-9]{0,6})?|[JI][O0][MSNHQ](?:-?[A-Z]?\d[A-Z0-9]{0,5})?)\z/
    CODE = /\A(?=[A-Z0-9.\-]*\d)[A-Z0-9][A-Z0-9.\-]{0,9}\z/ # the code after "JDM": A4-3, F11A3 (OCR: FIIA3), G113, 5160H
    REV_WORD = /\A(?:REV|REVISION|REVISIONS|DESCRIPTION|DATE|BY|APPR|APPROVED|DECISION|ZONE|SYM|CHANGE|ECN|DOC)\z/

    attr_reader :boxes, :notes_area, :warnings, :part_number_boxes, :frame, :children, :facts

    # `ocr_png`: the same page at Rfqs::DrawingSanitiser::DPI for OCR, when `png` is coarser (a large sheet).
    def initialize(png:, dpi:, width:, height:, deere_pn:, ocr_png: nil)
      @png = png
      @dpi = dpi.to_f
      @ocr_png = ocr_png
      @width = width.to_f   # points
      @height = height.to_f
      @deere_pn = deere_pn.to_s.upcase.gsub(/[^A-Z0-9]/, "")
      @boxes = []
      @part_number_boxes = []
      @warnings = []
      @notes_area = nil
      @children = []
      @facts = {}
    end

    def call
      load_raster
      @ocr = read_ocr
      find_frame
      # The sheet's own frame, as found from its lines: drawn back after cleaning (blanking the margins and the title
      # block to the sheet's edge took parts of it, RFQ 3902885).
      @frame = box(:frame, @left, @top, @right + 1, @bottom + 1) if @left && @top && @right && @bottom
      title = title_block
      if title.empty?
        @warnings << "Scanned drawing held back: its title block could not be found, so it could not be cleaned."
        return self
      end

      title = keep_material(title, material_cell)
      # No edge through a line of text (SASH feedback 25 Dec 2026, point 7: the block's edge cut a note beside it in two)
      lines = text_lines
      title = title.flat_map { |b| DrawingSanitiser.uncut(b, lines) }
      @boxes.concat(title)
      @boxes.concat(revision_tables.flat_map { |b| DrawingSanitiser.uncut(b, lines) })
      @boxes.concat(margins)
      @boxes.concat(brand_boxes(@boxes.dup))
      @boxes.concat(standard_boxes)
      @part_number_boxes = part_numbers
      @boxes.concat(@part_number_boxes)
      @boxes.concat(person_rows)
      @children = child_numbers
      @facts = facts_in(title)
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
      # (a vector export often has a hairline round the page itself: the outer 1 % is skipped, at most 0.12 in: on a long
      # sheet 1 % of its width reached past the frame itself, 42 in sheet of the JXAE49261 look-alike, 25 Dec 2026)
      ex = [ (@w * 0.01).ceil, (0.12 * ANALYSIS_DPI).round ].min
      ey = [ (@h * 0.01).ceil, (0.12 * ANALYSIS_DPI).round ].min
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
        # from the frame line, or from a second frame line just inside it (a double border): a long vertical line there.
        # A table that only ends near the frame (a parts list whose right side stops short of it, RFQ 4571814) is not
        # the title block.
        starts = ((@right - 25)..(@right + 4)).select { |x| dark?(x, y) && (x >= @right - 4 || v_run(x, y) > @h * 0.45) }
        next if starts.empty?

        left = starts.map { |x| follow_h(x, y, -1, gap: 12) }.min # a scanned line is often broken for a few pixels
        found << [ y, left ] if @right - left >= min
      end
      # one entry per line (a line is a few rows thick): its leftmost reach
      found.chunk_while { |a, b| b[0] - a[0] <= 2 }.map { |group| [ group.first[0], group.map(&:last).min ] }
    end

    # ---- the regions ---------------------------------------------------------------------------------------------

    # The most of the sheet a title block takes, in points: never more than 35 % of its height (330 points on a small
    # sheet), and on a sheet wider than 18 in never more than 40 % of its width (650 points). On a long, wide sheet (the
    # 42 in JXAE49261, SASH feedback 25 Dec 2026, point 7) the block grew over the lower view and its overall length.
    def cap_w = @width > 1300 ? [ @width * 0.4, 650.0 ].max : @width
    def cap_h = [ @height * 0.35, 330.0 ].max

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
        break if (@bottom - y) * @pt > cap_h || (@right - left) * @pt > cap_w

        # A row of the block ends on the block's wall: a line from its left end down to the next row at least as wide (or
        # to the frame). A line of the drawing that runs into the frame (a long view's edge) has none: the block stops.
        below = kept.select { |_, l| l <= left + 3 }.map(&:first).min || @bottom
        break unless wall_down?(left, y, below)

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

    # A vertical line from (x, y) down to row `below` (a few pixels short is enough; a scan's line drifts and breaks).
    def wall_down?(x, y, below)
      need = below - y
      return true if need <= 4

      ((x - 2)..(x + 3)).any? { |cx| follow_v(cx, y, 1) >= below - [ need * 0.1, 4 ].max }
    end

    # The material cell of an older sheet (MATL / PURCHASE / 7/16-14 UNC-2A / SPECIAL … / HEX HEAD CAP SCREW, RFQ
    # 3902886), at the left of the title block: the block's left edge cut it in two. It is the material the supplier
    # needs, and OCR misreads its small lettering ("T/16-14" for 7/16-14), so it is kept whole, as drawn: the title block
    # stops at its right wall. Deere codes in it ("JDM A17F") are still blanked by #standard_boxes.
    MATL = /\A(?:MATL|MATERIAL)[:.]?\z/
    def material_cell
      # (anywhere along the bottom: on a small sheet the block runs the full width, MATL at its far left, RFQ 3902885)
      bottom_words = @ocr.select { |w| w.box.y0 > @height * 0.6 }
      # The MATL caption; when OCR cannot read it (it is tiny), the JDM material code written in the cell ("JDM A17F").
      label = bottom_words.find { |w| w.text.match?(MATL) } ||
              bottom_words.each_cons(2).find { |w, nxt| w.text.match?(/\A[JI][DO]M\z/) && fold(nxt.text).match?(CODE) && (nxt.box.y0 - w.box.y0).abs < w.box.height * 0.6 }&.first
      return nil unless label

      x0, y0, x1, y1 = px(label.box)
      cy = (y0 + y1) / 2
      # Its side walls: straight lines through the label's row, dark over nearly all of a stretch several rows tall
      # (stacked letters of the rows above and below leave gaps; a ruled line does not).
      reach = (label.box.height * 3 / @pt).round
      wall = lambda do |x|
        rows = ((cy - reach)..(cy + reach)).select { |y| y.between?(0, @h - 1) }
        rows.count { |y| (-1..1).any? { |d| dark?(x + d, y) } } >= rows.size * 0.95
      end
      left = (x0 - 1).downto([ x0 - (@w * 0.5).round, 0 ].max).find { |x| wall.(x) }
      right = (x1 + 1).upto([ x1 + (@w * 0.5).round, @w - 1 ].min).find { |x| wall.(x) }
      return nil unless left && right

      # its top line: the first line above that runs across most of the cell (letters of the rows above it do not)
      mid = (left + right) / 2
      top = (y0 - 1).downto([ y0 - (@h * 0.15).round, 0 ].max).find { |y| dark?(mid, y) && h_run(mid, y) >= (right - left) * 0.8 }
      return nil unless top

      box(:material, left, top, right + 1, @bottom || @h)
    end

    # The title-block parts that reach into the material cell start at its right wall instead.
    def keep_material(blocks, cell)
      return blocks unless cell

      blocks.map do |b|
        rows = b.y1 > cell.y0 && b.y0 < cell.y1
        # (only a cell at the block's side: a MATERIAL row across the whole block, "MATERIAL: SEE PARTS LIST" on the
        # JXAE49261 look-alike, left nothing of the block to blank)
        narrow = cell.width < (b.x1 - b.x0) * 0.5
        rows && narrow && b.x0 < cell.x1 && b.x1 > cell.x1 ? b.with(x0: cell.x1) : b
      end
    end

    # Words that only a title block holds, read low on the right of the sheet.
    def anchors
      @anchors ||= @ocr.select do |w|
        w.box.x0 > [ @width * 0.45, @width - cap_w ].max && w.box.y0 > [ @height * 0.55, @height - cap_h ].max &&
          w.text.match?(/\A(?:DEERE|MOLINE|ILLINOIS|61265|ORIGINATOR|ORIGINATION|COPYRIGHT|PROPRIETARY)\z/)
      end
    end

    # Without lines: from the anchors out to the sheet's right and bottom edges, with a generous margin.
    def anchor_block(words = anchors)
      return [] if words.empty?

      area = words.map(&:box).reduce(:union)
      # (the margin round them: at most 100 x 40 points, so on a long sheet it does not reach over the drawing)
      [ Box.new(kind: :title_block, x0: area.x0 - [ @width * 0.08, 100 ].min, y0: area.y0 - [ @height * 0.04, 40 ].min, x1: @width, y1: @height) ]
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
      # (inside the title block's share of the sheet: on a long sheet a stray "DR" read in a lower view cut a strip through it)
      @ocr.select do |w|
        w.text.gsub(/[^A-Z]/, "").match?(PERSON) && w.box.y0 > [ @height * 0.5, @height - cap_h ].max && w.box.x0 > [ @width * 0.2, @width - cap_w ].max
      end.map do |w|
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
    # Below the header the band stops at the table's last row line (a line under most of the header's width): the drawing
    # below is not the table (RFQ 3902885: the band reached the dimension 4.00 and cut it to "4.").
    def table_guess(area)
      reach = area.height * 8
      guess = area.with(kind: :revision_table, x0: area.x0 - area.height * 3, x1: area.x1 + area.height * 3,
                        y0: area.y0 - reach, y1: area.y1 + reach)
      x0, _, x1, y1 = px(area)
      span = x1 - x0
      probes = [ 0.2, 0.5, 0.8 ].map { |f| (x0 + span * f).round }
      row_lines = (y1..[ (guess.y1 / @pt).ceil, @h - 1 ].min).select do |y|
        probes.count { |x| dark?(x, y) } >= 2 && probes.any? { |x| dark?(x, y) && h_run(x, y) >= span * 0.8 }
      end
      last = row_lines.chunk_while { |a, b| b - a <= 2 }.map(&:last).last
      return guess unless last

      # and across, to the ends of that line (the table's own walls), not a guess from the header's width
      start = probes.find { |x| dark?(x, last) } || probes[1]
      left = follow_h(start, last, -1)
      right = follow_h(start, last, 1)
      guess.with(x0: [ guess.x0, (left - 3) * @pt ].min, x1: [ guess.x1, (right + 3) * @pt ].max, y1: (last + 3) * @pt)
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
      out, _err, status = Open3.capture3("tesseract", @ocr_png || @png, "-", "--psm", "11", "tsv")
      return [] unless status.success?

      scale = 72.0 / (@ocr_png ? DrawingSanitiser::DPI : @dpi)
      out.lines.drop(1).filter_map do |l|
        f = l.chomp.split("\t")
        next if f.size < 12 || f[11].to_s.strip.empty?

        x, y, w, h = f[6..9].map(&:to_i)
        text = f[11].upcase.gsub(/[^A-Z0-9&\-.\/]/, "").sub(/[.\-\/]+\z/, "")
        next if text.empty?

        OcrWord.new(text: text, box: Box.new(kind: nil, x0: x * scale, y0: y * scale, x1: (x + w) * scale, y1: (y + h) * scale),
                    conf: f[10].to_f, raw: f[11].strip)
      end
    end

    # The words OCR is sure of (not line art read as letters), as rows of text: neighbours on one row, less than two
    # letter heights apart. Boxes in points.
    def text_lines
      sure = @ocr.select { |w| w.conf >= 60 && w.text.gsub(/[^A-Z0-9]/, "").length >= 2 }
      rows = sure.sort_by { |w| [ w.box.y0, w.box.x0 ] }.each_with_object([]) do |w, out|
        row = out.find { |r| (r.last.box.y0 - w.box.y0).abs < w.box.height * 0.6 && w.box.x0 >= r.last.box.x0 && w.box.x0 - r.last.box.x1 < w.box.height * 2 }
        row ? row << w : out << [ w ]
      end
      rows.map { |r| r.map(&:box).reduce(:union) }
    end

    # The child parts' Deere numbers OCR reads (balloons "E73747", "57x H125892", a note's "E91253": SASH feedback 25 Dec
    # 2026, point 9), not this part's own: { number:, prefix:, word: the box the SASH PN is written in, blank: }. Rfqs::
    # DrawingSanitiser gives them their SASH PNs. A number OCR misreads is left; the OCR check of the result holds the
    # drawing back then.
    def child_numbers
      @ocr.filter_map do |w|
        h0 = w.box.height
        before = @ocr.select { |o| (o.box.y0 - w.box.y0).abs < h0 * 0.6 && o.box.x1 <= w.box.x0 + 1 && w.box.x0 - o.box.x1 < h0 * 2 }.max_by { |o| o.box.x1 }
        prefix, number = DrawingSanitiser.child_number(w.raw, before&.raw)
        next unless number && w.conf >= 40 && !part_number?(number)

        h = w.box.height
        row = @ocr.select { |o| !o.equal?(w) && (o.box.y0 - w.box.y0).abs < h * 0.6 }
        gap = row.map { |o| o.box.x0 >= w.box.x1 ? o.box.x0 - w.box.x1 : w.box.x0 - o.box.x1 }.select { |g| g >= 0 }.min
        side = gap ? (gap / 2.0 - 0.3).clamp(0.6, 2.5) : 2.5
        # OCR's box is the letters' own (`ink`): the SASH PN is lettered to the same capitals (Rfqs::DrawingSanitiser#stamp_child)
        room = row.map { |o| o.box.x0 - w.box.x1 }.select { |g| g >= 0 }.min
        { number: number, prefix: prefix, word: w.box.with(y0: w.box.y0 - h * 0.35, y1: w.box.y1 + h * 0.35), ink: w.box, room: room,
          blank: w.box.with(kind: :child_number, x0: w.box.x0 - side, x1: w.box.x1 + side, y0: w.box.y0 - h * 0.3, y1: w.box.y1 + h * 0.3) }
      end
    end

    # What the supplier needs from the title block (SASH feedback 25 Dec 2026, point 7), read by OCR inside the blanked
    # block: the scale, the units, the general tolerance lines. (The part name comes from the RFQ line.)
    def facts_in(blocks)
      words = @ocr.select { |w| w.conf >= 50 && blocks.any? { |b| inside?(w.box, b) } }
      facts = {}
      scale = words.find { |w| w.text.match?(/\ASCALE\z/) }
      if scale
        h = scale.box.height
        near = words.select do |w|
          w.raw.match?(DrawingSanitiser::RATIO) &&
            ((w.box.y0 - scale.box.y0).abs < h * 0.6 && (w.box.x0 - scale.box.x1).between?(-1, h * 8) ||
             (w.box.y0 - scale.box.y1).between?(-1, h * 4) && (w.box.x0 - scale.box.x0).abs < h * 8)
        end
        facts[:scale] = near.min_by { |w| (w.box.x0 - scale.box.x0).abs + (w.box.y0 - scale.box.y0).abs }&.raw
      end
      facts[:units] = words.map(&:text).grep(/\A(?:METRIC|MILLIMET(?:ER|RE)S?|INCH(?:ES)?)\z/).uniq.join(", ").presence
      rows = words.sort_by { |w| [ w.box.y0, w.box.x0 ] }.each_with_object([]) do |w, out|
        row = out.find { |r| (r.last.box.y0 - w.box.y0).abs < w.box.height * 0.6 && w.box.x0 >= r.last.box.x0 && w.box.x0 - r.last.box.x1 < w.box.height * 2 }
        row ? row << w : out << [ w ]
      end
      facts[:tolerances] = rows.select { |r| r.size >= 3 && r.map(&:text).join(" ").match?(/TOLERANC|UNLESS|UNTOLERANCED/) }.filter_map do |r|
        kept = r.each_with_index.reject do |w, i|
          brand?(w.text) || (w.text.match?(STANDARD) && !part_number?(w.text)) || (i.positive? && r[i - 1].text.match?(STANDARD) && w.text.match?(CODE))
        end
        kept.map { |w, _| w.raw }.join(" ").squish.sub(/\s+(?:PER|TO|SEE|IAW)[[:punct:]]*\z/i, "").presence
      end
      facts.compact.reject { |_, v| v.blank? }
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
        # wide to the sides, but only a little up and down: the rows above and below are often the cell's other lines
        # ("SPECIAL JDM A17F" between "3/8-16 UNC - 2A" and "HEX HEAD CAP SCREW", RFQ 3902885)
        area = parts.reduce(:union)
        side = [ w.box.height * 0.3, 2.5 ].max
        up = [ w.box.height * 0.12, 1.0 ].max
        [ area.with(kind: :standard, x0: area.x0 - side, x1: area.x1 + side, y0: area.y0 - up, y1: area.y1 + up) ]
      end
    end

    # The Deere PN wherever OCR reads it, leniently (I/L for 1, O for 0, S for 5, Z for 2, B for 8; one letter off).
    def part_numbers
      return [] if @deere_pn.length < 5

      targets = [ @deere_pn, @deere_pn.delete_prefix("JX") ].uniq.select { |t| t.length >= 5 }.map { |t| fold(t) }
      hit = lambda do |raw|
        text = fold(raw.gsub(/[^A-Z0-9]/, ""))
        text.length >= 5 && targets.any? do |t|
          text.include?(t) || ((text.length - t.length).abs <= 1 && distance(text, t) <= 1 && t.length >= 6)
        end
      end
      found = @ocr.select { |w| hit.(w.text) }.map { |w| w.box }
      # A widely spaced part number that OCR splits into pieces on one row ("RI" + "75130" for R175130, RFQ 3902887):
      # neighbouring words of the same height and row, read together.
      @ocr.each_with_index do |w, i|
        group = [ w ]
        @ocr[(i + 1)..].to_a.each do |o|
          last = group.last
          same_row = (o.box.y0 - last.box.y0).abs < last.box.height * 0.4 && (o.box.height - last.box.height).abs < last.box.height * 0.3
          close = o.box.x0 > last.box.x0 && o.box.x0 - last.box.x1 < last.box.height * 1.2
          break unless same_row && close

          group << o
          break if group.size > 3
        end
        next if group.size < 2

        (2..group.size).each do |n|
          pieces = group.first(n)
          next unless hit.(pieces.map(&:text).join)
          next if pieces.any? { |p| hit.(p.text) } # already found whole

          found << pieces.map(&:box).reduce(:union)
          break
        end
      end
      found = [ part_number_cell ].compact if found.empty?
      found.map { |b| b.with(kind: :part_number).padded([ b.height * 0.2, 2.5 ].max) }
    end

    # When OCR cannot read the part number at all (tiny lettering: 219's AH87787 came out "ANS 118I"), its place is still
    # known from the sheet itself: the title block's PART NUMBER caption, and the cell it heads (its walls and the line
    # under it, followed on the page). The value in that cell is the drawing's part number.
    def part_number_cell
      # (the title block's caption, inside the block found on the sheet: a parts list has a PART NUMBER column too)
      blocks = @boxes.select { |b| b.kind == :title_block }
      caption = @ocr.each_cons(2).select do |a, b|
        a.text == "PART" && b.text.start_with?("NUMBER") &&
          (b.box.y0 - a.box.y0).abs < a.box.height * 0.5 && b.box.x0 - a.box.x1 < a.box.height * 2
      end.select { |a, _| blocks.any? { |blk| inside?(a.box, blk) } }.max_by { |a, _| a.box.y0 } # the lowest: the block's own
      return nil unless caption

      label = caption.map(&:box).reduce(:union)
      x0, y0, x1, y1 = px(label)
      cy = (y0 + y1) / 2
      reach = [ (label.height * 2 / @pt).round, 4 ].max # a caption row is low: its walls, not the rows around it
      wall = lambda do |x|
        rows = ((cy - reach)..(cy + reach)).select { |y| y.between?(0, @h - 1) }
        rows.count { |y| (-1..1).any? { |d| dark?(x + d, y) } } >= rows.size * 0.9
      end
      # (a faint scanned wall on the left: the cell's value starts under its caption anyway)
      left = (x0 - 1).downto([ x0 - (@w * 0.05).round, 0 ].max).find { |x| wall.(x) } || x0 - 3
      right = (x1 + 1).upto([ x1 + (@w * 0.4).round, @w - 1 ].min).find { |x| wall.(x) }
      return nil unless right

      mid = (left + right) / 2
      bottom = (y1 + 2).upto([ y1 + (@h * 0.08).round, @h - 1 ].min).find { |y| dark?(mid, y) && h_run(mid, y) >= (right - left) * 0.8 }
      bottom ||= @bottom
      return nil unless bottom && bottom > y1 + 2

      box(:part_number, left + 2, y1 + 1, right - 2, bottom - 2)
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
