require "zip"

module Rfqs
  # "RFQ <number> Working Sheet.xlsx" (SOP Part D): one row per part with the SOP's columns — Deere PN, SASH PN,
  # Description, Image (the Deere shop photo, in the cell), Deere Shop Link (a link), EAU, Value (EAU × online price), MOQ,
  # Price, Tooling Cost (blank unless SASH filled them in) — then the columns added since (HEADERS). When the price did
  # not come from shop.deere.com, Value has a cell comment saying where it came from; a price in another currency keeps
  # its currency (shown in the cell). Under the parts: the RFQ's total Value (one row per currency, USD never added to
  # another currency) and when the online prices were last looked up on the Deere shop.
  #
  # Internal only: the one file where the Deere PN and the SASH PN sit side by side (never for a supplier).
  #
  # Written as a plain .xlsx (rubyzip, as ExcelExport::XlsxWriter) with a drawing for the images and Excel's legacy
  # comment parts for the notes.
  #
  #   Rfqs::WorkingSheetExport.call(rfq)   # => binary String
  class WorkingSheetExport
    # After the SOP's columns: the supplier's price and our current invoice rate with where it came from (client feedback
    # 25 Dec 2026, points 2a and 5), our last quote of the exact same Deere PN on another RFQ (point 12,
    # Rfqs::LastQuotes), then the weight with its source (the source a link to the page; point 1) and the comment (2e).
    HEADERS = [ "Deere PN", "SASH PN", "Description", "Image", "Deere Shop Link", "EAU", "Value", "MOQ", "Price", "Tooling Cost",
                "Supplier Price", "Our Invoice Rate", "Invoice Rate From",
                "Last Quoted Price", "Last Quoted Date", "Last Quoted RFQ", "Last Quoted Supplier",
                "Weight", "Weight Unit", "Weight Source", "Comments" ].freeze
    WIDTHS = [ 16, 16, 34, 12, 30, 10, 14, 10, 12, 14, 14, 14, 30, 16, 14, 14, 24, 10, 8, 22, 40 ].freeze
    IMAGE_PX = 60
    EMU_PER_PX = 9525
    ROW_HEIGHT_PT = 50

    def self.call(rfq)
      new(rfq).call
    end

    def initialize(rfq)
      @rfq = rfq
      @lines = rfq.lines.listed.includes(:price_entered_by, shop_image_attachment: :blob).order(:quote_number).to_a
      @sash_prices = Rfqs::SashPrice.call(@lines.map(&:part_number), entity: rfq.entity) # Price not typed in: invoices / Products
      @invoice_rates = Rfqs::SashPrice.invoice_rates(@lines.map(&:part_number), entity: rfq.entity)
      @last_quotes = Rfqs::LastQuotes.call(@lines)
      @currencies = (@lines.filter_map(&:price_currency) + @lines.filter_map(&:supplier_price_currency) + @last_quotes.values.pluck(:currency) - [ "USD" ]).uniq
    end

    def call
      parts = files
      Zip::OutputStream.write_buffer do |zip|
        parts.each do |path, content|
          zip.put_next_entry(path)
          zip.write(content)
        end
      end.string
    end

    private

    def files
      @images = []
      @comments = []
      @links = []
      sheet = sheet_xml
      parts = {
        "[Content_Types].xml" => content_types, "_rels/.rels" => root_rels, "xl/workbook.xml" => workbook,
        "xl/_rels/workbook.xml.rels" => workbook_rels, "xl/styles.xml" => styles, "xl/worksheets/sheet1.xml" => sheet,
        "xl/worksheets/_rels/sheet1.xml.rels" => sheet_rels
      }
      if @images.any?
        parts["xl/drawings/drawing1.xml"] = drawing
        parts["xl/drawings/_rels/drawing1.xml.rels"] = drawing_rels
        @images.each_with_index { |img, i| parts["xl/media/image#{i + 1}.jpeg"] = img[:data] }
      end
      if @comments.any?
        parts["xl/comments1.xml"] = comments
        parts["xl/drawings/vmlDrawing1.vml"] = vml
      end
      parts
    end

    def sheet_xml
      rows = [ row_xml(1, HEADERS.map { |h| text_cell(h, 1) }) ]
      @lines.each_with_index do |line, i|
        r = i + 2
        image = shop_photo(line)
        @images << { row: r - 1, col: 3, data: image } if image
        @links << { ref: "E#{r}", url: line.shop_url } if line.shop_url.present?
        value_style = line.price_currency.present? && line.price_currency != "USD" ? 6 + @currencies.index(line.price_currency) : 3
        @comments << { ref: "G#{r}", row: r - 1, col: 6, text: price_note(line) } if line.online_price && (line.price_source != "deere_shop" || line.price_entered_by_id)
        fallback = line.sash_price ? nil : @sash_prices[line.part_number]
        @comments << { ref: "I#{r}", row: r - 1, col: 8, text: fallback_note(fallback) } if fallback
        cells = [
          text_cell(line.part_number, 2), text_cell(line.sash_pn, 2), text_cell(line.description, 2), text_cell(nil, 2),
          text_cell(line.shop_url, 4), number_cell(line.eau, 5), number_cell(line.value, value_style),
          number_cell(line.sash_moq, 5), number_cell(line.sash_price || @sash_prices.dig(line.part_number, :price), 3), number_cell(line.sash_tooling_cost, 3),
          number_cell(line.supplier_price, currency_style(line.supplier_price_currency)), *invoice_rate_cells(@invoice_rates[line.part_number]),
          *last_quote_cells(@last_quotes[line.id]), *weight_cells(line, r), text_cell(line.internal_comment, 2)
        ]
        rows << row_xml(r, cells, height: image ? ROW_HEIGHT_PT : nil)
      end
      rows.concat(total_rows(@lines.size + 3))
      cols = WIDTHS.each_with_index.map { |w, i| %(<col min="#{i + 1}" max="#{i + 1}" width="#{w}" customWidth="1"/>) }.join
      links = @links.each_with_index.map { |l, i| %(<hyperlink ref="#{l[:ref]}" r:id="rIdL#{i + 1}"/>) }.join
      <<~XML
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheetPr><pageSetUpPr fitToPage="1"/></sheetPr>
          <sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>
          <sheetFormatPr defaultRowHeight="15"/>
          <cols>#{cols}</cols>
          <sheetData>#{rows.join}</sheetData>
          #{"<hyperlinks>#{links}</hyperlinks>" if @links.any?}
          <pageMargins left="0.5" right="0.5" top="0.75" bottom="0.75" header="0.3" footer="0.3"/>
          <pageSetup orientation="landscape" fitToWidth="1" fitToHeight="0"/>
          #{'<drawing r:id="rIdD"/>' if @images.any?}
          #{'<legacyDrawing r:id="rIdV"/>' if @comments.any?}
        </worksheet>
      XML
    end

    # Below the parts, a row apart: "Total value" per currency (Value is in the price's currency) and the last price lookup.
    def total_rows(first)
      totals = @lines.select(&:value).group_by { |l| l.price_currency.presence || "USD" }.transform_values { |ls| ls.sum(&:value).round(2) }
      rows = totals.sort_by { |currency, _| currency == "USD" ? "" : currency }.each_with_index.map do |(currency, total), i|
        style = currency == "USD" ? 3 : 6 + @currencies.index(currency)
        row_xml(first + i, [ text_cell(i.zero? ? "Total value (EAU × online price)" : nil, 1), *Array.new(5) { text_cell(nil, 0) }, number_cell(total, style) ])
      end
      looked_up = @lines.filter_map(&:price_looked_up_at).max
      note = looked_up ? "Online prices last looked up #{looked_up.in_time_zone.strftime('%-d %b %Y %H:%M')} IST" : "Online prices not looked up on the Deere shop yet"
      rows << row_xml(first + rows.size, [ text_cell(note, 0) ])
    end

    # Last quoted price (in its currency), date, RFQ no. and supplier; blank when the part was not quoted before.
    def last_quote_cells(quote)
      return Array.new(4) { text_cell(nil, 2) } unless quote

      style = quote[:currency] == "USD" ? 3 : 6 + @currencies.index(quote[:currency])
      [ number_cell(quote[:price], style), text_cell(quote[:date].in_time_zone.strftime("%-d %b %Y"), 2), text_cell(quote[:rfq_number], 2),
        text_cell(quote[:vendor_name], 2) ]
    end

    # Our latest invoice rate of the part and where it came from: "John Deere (DTP), invoice EX/26-27/012 of 12 Dec 2026".
    def invoice_rate_cells(rate)
      return Array.new(2) { text_cell(nil, 2) } unless rate

      from = [ rate[:customer], "invoice #{rate[:invoice]}#{" of #{rate[:invoice_date].strftime('%-d %b %Y')}" if rate[:invoice_date]}" ].compact.join(", ")
      [ number_cell(rate[:price], 3), text_cell(from, 2) ]
    end

    # Weight, its unit and its source (a link to the page it was read from, when there is one).
    def weight_cells(line, row)
      @links << { ref: "#{column(HEADERS.index('Weight Source'))}#{row}", url: line.weight_url } if line.weight && line.weight_url.present?
      [ number_cell(line.weight, 0), text_cell(line.weight && line.weight_unit, 2), text_cell(line.weight && line.weight_source, line.weight_url.present? ? 4 : 2) ]
    end

    # A price's number style: USD with 2 decimals, another currency with its code (blank currency: USD).
    def currency_style(currency)
      currency.present? && currency != "USD" ? 6 + @currencies.index(currency) : 3
    end

    # A Price not typed in (Rfqs::SashPrice): where it came from, so nobody takes it for a quoted price.
    def fallback_note(found)
      from = if found[:source] == "invoice"
               "#{found[:kind] == 'india' ? 'SASH India' : 'SASH Inc'} invoice #{found[:invoice]} of #{found[:invoice_date]&.strftime('%-d %b %Y')}"
      else
               "Products (Customer Price per 100 pcs ÷ 100)"
      end
      "Not typed in: price from #{from}. Type the quoted Price to replace it."
    end

    # The part's Deere shop photo, or nil when it is missing from storage (the sheet is still made, without it).
    def shop_photo(line)
      line.shop_image.attached? ? line.shop_image.download : nil
    rescue ActiveStorage::FileNotFoundError
      nil
    end

    def price_note(line)
      source = RfqLine::PRICE_SOURCES[line.price_source] || "entered by hand (source not given)"
      price = "#{line.online_price.to_s('F')} #{line.price_currency.presence || 'USD'}"
      # A price a person typed says so (client feedback 25 Dec 2026, point 4), so nobody takes it for one the portal fetched.
      typed = line.price_entered_by_id && "Typed in by #{line.price_entered_by&.name || 'a user'}#{line.price_entered_at&.in_time_zone&.strftime(' on %-d %b %Y %H:%M IST')}."
      [ "Online price #{price} from #{source}.", line.price_note.presence, typed ].compact.join(" ")
    end

    def row_xml(number, cells, height: nil)
      refs = cells.each_with_index.map { |c, i| c.sub("<c ", %(<c r="#{column(i)}#{number}" )) }
      %(<row r="#{number}"#{%( ht="#{height}" customHeight="1") if height}>#{refs.join}</row>)
    end

    def text_cell(value, style)
      return %(<c s="#{style}"/>) if value.nil? || value.to_s.empty?

      %(<c s="#{style}" t="inlineStr"><is><t xml:space="preserve">#{xml(value)}</t></is></c>)
    end

    def number_cell(value, style)
      return %(<c s="#{style}"/>) if value.nil?

      %(<c s="#{style}"><v>#{value.to_d.to_s('F')}</v></c>)
    end

    def column(index)
      ("A".ord + index).chr
    end

    def xml(value)
      value.to_s.encode(xml: :text).gsub(/[^\u0009\u000A\u000D -퟿-�]/, "")
    end

    # Styles: 0 plain, 1 bold header, 2 wrapped text (top), 3 number 2 decimals, 4 link text, 5 whole number, 6+ number
    # with a currency (one per currency other than USD).
    def styles
      fmts = @currencies.each_with_index.map { |c, i| %(<numFmt numFmtId="#{164 + i}" formatCode="#,##0.00\\ &quot;#{c}&quot;"/>) }
      currency_xfs = @currencies.each_index.map { |i| %(<xf numFmtId="#{164 + i}" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"><alignment vertical="top"/></xf>) }
      <<~XML
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          #{"<numFmts count=\"#{fmts.size}\">#{fmts.join}</numFmts>" if fmts.any?}
          <fonts count="3"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font>
            <font><u/><sz val="11"/><color rgb="FF0563C1"/><name val="Calibri"/></font></fonts>
          <fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill>
            <fill><patternFill patternType="solid"><fgColor rgb="FFE7EEF7"/><bgColor indexed="64"/></patternFill></fill></fills>
          <borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>
          <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
          <cellXfs count="#{6 + @currencies.size}">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
            <xf numFmtId="0" fontId="1" fillId="2" borderId="0" applyFont="1" applyFill="1"/>
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>
            <xf numFmtId="4" fontId="0" fillId="0" borderId="0" applyNumberFormat="1" applyAlignment="1"><alignment vertical="top"/></xf>
            <xf numFmtId="0" fontId="2" fillId="0" borderId="0" applyFont="1" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>
            <xf numFmtId="3" fontId="0" fillId="0" borderId="0" applyNumberFormat="1" applyAlignment="1"><alignment vertical="top"/></xf>
            #{currency_xfs.join}
          </cellXfs>
        </styleSheet>
      XML
    end

    def drawing
      anchors = @images.each_with_index.map do |img, i|
        size = IMAGE_PX * EMU_PER_PX
        <<~XML
          <xdr:oneCellAnchor>
            <xdr:from><xdr:col>#{img[:col]}</xdr:col><xdr:colOff>38100</xdr:colOff><xdr:row>#{img[:row]}</xdr:row><xdr:rowOff>19050</xdr:rowOff></xdr:from>
            <xdr:ext cx="#{size}" cy="#{size}"/>
            <xdr:pic>
              <xdr:nvPicPr><xdr:cNvPr id="#{i + 2}" name="Image #{i + 1}"/><xdr:cNvPicPr><a:picLocks noChangeAspect="1"/></xdr:cNvPicPr></xdr:nvPicPr>
              <xdr:blipFill><a:blip r:embed="rIdI#{i + 1}"/><a:stretch><a:fillRect/></a:stretch></xdr:blipFill>
              <xdr:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="#{size}" cy="#{size}"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></xdr:spPr>
            </xdr:pic>
            <xdr:clientData/>
          </xdr:oneCellAnchor>
        XML
      end
      <<~XML
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <xdr:wsDr xmlns:xdr="http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">#{anchors.join}</xdr:wsDr>
      XML
    end

    def drawing_rels
      rels = @images.each_index.map do |i|
        %(<Relationship Id="rIdI#{i + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="../media/image#{i + 1}.jpeg"/>)
      end
      relationships(rels)
    end

    def comments
      list = @comments.map do |c|
        %(<comment ref="#{c[:ref]}" authorId="0"><text><r><t xml:space="preserve">#{xml(c[:text])}</t></r></text></comment>)
      end
      <<~XML
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <comments xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><authors><author>SASH</author></authors><commentList>#{list.join}</commentList></comments>
      XML
    end

    # Excel draws comments with these legacy shapes (one per comment, hidden until the cell is pointed at).
    def vml
      shapes = @comments.each_with_index.map do |c, i|
        <<~XML
          <v:shape id="_x0000_s#{1025 + i}" type="#_x0000_t202" style="position:absolute;margin-left:80pt;margin-top:2pt;width:200pt;height:60pt;z-index:#{i + 1};visibility:hidden" fillcolor="#ffffe1" o:insetmode="auto">
            <v:fill color2="#ffffe1"/><v:shadow on="t" color="black" obscured="t"/><v:path o:connecttype="none"/>
            <v:textbox style="mso-direction-alt:auto"><div style="text-align:left"/></v:textbox>
            <x:ClientData ObjectType="Note"><x:MoveWithCells/><x:SizeWithCells/><x:AutoFill>False</x:AutoFill><x:Row>#{c[:row]}</x:Row><x:Column>#{c[:col]}</x:Column></x:ClientData>
          </v:shape>
        XML
      end
      <<~XML
        <xml xmlns:v="urn:schemas-microsoft-com:vml" xmlns:o="urn:schemas-microsoft-com:office:office" xmlns:x="urn:schemas-microsoft-com:office:excel">
          <o:shapelayout v:ext="edit"><o:idmap v:ext="edit" data="1"/></o:shapelayout>
          <v:shapetype id="_x0000_t202" coordsize="21600,21600" o:spt="202" path="m,l,21600r21600,l21600,xe"><v:stroke joinstyle="miter"/><v:path gradientshapeok="t" o:connecttype="rect"/></v:shapetype>
          #{shapes.join}
        </xml>
      XML
    end

    def sheet_rels
      rels = []
      rels << %(<Relationship Id="rIdD" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/drawing" Target="../drawings/drawing1.xml"/>) if @images.any?
      if @comments.any?
        rels << %(<Relationship Id="rIdV" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/vmlDrawing" Target="../drawings/vmlDrawing1.vml"/>)
        rels << %(<Relationship Id="rIdC" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/comments" Target="../comments1.xml"/>)
      end
      @links.each_with_index do |l, i|
        rels << %(<Relationship Id="rIdL#{i + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="#{xml(l[:url])}" TargetMode="External"/>)
      end
      relationships(rels)
    end

    def content_types
      overrides = [
        %(<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>),
        %(<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>),
        %(<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>)
      ]
      overrides << %(<Override PartName="/xl/drawings/drawing1.xml" ContentType="application/vnd.openxmlformats-officedocument.drawing+xml"/>) if @images.any?
      overrides << %(<Override PartName="/xl/comments1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.comments+xml"/>) if @comments.any?
      <<~XML
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Default Extension="jpeg" ContentType="image/jpeg"/>
          <Default Extension="vml" ContentType="application/vnd.openxmlformats-officedocument.vmlDrawing"/>
          #{overrides.join}
        </Types>
      XML
    end

    def root_rels
      relationships([ %(<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>) ])
    end

    def workbook
      <<~XML
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheets><sheet name="#{xml("RFQ #{@rfq.rfq_number}".first(31))}" sheetId="1" r:id="rId1"/></sheets>
        </workbook>
      XML
    end

    def workbook_rels
      relationships([
        %(<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>),
        %(<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>)
      ])
    end

    def relationships(rels)
      <<~XML
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">#{rels.join}</Relationships>
      XML
    end
  end
end
