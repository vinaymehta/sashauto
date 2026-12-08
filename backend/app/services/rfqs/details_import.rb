require "roo"

module Rfqs
  # Saves what JdsnRfqPortal#fetch_rfq read from one RFQ in JDSN (SOP Part B): the Quote Line Items file, one RfqLine per
  # Quote # (values from the file, else from the pop-up), every file under Attached Files as an RfqDrawing (a file
  # downloaded again is replaced only when it changed), each line's drawing status ("found" / "none"), and the outcome
  # of the "no drawing" comments that were posted. Lines JDSN no longer lists are kept but marked not listed.
  #
  #   Rfqs::DetailsImport.call(rfq, details)
  class DetailsImport
    HEADER_SEARCH_ROWS = 20
    # Canonical header of the Quote Line Items file => field (the first that matches wins).
    COLUMNS = {
      quote_number: %w[quote quoteno quotenumber],
      part_number: %w[part partno partnumber],
      revision: %w[rev revision],
      description: %w[partdesc partdescription description],
      unit: %w[unit],
      eau: %w[eau estimatedannualusage],
      usage: %w[usage]
    }.freeze

    def self.call(rfq, details)
      new(rfq, details).call
    end

    def initialize(rfq, details)
      @rfq = rfq
      @details = details
      @errors = []
    end

    def call
      file_rows = read_line_items
      seen = []
      RfqLine.transaction do
        @details[:lines].each do |data|
          seen << data[:quote_number]
          save_line(data, file_rows)
        end
        @rfq.lines.where.not(quote_number: seen).update_all(listed: false, updated_at: Time.current)
        @errors << "Quote Line Items: #{@details[:line_items_error]}" if @details[:line_items_error]
        @rfq.update!(details_synced_at: Time.current, details_error: @errors.presence&.join("\n")&.first(2000))
        if @details[:line_items_path] && File.exist?(@details[:line_items_path])
          @rfq.line_items_file.attach(io: File.open(@details[:line_items_path], "rb"), filename: File.basename(@details[:line_items_path]))
        end
      end
      ZipDrawings.call(@rfq) # a part whose PDF is in another line's zip has a drawing
      # SOP Part B step 6, automatic (SASH's decision: no confirmation step): every part still without a drawing gets the
      # "no drawing" comment queued; the same RFQ sync posts it (RfqSyncJob#post_comments). JDSN is checked again when
      # posting: a drawing that came meanwhile or a comment already there means nothing is posted.
      @rfq.lines.listed.where(drawing_status: "none", comment_status: nil)
          .update_all(comment_status: "queued", comment_requested_at: Time.current, comment_requested_by_id: nil, updated_at: Time.current)
      SashNumbers.call(@rfq.lines.listed.to_a)
      AuditLog.record("rfq.details_synced", subject: @rfq, rfq_number: @rfq.rfq_number, lines: seen.size,
                                            without_drawing: @rfq.lines.without_drawing.count, errors: @errors.size)
      @rfq
    end

    private

    def save_line(data, file_rows)
      line = @rfq.lines.find_or_initialize_by(quote_number: data[:quote_number])
      fields = data[:fields] || {}
      from_popup = popup_values(fields)
      row = file_rows[data[:quote_number]] || file_rows[from_popup[:part_number]] || {}
      line.assign_attributes(
        part_number: row[:part_number].presence || from_popup[:part_number], revision: row[:revision].presence || from_popup[:revision],
        description: row[:description].presence || from_popup[:description], unit: row[:unit], usage: row[:usage],
        eau: number(row[:eau]) || number(from_popup[:eau]), moq: number(from_popup[:moq]), first_use_date: date(from_popup[:first_use_date]),
        buyer: from_popup[:buyer], request_purpose: from_popup[:request_purpose], parts_usage_type: from_popup[:parts_usage_type],
        line_data: row[:row_data] || line.line_data, popup_data: fields, listed: true, drawing_checked_at: Time.current,
        drawing_status: data[:attachments].any? ? "found" : "none"
      )
      apply_comment(line, data)
      line.save!
      data[:attachments].each { |a| save_drawing(line, a) }
    end

    # The comment the sync was asked to post on this line (RfqLine#comment_status "queued").
    def apply_comment(line, data)
      case data[:comment]
      when "posted", "already"
        line.assign_attributes(comment_status: "posted", comment_posted_at: Time.current, comment_error: nil)
      when "has_drawing" # a drawing came meanwhile: nothing to ask for
        line.assign_attributes(comment_status: nil, comment_error: nil)
      else
        if data[:comment_error]
          line.assign_attributes(comment_status: "failed", comment_error: data[:comment_error].first(500))
          @errors << "Quote #{line.quote_number}: comment not posted (#{data[:comment_error]})"
        end
      end
    end

    def save_drawing(line, attachment)
      if attachment[:error] || attachment[:path].blank? || !File.exist?(attachment[:path])
        @errors << "Quote #{line.quote_number}: #{attachment[:name]} not downloaded (#{attachment[:error] || 'no file'})"
        return
      end

      checksum = Digest::SHA256.file(attachment[:path]).hexdigest
      drawing = line.drawings.find_or_initialize_by(filename: attachment[:name].first(255))
      return if drawing.persisted? && drawing.checksum == checksum && drawing.file.attached?

      drawing.update!(byte_size: File.size(attachment[:path]), checksum: checksum, downloaded_at: Time.current)
      drawing.file.attach(io: File.open(attachment[:path], "rb"), filename: drawing.filename)
    end

    # The pop-up's fields (label => text) as the line's values. "Part Number, Rev, Description" holds all three
    # ("JXRE191816, A, HALFSHAFT OUTER SEAL").
    def popup_values(fields)
      find = ->(pattern) { fields.find { |label, _| label.match?(pattern) }&.last.presence }
      part, rev, desc = find.(/\Apart number/i).to_s.split(",", 3).map(&:strip)
      { part_number: part.presence&.upcase, revision: rev.presence, description: desc.presence,
        eau: find.(/estimated annual usage/i), moq: find.(/order \(release\) quantity|minimum order quantity/i),
        first_use_date: find.(/first use date/i), buyer: find.(/assigned buyer/i), request_purpose: find.(/request purpose/i),
        parts_usage_type: find.(/parts usage type/i) }
    end

    # The Quote Line Items file: { quote number or part number => values }; {} when it is missing or unreadable.
    def read_line_items
      path = @details[:line_items_path]
      return {} if path.blank? || !File.exist?(path)

      sheet = Roo::Spreadsheet.open(path, extension: File.extname(path).delete(".").presence || "xlsx").sheet(0)
      last = sheet.last_row.to_i
      header_row = (1..[ last, HEADER_SEARCH_ROWS ].min).find do |i|
        labels = sheet.row(i).map { |c| canonical(c) }
        (labels & COLUMNS[:quote_number]).any? || (labels & COLUMNS[:part_number]).any?
      end
      return note_unreadable("no Quote # or Part # column") unless header_row

      headers = sheet.row(header_row).map { |c| c.to_s.squish }
      labels = headers.map { |h| canonical(h) }
      index = COLUMNS.transform_values { |names| names.filter_map { |n| labels.index(n) }.first }
      ((header_row + 1)..last).each_with_object({}) do |n, rows|
        cells = sheet.row(n)
        value = ->(field) { index[field] && text(cells[index[field]]) }
        values = COLUMNS.keys.index_with { |f| value.(f) }
        next if values[:quote_number].nil? && values[:part_number].nil?

        values[:part_number] = values[:part_number]&.upcase
        values[:row_data] = headers.each_with_index.each_with_object({}) { |(h, i), acc| acc[h] = text(cells[i]) if h.present? && !cells[i].nil? }
        rows[values[:quote_number] || values[:part_number]] = values
        rows[values[:part_number]] ||= values if values[:part_number]
      end
    rescue Zip::Error, ArgumentError, IOError => e
      note_unreadable(e.class.name.demodulize)
    end

    def note_unreadable(why)
      @errors << "Quote Line Items file not read (#{why})"
      {}
    end

    def canonical(value)
      value.to_s.downcase.gsub(/[^a-z0-9]/, "")
    end

    def text(value)
      return nil if value.nil?
      return value.to_i.to_s if value.is_a?(Float) && value == value.to_i

      value.to_s.strip.presence
    end

    def number(value)
      return nil if value.blank?

      BigDecimal(value.to_s.delete(",").strip[/\A-?\d+(\.\d+)?/] || "x")
    rescue ArgumentError
      nil
    end

    def date(value)
      return nil if value.blank?

      %w[%d %b %Y %m/%d/%Y %Y-%m-%d %d-%b-%Y].each do |format|
        return Date.strptime(value.strip, format)
      rescue Date::Error
        next
      end
      nil
    end
  end
end
