require "zip"

module Rfqs
  # "JDSN RFQ Master Working.xlsx" (SOP Part C, the tracker): one row per open RFQ of both entities' dumps, tagged by
  # Entity, with exactly the SOP's columns — Entity, RFQ No., Part Category, Due Date, Quote Submitted (Y/N) — sorted by
  # Entity (SASH India, then SASH Inc) and Due Date. As the SOP asks, new RFQs and changed due dates of the latest dump
  # are highlighted (the same flags as the RFQs page): a new RFQ's row is filled green, a changed Due Date cell amber.
  # A second sheet "Legend" says what the colours mean.
  #
  # Written as a plain .xlsx with rubyzip, as Rfqs::WorkingSheetExport.
  #
  #   Rfqs::MasterWorkingExport.call                       # => binary String (every open RFQ)
  #   Rfqs::MasterWorkingExport.call(rfqs, latest_ids: [...])
  class MasterWorkingExport
    FILENAME = "JDSN RFQ Master Working.xlsx".freeze
    HEADERS = [ "Entity", "RFQ No.", "Part Category", "Due Date", "Quote Submitted" ].freeze
    WIDTHS = [ 24, 16, 28, 14, 16 ].freeze
    NEW_FILL = "FFE2F0D9".freeze
    CHANGED_FILL = "FFFFE699".freeze
    EXCEL_EPOCH = Date.new(1899, 12, 30)

    # Styles (cellXfs): 0 plain, 1 bold header, 2 text, 3 date, 4 text on a new row, 5 date on a new row, 6 changed due
    # date, 7 bold.
    S_HEADER, S_TEXT, S_DATE, S_NEW_TEXT, S_NEW_DATE, S_CHANGED, S_BOLD = 1, 2, 3, 4, 5, 6, 7

    def self.call(rfqs = Rfq.open, latest_ids: RfqDump.latest_by_entity.values.map(&:id))
      new(rfqs, latest_ids).call
    end

    def initialize(rfqs, latest_ids)
      order = Rfq::ENTITY_KEYS
      @rfqs = rfqs.to_a.sort_by { |r| [ order.index(r.entity) || order.size, r.due_date ? 0 : 1, r.due_date || Date.new, r.rfq_number.to_s ] }
      @latest_ids = latest_ids
    end

    def call
      parts = {
        "[Content_Types].xml" => content_types, "_rels/.rels" => root_rels, "xl/workbook.xml" => workbook,
        "xl/_rels/workbook.xml.rels" => workbook_rels, "xl/styles.xml" => styles,
        "xl/worksheets/sheet1.xml" => rfq_sheet, "xl/worksheets/sheet2.xml" => legend_sheet
      }
      Zip::OutputStream.write_buffer do |zip|
        parts.each do |path, content|
          zip.put_next_entry(path)
          zip.write(content)
        end
      end.string
    end

    private

    def rfq_sheet
      rows = [ row_xml(1, HEADERS.map { |h| text_cell(h, S_HEADER) }) ]
      @rfqs.each_with_index do |rfq, i|
        fresh = rfq.open && @latest_ids.include?(rfq.new_in_dump_id)
        moved = rfq.open && @latest_ids.include?(rfq.due_changed_in_dump_id)
        text = fresh ? S_NEW_TEXT : S_TEXT
        date = moved ? S_CHANGED : (fresh ? S_NEW_DATE : S_DATE)
        rows << row_xml(i + 2, [
          text_cell(Rfq.entity_label(rfq.entity), text), text_cell(rfq.rfq_number, text), text_cell(rfq.part_category, text),
          date_cell(rfq.due_date, date), text_cell(rfq.quote_submitted ? "Y" : "N", text)
        ])
      end
      last = "E#{@rfqs.size + 1}"
      sheet_xml(rows, widths: WIDTHS, frozen: true, filter: "A1:#{last}")
    end

    def legend_sheet
      rows = [
        row_xml(1, [ text_cell("Colour", S_HEADER), text_cell("Meaning", S_HEADER) ]),
        row_xml(2, [ text_cell("New RFQ", S_NEW_TEXT), text_cell("The whole row: JDSN listed this RFQ for the first time (or again) in the latest RFQ dump of its entity.", S_TEXT) ]),
        row_xml(3, [ text_cell("Due date changed", S_CHANGED), text_cell("The Due Date cell: the Quote Due Date moved in the latest RFQ dump of its entity.", S_TEXT) ]),
        row_xml(5, [ text_cell("Rows", S_BOLD), text_cell("Every open RFQ of SASH India and SASH Autotech Inc (US), sorted by Entity, then Due Date.", S_TEXT) ]),
        row_xml(6, [ text_cell("Written", S_BOLD), text_cell(Time.current.strftime("%Y-%m-%d %H:%M"), S_TEXT) ])
      ]
      sheet_xml(rows, widths: [ 20, 90 ])
    end

    def sheet_xml(rows, widths:, frozen: false, filter: nil)
      cols = widths.each_with_index.map { |w, i| %(<col min="#{i + 1}" max="#{i + 1}" width="#{w}" customWidth="1"/>) }.join
      pane = frozen ? %(<pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/>) : ""
      <<~XML
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheetViews><sheetView workbookViewId="0">#{pane}</sheetView></sheetViews>
          <sheetFormatPr defaultRowHeight="15"/>
          <cols>#{cols}</cols>
          <sheetData>#{rows.join}</sheetData>
          #{%(<autoFilter ref="#{filter}"/>) if filter}
          <pageMargins left="0.5" right="0.5" top="0.75" bottom="0.75" header="0.3" footer="0.3"/>
        </worksheet>
      XML
    end

    def row_xml(number, cells)
      refs = cells.each_with_index.map { |c, i| c.sub("<c ", %(<c r="#{("A".ord + i).chr}#{number}" )) }
      %(<row r="#{number}">#{refs.join}</row>)
    end

    def text_cell(value, style)
      return %(<c s="#{style}"/>) if value.nil? || value.to_s.empty?

      %(<c s="#{style}" t="inlineStr"><is><t xml:space="preserve">#{xml(value)}</t></is></c>)
    end

    def date_cell(date, style)
      return %(<c s="#{style}"/>) if date.nil?

      %(<c s="#{style}"><v>#{(date - EXCEL_EPOCH).to_i}</v></c>)
    end

    def xml(value)
      value.to_s.encode(xml: :text).gsub(/[^\u0009\u000A\u000D -퟿-�]/, "")
    end

    def styles
      <<~XML
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <numFmts count="1"><numFmt numFmtId="164" formatCode="dd-mmm-yyyy"/></numFmts>
          <fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts>
          <fills count="5"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill>
            <fill><patternFill patternType="solid"><fgColor rgb="FFE7EEF7"/><bgColor indexed="64"/></patternFill></fill>
            <fill><patternFill patternType="solid"><fgColor rgb="#{NEW_FILL}"/><bgColor indexed="64"/></patternFill></fill>
            <fill><patternFill patternType="solid"><fgColor rgb="#{CHANGED_FILL}"/><bgColor indexed="64"/></patternFill></fill></fills>
          <borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>
          <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
          <cellXfs count="8">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
            <xf numFmtId="0" fontId="1" fillId="2" borderId="0" applyFont="1" applyFill="1"/>
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>
            <xf numFmtId="164" fontId="0" fillId="0" borderId="0" applyNumberFormat="1" applyAlignment="1"><alignment vertical="top"/></xf>
            <xf numFmtId="0" fontId="0" fillId="3" borderId="0" applyFill="1" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>
            <xf numFmtId="164" fontId="0" fillId="3" borderId="0" applyNumberFormat="1" applyFill="1" applyAlignment="1"><alignment vertical="top"/></xf>
            <xf numFmtId="164" fontId="0" fillId="4" borderId="0" applyNumberFormat="1" applyFill="1" applyAlignment="1"><alignment vertical="top"/></xf>
            <xf numFmtId="0" fontId="1" fillId="0" borderId="0" applyFont="1"/>
          </cellXfs>
        </styleSheet>
      XML
    end

    def content_types
      <<~XML
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
          <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
          <Override PartName="/xl/worksheets/sheet2.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
          <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
        </Types>
      XML
    end

    def root_rels
      relationships([ %(<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>) ])
    end

    # The auto filter needs its defined name for Excel to keep it.
    def workbook
      <<~XML
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheets><sheet name="RFQs" sheetId="1" r:id="rId1"/><sheet name="Legend" sheetId="2" r:id="rId2"/></sheets>
          <definedNames><definedName name="_xlnm._FilterDatabase" localSheetId="0" hidden="1">RFQs!$A$1:$E$#{@rfqs.size + 1}</definedName></definedNames>
        </workbook>
      XML
    end

    def workbook_rels
      relationships([
        %(<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>),
        %(<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet2.xml"/>),
        %(<Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>)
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
