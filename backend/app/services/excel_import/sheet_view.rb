module ExcelImport
  # The first worksheet of an order file as it is (every column and row, values as text or numbers), for the in-app
  # Excel viewer. Rows keep their Excel row number; blank rows are left out. The sheet's XML is read directly: Roo's row
  # reader (WorkbookReader) takes several seconds for a whole file, too long to wait for after a click.
  #
  #   ExcelImport::SheetView.new(path).call
  #   # => { sheet_name: "Supplier Requirements", header_row: 1, rows: [ [ 1, [ "Type", ... ] ], [ 2, [ "Firm", ... ] ] ] }
  #
  # `layout: true` (a sheet laid out as a page, e.g. an .xlsx invoice): every row up to the last one kept, blank ones
  # too, and `layout` with how Excel shows it: column widths and row heights (px), merged cells, and each cell's style
  # (bold, italic, size, alignment, wrap, borders, fill) as an index into `styles` (#layout).
  class SheetView < WorkbookReader
    HEADERS = [ "po number", "part number" ].freeze
    DATE_TYPES = %i[date datetime time].freeze
    MAX_LAYOUT_ROWS = 3_000
    MAX_LAYOUT_COLUMNS = 100
    BORDER_WIDTHS = { "thin" => 1, "hair" => 1, "dotted" => 1, "dashed" => 1, "dashDot" => 1, "dashDotDot" => 1,
                      "medium" => 2, "mediumDashed" => 2, "mediumDashDot" => 2, "mediumDashDotDot" => 2, "slantDashDot" => 2,
                      "thick" => 3, "double" => 3 }.freeze

    def initialize(path, layout: false)
      super(path)
      @layout = layout
    end

    def call
      check_archive!
      Zip::File.open(@path) do |zip|
        @zip = zip
        sheet = xml("xl/workbook.xml").at_xpath("//sheets/sheet") or raise InvalidWorkbook.new("no_worksheet", "The workbook contains no worksheets.")
        target = xml("xl/_rels/workbook.xml.rels").at_xpath("//Relationship[@Id='#{sheet['id']}']")["Target"]
        sheet_xml = xml(target.start_with?("/") ? target.delete_prefix("/") : "xl/#{target}")
        rows = read_rows(sheet_xml)
        header = rows.first(HEADER_SEARCH_ROWS).find { |_, values| (HEADERS - values.map { |v| canonical(v) }).empty? }
        result = { sheet_name: sheet["name"], header_row: header&.first, rows: rows }
        @layout ? result.merge(layout(sheet_xml, rows)) : result
      end
    rescue Zip::Error, Nokogiri::XML::SyntaxError, ArgumentError, TypeError, NoMethodError => e
      raise InvalidWorkbook.new("corrupt_workbook", "The file could not be read as an Excel workbook (#{e.class.name.demodulize}).")
    end

    private

    def xml(name)
      Nokogiri::XML(@zip.read(name)).remove_namespaces!
    end

    def read_rows(sheet)
      sheet.xpath("/worksheet/sheetData/row").filter_map do |row|
        values = []
        row.element_children.each { |cell| values[column_index(cell["r"])] = value_of(cell) }
        values.pop while values.any? && values.last.nil?
        [ row["r"].to_i, values ] if values.any?
      end
    end

    # The page as Excel shows it: every row from 1 to the last with a value, a style or a merge (blank ones too, as
    # [n, []]), and { columns: [px], heights: { row => px }, default_height:, merges: [ [row1, col1, row2, col2] ],
    # styles: [ {...} ], cell_styles: { row => [style index per column, nil: plain] } }.
    def layout(sheet, rows)
      merges = sheet.xpath("/worksheet/mergeCells/mergeCell").filter_map do |m|
        from, to = m["ref"].to_s.split(":")
        next unless from && to

        [ from[/\d+/].to_i, column_index(from), to[/\d+/].to_i, column_index(to) ]
      end
      values_of = rows.to_h { |n, list| [ n, list.dup ] }
      styled = {}
      heights = {}
      hidden = []
      sheet.xpath("/worksheet/sheetData/row").each do |row|
        n = row["r"].to_i
        next if n > MAX_LAYOUT_ROWS

        hidden << n if row["hidden"] == "1"
        heights[n] = points_to_px(row["ht"].to_f) if row["ht"].present?
        styles = []
        row.element_children.each do |cell|
          index = column_index(cell["r"])
          next unless index < MAX_LAYOUT_COLUMNS && cell["s"].to_i.positive?

          styles[index] = style_index(cell["s"].to_i)
          value = values_of[n]&.[](index)
          values_of[n][index] = formatted(value, cell["s"].to_i) if value.is_a?(Numeric)
        end
        styled[n] = styles if styles.any?
      end
      values = values_of
      last_row = [ values.keys.max.to_i, styled.keys.max.to_i, merges.map { |m| m[2] }.max.to_i ].max.clamp(0, MAX_LAYOUT_ROWS)
      count = [ values.values.map(&:size).max.to_i, styled.values.map(&:size).max.to_i,
                merges.map { |m| m[3] + 1 }.max.to_i ].max.clamp(0, MAX_LAYOUT_COLUMNS)
      format = sheet.at_xpath("/worksheet/sheetFormatPr")
      { rows: (1..last_row).map { |n| [ n, (values[n] || []).first(count) ] },
        layout: { columns: column_widths(sheet, count, format), heights: heights.slice(*(1..last_row).to_a), hidden_rows: hidden,
                  default_height: points_to_px((format && format["defaultRowHeight"]).to_f.nonzero? || 15),
                  merges: merges.select { |r1, c1, *| r1 <= last_row && c1 < count }, styles: @layout_styles || [],
                  cell_styles: styled.transform_values { |list| list.first(count) } } }
    end

    # Each column's width in px (Excel's width is in characters of the default font: about 7 px each, plus 5).
    def column_widths(sheet, count, format)
      default = (format && (format["defaultColWidth"] || format["baseColWidth"])).to_f.nonzero? || 8.43
      widths = Array.new(count) { chars_to_px(default) }
      sheet.xpath("/worksheet/cols/col").each do |col|
        (col["min"].to_i..[ col["max"].to_i, count ].min).each do |c|
          widths[c - 1] = col["hidden"] == "1" ? 0 : chars_to_px(col["width"].to_f) if c.positive?
        end
      end
      widths
    end

    def chars_to_px(chars)
      (chars * 7 + 5).round
    end

    def points_to_px(points)
      (points * 4 / 3.0).round
    end

    # The cell format (cellXfs index) as a style the viewer draws, numbered in the order first met (only those used).
    def style_index(xf)
      @layout_style_of ||= {}
      return @layout_style_of[xf] if @layout_style_of.key?(xf)

      style = cell_style(xf)
      @layout_styles ||= []
      @layout_number ||= {}
      @layout_style_of[xf] = style && (@layout_number[style] ||= (@layout_styles << style).size - 1)
    end

    # { b:, i:, u:, size: (pt), color:, h:, v:, wrap:, fill:, border: { l:, r:, t:, b: } as [px, css style] }, only the
    # parts set; nil when nothing differs from a plain cell.
    def cell_style(xf_index)
      xf = style_nodes("cellXfs/xf")[xf_index] or return nil
      style = {}
      if (font = style_nodes("fonts/font")[xf["fontId"].to_i])
        style[:b] = true if child(font, "b") && child(font, "b")["val"] != "0"
        style[:i] = true if child(font, "i") && child(font, "i")["val"] != "0"
        style[:u] = true if child(font, "u")
        style[:size] = child(font, "sz")["val"].to_f if child(font, "sz")
        style[:color] = rgb(child(font, "color"))
      end
      if (align = child(xf, "alignment"))
        style[:h] = align["horizontal"] if %w[left center right centerContinuous justify].include?(align["horizontal"])
        style[:v] = align["vertical"] if %w[top center].include?(align["vertical"])
        style[:wrap] = true if align["wrapText"] == "1"
      end
      fill = style_nodes("fills/fill")[xf["fillId"].to_i]&.then { |f| child(f, "patternFill") }
      style[:fill] = rgb(child(fill, "fgColor")) if fill && fill["patternType"] == "solid"
      if (border = style_nodes("borders/border")[xf["borderId"].to_i])
        sides = { l: "left", r: "right", t: "top", b: "bottom" }.filter_map do |key, side|
          kind = child(border, side)&.[]("style")
          [ key, [ BORDER_WIDTHS.fetch(kind, 1), kind.to_s.downcase.include?("dash") ? "dashed" : kind == "dotted" || kind == "hair" ? "dotted" : kind == "double" ? "double" : "solid" ] ] if kind
        end
        style[:border] = sides.to_h if sides.any?
      end
      style.compact!
      style.except(:size).empty? && style[:size].to_f == default_font_size ? nil : style
    end

    # "#RRGGBB" of a color given as rgb (ARGB); theme and indexed colors are left out (the default: black text, no fill).
    def rgb(color)
      argb = color&.[]("rgb").to_s
      argb.size == 8 && argb[0, 2] != "00" ? "##{argb[2, 6]}" : nil
    end

    def default_font_size
      @default_font_size ||= style_sheet.at_xpath("/styleSheet/fonts/font/sz")&.[]("val").to_f
    end

    # A node's first child element called `name` (faster than an XPath per cell format).
    def child(node, name)
      node.element_children.find { |c| c.name == name }
    end

    # The style sheet's nodes at `path` (e.g. "fonts/font"), looked up once.
    def style_nodes(path)
      (@style_nodes ||= {})[path] ||= style_sheet.xpath("/styleSheet/#{path}").to_a
    end

    # A number as the cell's format shows it, for the formats with a fixed number of decimals and / or thousands
    # separators ("0.00", "#,##0", "#,##0.00"); others without float noise.
    def formatted(value, xf_index)
      code = (@number_codes ||= {})[xf_index] ||= begin
        id = style_nodes("cellXfs/xf")[xf_index]&.[]("numFmtId").to_i
        formats = @custom_formats ||= style_nodes("numFmts/numFmt").to_h { |f| [ f["numFmtId"].to_i, f["formatCode"] ] }
        (formats[id] || Roo::Excelx::Format::STANDARD_FORMATS[id]).to_s
      end
      text = code.split(";").first.to_s.gsub(/"[^"]*"|\[[^\]]*\]|\\.|[_*]./, "")
      unless text.match?(/\A[#,0.\s]*0[#,0.\s]*\z/) && (text.include?(".") || text.include?(","))
        shown = value.to_f.round(6) # General: Excel shows 84133030.00000001 as 84133030
        return shown == shown.to_i ? shown.to_i : shown
      end

      decimals = text[/\.(0+)/, 1].to_s.size
      number = format("%.#{decimals}f", value)
      text.include?(",") ? number.sub(/\A(-?\d+)/) { |whole| whole.reverse.scan(/\d{1,3}/).join(",").reverse } : number
    end

    def style_sheet
      @style_sheet ||= @zip.find_entry("xl/styles.xml") ? xml("xl/styles.xml") : Nokogiri::XML("<styleSheet/>")
    end

    # "AB12" => 27
    def column_index(reference)
      (@columns ||= {})[reference[/\A[A-Z]+/]] ||= reference[/\A[A-Z]+/].each_byte.reduce(0) { |n, c| n * 26 + c - 64 } - 1
    end

    def value_of(cell)
      return cell.xpath("is//t").map(&:text).join.presence if cell["t"] == "inlineStr"

      raw = cell.element_children.find { |child| child.name == "v" }&.text
      return if raw.blank?

      case cell["t"]
      when "s" then shared_strings[raw.to_i].presence
      when "b" then raw == "1" ? "TRUE" : "FALSE"
      when "str", "e" then raw
      else (type = date_style(cell["s"].to_i)) ? date_text(raw.to_f, type) : number(raw)
      end
    end

    def number(raw)
      value = raw.to_f.round(8) # Excel stores 2103.7 as 2103.6999999999998
      value == value.to_i ? value.to_i : value
    end

    # Excel's day number (1 = 1 Jan 1900; a fraction is the time of day), with the time only when the cell shows it.
    def date_text(number, type)
      time = Time.utc(1899, 12, 30) + (number * 86_400).round
      return time.strftime("%H:%M") if number < 1

      time.strftime(type == :date || number % 1 == 0 ? "%d %b %Y" : "%d %b %Y %H:%M")
    end

    def shared_strings
      @shared_strings ||= @zip.find_entry("xl/sharedStrings.xml") ? xml("xl/sharedStrings.xml").xpath("/sst/si").map { |si| si.xpath("t|r/t").map(&:text).join } : []
    end

    # How a cell style shows its number: one of DATE_TYPES, nil for a plain number.
    def date_style(style)
      @date_styles ||= begin
        styles = style_sheet
        formats = Roo::Excelx::Format::STANDARD_FORMATS.merge(styles.xpath("//numFmts/numFmt").to_h { |f| [ f["numFmtId"].to_i, f["formatCode"] ] })
        styles.xpath("/styleSheet/cellXfs/xf").map do |xf|
          type = Roo::Excelx::Format.to_type(formats[xf["numFmtId"].to_i].to_s)
          type if DATE_TYPES.include?(type)
        end
      end
      @date_styles[style]
    end
  end
end
