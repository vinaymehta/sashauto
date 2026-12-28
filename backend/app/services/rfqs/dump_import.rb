require "csv"
require "roo"

module Rfqs
  # Reads one JDSN RFQ dump (Quote Search → By RFQ → Table Options → Excel Download) of one SASH entity and updates the
  # RFQ list (SOP Part A and the tracker of Part C):
  #
  # * an RFQ not in the list yet, or back after a dump left it out, is "new" in this dump;
  # * a changed Quote Due Date keeps the previous date and is "due date changed" in this dump;
  # * an open RFQ of the entity this dump does not list is closed (Deere closed it or SASH quoted it);
  # * Part Category and Quote Submitted (SASH's own columns) are never touched.
  #
  # The columns are found by their header (any row of the first 20), so a dump with more, fewer or reordered columns
  # still reads; only RFQ Number is required. A dump may list an RFQ on several rows (one per part): they become one RFQ
  # with all the parts.
  #
  #   Rfqs::DumpImport.call(path:, filename:, entity: "india", source: "upload", user:)   # => RfqDump
  class DumpImport
    class InvalidFile < StandardError; end

    MAX_ROWS = 20_000
    HEADER_SEARCH_ROWS = 20
    EXCEL_EPOCH = Date.new(1899, 12, 30)
    # Canonical header (lowercase letters and digits only) => field. The first that a header matches wins.
    COLUMNS = {
      rfq_number: %w[rfqnumber rfqno rfq],
      description: %w[rfqdescription description],
      program: %w[program],
      part_numbers: %w[partnumbers partnumber parts partno],
      units: %w[units unit],
      rfq_type: %w[type rfqtype],
      due_date: %w[quoteduedate duedate responseduedate rfqduedate],
      request_purpose: %w[requestpurpose purpose],
      quote_status: %w[quotestatus status],
      supplier: %w[supplier suppliercode suppliernumber]
    }.freeze
    # Text JDSN puts in the Part Number(s) cell besides part numbers ("More Exist" when the list is cut short).
    NOT_PARTS = %w[MORE EXIST EXISTS].freeze
    # The dump's values whose change goes in the RFQ's Log (#log_changes).
    LOGGED_FIELDS = %w[description program units rfq_type request_purpose quote_status].freeze

    # The part numbers of a dump's Part Number(s) cell. JDSN writes them stuck together with nothing between them
    # (AB1234CDE56789More Exist), so a run of letters and digits is cut where letters follow 4 or more digits.
    def self.part_numbers(value)
      value.to_s.upcase.gsub(/MORE\s*EXISTS?/, " ").split(/[\s,;]+/).map { |p| p.delete_suffix(".") }
           .select { |p| p.match?(/\A[A-Z0-9][A-Z0-9\-.]*\z/) && NOT_PARTS.exclude?(p) }
           .flat_map { |p| unglue(p) }.uniq
    end

    # A Deere part number has letters then digits (with at times a letter or two between or after them): a new one
    # starts where letters follow a run of 4 or more digits. Pieces without digits stay on the part before them.
    def self.unglue(token)
      return [ token ] unless token.match?(/\A[A-Z0-9]+\z/)

      token.split(/(?<=\d)(?=[A-Z])/).each_with_object([]) do |piece, parts|
        if parts.any? && parts.last[/\d+\z/].to_s.length >= 4 && piece.match?(/\d/)
          parts << piece
        elsif parts.any?
          parts[-1] += piece
        else
          parts << piece
        end
      end
    end

    # Whether a dump row's Part Number(s) cell ends in "More Exist": JDSN cut the list short there.
    def self.parts_cut_short?(row_data)
      row_data.to_h.any? do |header, value|
        COLUMNS[:part_numbers].include?(header.to_s.downcase.gsub(/[^a-z0-9]/, "")) && value.to_s.match?(/more\s*exists?/i)
      end
    end

    def self.call(path:, filename:, entity:, source:, user: nil)
      new(path, filename, entity, source, user).call
    end

    def initialize(path, filename, entity, source, user)
      raise ArgumentError, "unknown entity #{entity.inspect}" unless Rfq::ENTITY_KEYS.include?(entity.to_s)

      @path = path
      @filename = filename.to_s
      @entity = entity.to_s
      @source = source
      @user = user
    end

    def call
      rows = read_rows
      raise InvalidFile, "The file lists no RFQ: download the RFQ list again (Quote Search → By RFQ → Search → Table Options → Excel Download)." if rows.empty?

      check_supplier(rows)
      rfqs = rows.group_by { |r| r[:rfq_number] }.transform_values { |group| merge(group) }
      check_entity(rfqs.keys)
      dump = nil
      Rfq.transaction do
        dump = RfqDump.create!(entity: @entity, source: @source, original_filename: @filename.first(255).presence || "rfq-dump.xlsx",
                               uploaded_by: @user, rows_count: rows.size, rfqs_count: rfqs.size)
        counts = { new: 0, due_changed: 0 }
        existing = Rfq.where(entity: @entity, rfq_number: rfqs.keys).index_by(&:rfq_number)
        rfqs.each do |number, data|
          rfq = existing[number] || Rfq.new(entity: @entity, rfq_number: number)
          apply(rfq, data, dump, counts)
        end
        closing = Rfq.where(entity: @entity, open: true).where.not(rfq_number: rfqs.keys)
        closed_rfqs = closing.to_a
        # A "no drawing" comment still waiting on an RFQ JDSN no longer lists cannot be posted any more (Quote Search
        # shows open RFQs only): it is not tried again on every run, it is marked failed with why.
        RfqLine.where(rfq_id: closing.select(:id), comment_status: "queued")
               .update_all(comment_status: "failed", comment_error: "Not posted: the RFQ is no longer listed in JDSN.", updated_at: Time.current)
        closed = closing.update_all(open: false, closed_at: Time.current, updated_at: Time.current)
        closed_rfqs.each { |rfq| log(rfq, "rfq_closed") }
        dump.update!(new_count: counts[:new], due_changed_count: counts[:due_changed], closed_count: closed)
        dump.file.attach(io: File.open(@path, "rb"), filename: dump.original_filename,
                         content_type: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")
      end
      Decisions.reopen_moved # an archived RFQ whose due date Deere moved out is back at once
      AuditLog.record("rfq.dump_imported", user: @user, subject: dump, entity: @entity, source: @source, filename: dump.original_filename,
                                           rfqs: dump.rfqs_count, new: dump.new_count, due_changed: dump.due_changed_count, closed: dump.closed_count)
      dump
    end

    private

    def apply(rfq, data, dump, counts)
      was_new = rfq.new_record?
      was_closed = !was_new && !rfq.open
      due_was = rfq.due_date
      if rfq.new_record? || !rfq.open
        rfq.new_in_dump = dump
        counts[:new] += 1
      elsif data[:due_date] && rfq.due_date && data[:due_date] != rfq.due_date
        rfq.previous_due_date = rfq.due_date
        rfq.due_date_changed_at = Time.current
        rfq.due_changed_in_dump = dump
        counts[:due_changed] += 1
      end
      rfq.assign_attributes(data.except(:supplier, :row_data).compact)
      rfq.part_numbers = data[:part_numbers]
      rfq.row_data = data[:row_data]
      rfq.assign_attributes(open: true, closed_at: nil, last_dump: dump)
      fields = was_new ? {} : rfq.changes.slice(*LOGGED_FIELDS)
      rfq.save!
      log_changes(rfq, was_new: was_new, was_closed: was_closed, due_was: due_was, fields: fields)
    end

    # The RFQ's Log (Rfqs::SyncLog): new or back in the list, a moved due date, the dump's other values that changed.
    # The part numbers are left out: the dump cuts the list short ("More Exist"), the quote lines read from the RFQ
    # itself say which parts came and went (Rfqs::DetailsImport).
    def log_changes(rfq, was_new:, was_closed:, due_was:, fields:)
      return log(rfq, "rfq_added") if was_new

      log(rfq, "rfq_listed_again") if was_closed
      log(rfq, "due_date", from: SyncLog.text(due_was), to: SyncLog.text(rfq.due_date)) if due_was && rfq.due_date != due_was
      log(rfq, "rfq_fields", fields: SyncLog.pairs(fields)) if fields.any?
    end

    def log(rfq, change, **data)
      SyncLog.record(rfq, change, user: @user, source: @source, **data)
    end

    # One RFQ listed on several rows: every part, the other values from the first row that has them.
    def merge(group)
      fields = group.first.keys - %i[row part_numbers row_data]
      merged = fields.index_with { |f| group.map { |r| r[f] }.find(&:present?) }
      merged.merge(part_numbers: group.flat_map { |r| r[:part_numbers] }.uniq, row_data: group.first[:row_data])
    end

    # A dump with a Supplier column must be the chosen entity's (a SASH India list uploaded as SASH Inc would close
    # every SASH Inc RFQ).
    def check_supplier(rows)
      suppliers = rows.filter_map { |r| r[:supplier].presence }.uniq
      return if suppliers.empty?

      code = Rfq::ENTITIES[@entity][:code]
      return if suppliers.any? { |s| s.include?(code) || s.include?(code.sub(/\A0+/, "")) }

      other = (Rfq::ENTITY_KEYS - [ @entity ]).find { |e| suppliers.any? { |s| s.include?(Rfq::ENTITIES[e][:code].sub(/\A0+/, "")) } }
      raise InvalidFile, "This RFQ list is #{other ? Rfq.entity_label(other) : "another supplier"}'s (Supplier #{suppliers.first}), " \
                         "not #{Rfq.entity_label(@entity)}'s: choose #{other ? Rfq.entity_label(other) : 'the right entity'} and upload it again."
    end

    # A dump without a Supplier column: none of its RFQs is open for the chosen entity, but most are for the other one,
    # so it is the other entity's list (uploaded with the wrong entity it would close all of this entity's RFQs).
    def check_entity(numbers)
      return unless Rfq.open.where(entity: @entity).exists? && !Rfq.open.where(entity: @entity, rfq_number: numbers).exists?

      other = (Rfq::ENTITY_KEYS - [ @entity ]).find { |e| Rfq.open.where(entity: e, rfq_number: numbers).count * 2 >= numbers.size }
      return unless other

      raise InvalidFile, "None of this list's RFQs are #{Rfq.entity_label(@entity)}'s open RFQs, they are #{Rfq.entity_label(other)}'s: " \
                         "choose #{Rfq.entity_label(other)} and upload it again."
    end

    def read_rows
      sheet = Roo::Spreadsheet.open(@path, extension: extension).sheet(0)
      last = sheet.last_row.to_i
      header_row = (1..[ last, HEADER_SEARCH_ROWS ].min).find { |i| sheet.row(i).any? { |c| COLUMNS[:rfq_number].include?(canonical(c)) } }
      raise InvalidFile, "No \"RFQ Number\" column was found: upload the RFQ list downloaded from JDSN (Quote Search → By RFQ → Table Options → Excel Download)." unless header_row
      raise InvalidFile, "The file has more than #{MAX_ROWS} rows." if last - header_row > MAX_ROWS

      headers = sheet.row(header_row).map { |c| c.to_s.squish }
      labels = headers.map { |h| canonical(h) }
      index = COLUMNS.transform_values { |names| names.filter_map { |n| labels.index(n) }.first }

      ((header_row + 1)..last).filter_map do |line_no|
        cells = sheet.row(line_no)
        number = rfq_number(cells[index[:rfq_number]])
        next if number.nil?

        value = ->(field) { index[field] && text(cells[index[field]]) }
        { row: line_no, rfq_number: number, description: value.(:description), program: value.(:program),
          part_numbers: part_numbers(index[:part_numbers] && cells[index[:part_numbers]]), units: value.(:units),
          rfq_type: value.(:rfq_type), due_date: index[:due_date] && date(cells[index[:due_date]]),
          request_purpose: value.(:request_purpose), quote_status: value.(:quote_status), supplier: value.(:supplier),
          row_data: headers.each_with_index.each_with_object({}) { |(h, i), acc| acc[h] = text(cells[i]) if h.present? && !cells[i].nil? } }
      end
    rescue Zip::Error, ArgumentError, IOError, CSV::MalformedCSVError => e
      raise InvalidFile, "The file could not be read as a spreadsheet (#{e.class.name.demodulize})."
    end

    def extension
      ext = File.extname(@filename).delete(".").downcase
      %w[xlsx csv].include?(ext) ? ext : "xlsx"
    end

    def canonical(value)
      value.to_s.downcase.gsub(/[^a-z0-9]/, "")
    end

    def text(value)
      return nil if value.nil?
      return value.to_i.to_s if value.is_a?(Float) && value == value.to_i
      return value.iso8601 if value.is_a?(Date)

      value.to_s.strip.presence
    end

    # RFQ numbers are whole numbers (721454); Excel may hand one over as 721454.0.
    def rfq_number(value)
      number = text(value)
      number&.squish&.first(50)
    end

    def part_numbers(value)
      self.class.part_numbers(value)
    end

    # Quote Due Date: an Excel date, a day number, or text as JDSN writes it (12/15/2026, 15-Dec-2026, 2026-12-15,
    # Dec 15, 2026). nil when it is none of these.
    def date(value)
      case value
      when nil then nil
      when DateTime, Time then value.to_date
      when Date then value
      when Numeric then value.positive? && value < 100_000 ? EXCEL_EPOCH + value.to_i : nil
      else
        str = value.to_s.strip
        return nil if str.empty?

        # Not %w[]: "%b %d, %Y" and "%d %b %Y" have spaces (split, "%b" read "Apr 15, 2027" as 1 Apr this year).
        [ "%m/%d/%Y", "%d-%b-%Y", "%Y-%m-%d", "%b %d, %Y", "%d %b %Y", "%m/%d/%y", "%d.%m.%Y" ].each do |format|
          return Date.strptime(str, format)
        rescue Date::Error
          next
        end
        nil
      end
    end
  end
end
