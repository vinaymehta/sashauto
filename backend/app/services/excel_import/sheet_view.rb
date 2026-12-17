module ExcelImport
  # The first worksheet of an order file as it is (every column and row, values as text or numbers), for the in-app
  # Excel viewer. Rows keep their Excel row number; blank rows are left out. The sheet's XML is read directly: Roo's row
  # reader (WorkbookReader) takes several seconds for a whole file, too long to wait for after a click.
  #
  #   ExcelImport::SheetView.new(path).call
  #   # => { sheet_name: "Supplier Requirements", header_row: 1, rows: [ [ 1, [ "Type", ... ] ], [ 2, [ "Firm", ... ] ] ] }
  class SheetView < WorkbookReader
    HEADERS = [ "po number", "part number" ].freeze
    DATE_TYPES = %i[date datetime time].freeze

    def call
      check_archive!
      Zip::File.open(@path) do |zip|
        @zip = zip
        sheet = xml("xl/workbook.xml").at_xpath("//sheets/sheet") or raise InvalidWorkbook.new("no_worksheet", "The workbook contains no worksheets.")
        target = xml("xl/_rels/workbook.xml.rels").at_xpath("//Relationship[@Id='#{sheet['id']}']")["Target"]
        rows = read_rows(xml(target.start_with?("/") ? target.delete_prefix("/") : "xl/#{target}"))
        header = rows.first(HEADER_SEARCH_ROWS).find { |_, values| (HEADERS - values.map { |v| canonical(v) }).empty? }
        { sheet_name: sheet["name"], header_row: header&.first, rows: rows }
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
        styles = xml("xl/styles.xml")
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
