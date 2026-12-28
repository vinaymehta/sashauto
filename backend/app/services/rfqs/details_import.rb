require "roo"

module Rfqs
  # Saves what JdsnRfqPortal#fetch_rfq read from one RFQ in JDSN (SOP Part B): the Quote Line Items file, one RfqLine per
  # Quote # (values from the file, else from the pop-up), every file under Attached Files as an RfqDrawing (a file
  # downloaded again is replaced only when it changed), each line's drawing status ("found" / "none"), and the outcome
  # of the "no drawing" comments that were posted. Lines JDSN no longer lists are kept but marked not listed; a line the
  # file lists but the pop-ups did not show is kept from the file and the RFQ marked not fully read (INCOMPLETE).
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

    # details_error starts with this when the RFQ was read but not all of it: a quote line the Quote Line Items file lists
    # was not read from its pop-up, or an attached file did not download. The next sync reads such an RFQ again
    # (RfqSyncJob#targets) and the Sync problems tab lists it (RfqSync.not_read) until it is read whole.
    INCOMPLETE = "Not fully read from JDSN".freeze
    # A part's values whose change a read puts in the RFQ's Log (Rfqs::SyncLog, #log_line).
    LOGGED_FIELDS = %w[part_number revision description unit usage eau moq first_use_date buyer request_purpose parts_usage_type drawing_status].freeze

    def self.call(rfq, details)
      new(rfq, details).call
    end

    def self.incomplete?(rfq)
      rfq.details_error.to_s.start_with?(INCOMPLETE)
    end

    # An RFQ read before quote lines missing from the read were kept (RFQ 718718: 9 of 37): the lines its stored Quote
    # Line Items file lists but the RFQ does not have are added from the file, and the RFQ is marked not fully read
    # (INCOMPLETE) when lines were missing or a drawing JDSN lists was not downloaded, so the next sync reads it again.
    # Returns the quote numbers added.
    def self.complete_from_file!(rfq)
      import = new(rfq, { line_items_path: nil, lines: [] })
      missing = []
      rows = {}
      if rfq.line_items_file.attached?
        rfq.line_items_file.open do |file|
          import.instance_variable_set(:@details, { line_items_path: file.path, lines: [] })
          rows = import.send(:read_line_items)
        end
        listed = rfq.lines.listed.pluck(:quote_number)
        missing = import.instance_variable_get(:@file_quotes).uniq - listed
        RfqLine.transaction { missing.each { |quote| import.send(:save_from_file, quote, rows[quote]) } }
      end
      not_downloaded = rfq.lines.listed.where(drawing_status: "found").where.not(id: RfqDrawing.select(:rfq_line_id)).pluck(:quote_number)
      why = []
      why << "#{missing.size} quote lines not read (Quote # #{missing.first(10).join(', ')}#{' …' if missing.size > 10})" if missing.any?
      why << "drawings of quote #{not_downloaded.join(', ')} not downloaded" if not_downloaded.any?
      if why.any? && !incomplete?(rfq)
        rest = rfq.details_error.presence
        rfq.update_columns(details_error: [ "#{INCOMPLETE}: #{why.join('; ')}: read again at the next sync.", rest ].compact.join("\n").first(2000),
                           updated_at: Time.current)
      end
      missing
    end

    def initialize(rfq, details)
      @rfq = rfq
      @details = details
      @errors = []
      @incomplete = []
      @file_quotes = []
      # The first read of an RFQ brings every part and drawing: the Log says it once ("rfq.details_synced"), not part by
      # part; later reads log each part, drawing and value that changed (Rfqs::SyncLog).
      @log = rfq.details_synced_at.present?
    end

    def call
      file_rows = read_line_items
      # Read before the transaction: a zip attached inside it is stored only once it commits (#drop_removed_drawings).
      @zip_entries = ZipDrawings.entry_names(@rfq) | incoming_zip_entries
      seen = []
      RfqLine.transaction do
        @details[:lines].each do |data|
          seen << data[:quote_number]
          save_line(data, file_rows)
        end
        # Quote lines the Quote Line Items file lists but that were not read (the Bulk Quote page did not show their Quote
        # #): kept as listed parts from the file's row (no drawing checked yet), never dropped, and the RFQ is read again.
        missing = @file_quotes.uniq - seen
        missing.each { |quote| save_from_file(quote, file_rows[quote]) }
        if missing.any?
          @incomplete << "#{missing.size} of #{(@file_quotes | seen).size} quote lines not read (Quote # #{missing.first(10).join(', ')}" \
                         "#{' …' if missing.size > 10}): read again at the next sync"
        end
        gone = @rfq.lines.listed.where.not(quote_number: seen + missing)
        gone.each { |line| log(line, "part_removed") } if @log
        @rfq.lines.where.not(quote_number: seen + missing).update_all(listed: false, updated_at: Time.current)
        @errors << "Quote Line Items: #{@details[:line_items_error]}" if @details[:line_items_error]
        errors = (@incomplete.any? ? [ "#{INCOMPLETE}: #{@incomplete.join('; ')}." ] : []) + @errors
        @rfq.update!(details_synced_at: Time.current, details_error: errors.presence&.join("\n")&.first(2000))
        if @details[:line_items_path] && File.exist?(@details[:line_items_path])
          @rfq.line_items_file.attach(io: File.open(@details[:line_items_path], "rb"), filename: File.basename(@details[:line_items_path]))
        end
      end
      ZipDrawings.call(@rfq, log: @log) # a part whose PDF is in another line's zip has a drawing
      # SOP Part B step 6 is never automatic (SASH, 22 Dec 2026): a part without a drawing only shows the "no drawing"
      # comment ready to send; an RFQ user ticks the parts and confirms (Api::RfqsController#request_drawing, saved with
      # who and when), and only then does an RFQ sync post it (RfqSyncJob#post_comments).
      SashNumbers.call(@rfq.lines.listed.to_a)
      AuditLog.record("rfq.details_synced", subject: @rfq, rfq_number: @rfq.rfq_number, lines: seen.size,
                                            without_drawing: @rfq.lines.without_drawing.count, errors: @errors.size)
      @rfq
    end

    private

    def save_line(data, file_rows)
      line = @rfq.lines.find_or_initialize_by(quote_number: data[:quote_number])
      before = line.slice(:listed, :comment_status).merge(new: line.new_record?)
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
      changed = line.changes.slice(*LOGGED_FIELDS)
      line.save!
      log_line(line, before, changed)
      data[:attachments].each { |a| save_drawing(line, a) }
      drop_removed_drawings(line, data[:attachments].map { |a| a[:name].to_s.first(255) })
    end

    # A quote line the pop-ups did not show, from its Quote Line Items row (#call).
    def save_from_file(quote, row)
      line = @rfq.lines.find_or_initialize_by(quote_number: quote)
      before = line.slice(:listed, :comment_status).merge(new: line.new_record?)
      row ||= {}
      line.assign_attributes(part_number: row[:part_number].presence || line.part_number, revision: row[:revision].presence || line.revision,
                             description: row[:description].presence || line.description, unit: row[:unit] || line.unit,
                             usage: row[:usage] || line.usage, eau: number(row[:eau]) || line.eau, line_data: row[:row_data] || line.line_data,
                             listed: true)
      line.drawing_status ||= "unknown"
      changed = line.changes.slice(*LOGGED_FIELDS)
      line.save!
      log_line(line, before, changed)
    end

    # The part's changes in the RFQ's Log (Rfqs::SyncLog): new, back on the RFQ, values that changed, the "no drawing"
    # comment posted or failed. A value that went blank is left out: that is a read that missed it (a Quote Line Items
    # file not read, a pop-up field not shown), not Deere taking it away, and the next read brings it back.
    def log_line(line, before, changed)
      return unless @log
      return log(line, "part_added") if before[:new]

      log(line, "part_listed_again") unless before["listed"]
      changed = changed.reject { |field, (was, now)| now.blank? || (field == "drawing_status" && was == "unknown") }
      log(line, "part_fields", fields: SyncLog.pairs(changed)) if changed.any?
      return if line.comment_status == before["comment_status"]

      log(line, "comment_posted") if line.comment_status == "posted"
      log(line, "comment_failed", error: line.comment_error) if line.comment_status == "failed"
    end

    def log(line, change, **data)
      SyncLog.record(@rfq, change, line: line, **data)
    end

    # A file Deere no longer lists on the quote line (replaced by a new revision under a new name, or taken away): its
    # copy and sanitised copy go, so neither reaches a pack or a supplier. Only when the pop-up listed files (an empty
    # list may be a page that did not load), and never a PDF that came out of a zip on the RFQ (Rfqs::ZipDrawings).
    def drop_removed_drawings(line, names)
      return if names.empty?

      line.drawings.where.not(filename: names).reject { |d| @zip_entries.include?(d.filename) }.each do |drawing|
        drawing.destroy!
        log(line, "drawing_removed", filename: drawing.filename) if @log
      end
    end

    # The PDF names inside the zips this read downloaded.
    def incoming_zip_entries
      @details[:lines].flat_map { |data| Array(data[:attachments]) }.each_with_object(Set.new) do |a, names|
        next unless a[:path].present? && File.exist?(a[:path]) && a[:name].to_s.downcase.end_with?(".zip")

        names.merge(ZipDrawings.pdf_names(File.binread(a[:path])))
      end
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
        @incomplete << "quote #{line.quote_number}: #{attachment[:name]} not downloaded (#{attachment[:error] || 'no file'})"
        return
      end

      checksum = Digest::SHA256.file(attachment[:path]).hexdigest
      drawing = line.drawings.find_or_initialize_by(filename: attachment[:name].first(255))
      return if drawing.persisted? && drawing.checksum == checksum && drawing.file.attached?

      changed = drawing.persisted?
      revised = changed && drawing.checksum != checksum # not a copy only downloaded again
      was_sanitised = drawing.sanitise_status.in?(%w[ready approved])
      drawing.update!(byte_size: File.size(attachment[:path]), checksum: checksum, downloaded_at: Time.current)
      drawing.file.attach(io: File.open(attachment[:path], "rb"), filename: drawing.filename)
      self.class.unsanitise!(drawing) if changed
      return unless @log

      if revised
        log(line, "drawing_revised", filename: drawing.filename, was_sanitised: was_sanitised)
      elsif !changed
        log(line, "drawing_new", filename: drawing.filename)
      end
    end

    # Deere changed the file (a new revision under the same name): the sanitised copy shows the old drawing, so it goes
    # and the drawing is sanitised again (RfqPrepareJob), its standards linked again from the new file.
    # The old copy's file is deleted only once the change is committed: a read rolled back keeps the copy it still names.
    def self.unsanitise!(drawing)
      blob = drawing.sanitised_file.blob if drawing.sanitised_file.attached?
      drawing.sanitised_file.detach if blob
      drawing.update!(sanitise_status: "none", sanitised_filename: nil, sanitised_at: nil, sanitise_warnings: [])
      ActiveRecord.after_all_transactions_commit { blob.purge } if blob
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
        @file_quotes << values[:quote_number] if values[:quote_number]&.match?(/\A\d{4,}\z/)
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

      # Not %w[]: "%d %b %Y" has spaces, and split into "%d" it read "01 Apr 2027" as the 1st of the current month.
      [ "%d %b %Y", "%m/%d/%Y", "%Y-%m-%d", "%d-%b-%Y" ].each do |format|
        return Date.strptime(value.strip, format)
      rescue Date::Error
        next
      end
      nil
    end
  end
end
