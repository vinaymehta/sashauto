module Rfqs
  # The SOP tracker's "Due Date: quote due date from JDSN" (Part C), and "highlight changed due dates" on each fresh dump.
  # The By RFQ dump has no date column; the By Part tab's Excel Download (JdsnRfqPortal#download_due_dates) has a
  # "Quote Due Date" for every quote line. An RFQ's due date is the earliest one of its lines not submitted yet (a line
  # already quoted can carry a later date), else the earliest of all its lines. A changed date keeps the previous one and
  # counts as "due date changed" in the entity's latest dump, as Rfqs::DumpImport does.
  #
  #   Rfqs::DueDates.call(path: "…/JDSN Quote Due Dates - SASH India - 2026-12-08.xlsx", entity: "india")
  #   # => { rfqs: 29, set: 29, changed: 0 }
  class DueDates
    class InvalidFile < StandardError; end

    def self.call(path:, entity:)
      new(path, entity).call
    end

    def initialize(path, entity)
      @path = path
      @entity = entity.to_s
    end

    def call
      sheet = Roo::Spreadsheet.open(@path).sheet(0)
      header = sheet.row(1).map { |c| c.to_s.downcase.gsub(/[^a-z]/, "") }
      rfq_col = header.index("rfq")
      due_col = header.index("quoteduedate")
      sub_col = header.index("quotesubmissiondate")
      resp_col = header.index("supplierresponse")
      raise InvalidFile, "No RFQ / Quote Due Date column in #{File.basename(@path)}" unless rfq_col && due_col

      rows = (2..sheet.last_row.to_i).map { |r| sheet.row(r) }
      groups = rows.group_by { |row| row[rfq_col].to_s.strip.sub(/\.0\z/, "") }.reject { |number, _| number.empty? }
      counts = { rfqs: groups.size, set: 0, changed: 0 }
      groups.each do |number, lines|
        pending = sub_col ? lines.select { |l| l[sub_col].to_s.strip.empty? } : []
        date = (pending.presence || lines).filter_map { |l| parse(l[due_col]) }.min
        rfq = Rfq.find_by(entity: @entity, rfq_number: number)
        mark_no_quote(rfq, lines.map { |l| l[resp_col].to_s.strip }) if rfq && resp_col
        next if date.nil? || rfq.nil? || rfq.due_date == date

        if rfq.due_date
          rfq.assign_attributes(previous_due_date: rfq.due_date, due_date_changed_at: Time.current, due_changed_in_dump: rfq.last_dump)
          rfq.last_dump&.increment!(:due_changed_count)
          counts[:changed] += 1
          # The RFQ's Log (point 1); a first date for a new RFQ is not a change.
          SyncLog.record(rfq, "due_date", from: SyncLog.text(rfq.due_date), to: SyncLog.text(date))
        end
        rfq.update!(due_date: date)
        counts[:set] += 1
      end
      Decisions.reopen_moved # an archived RFQ whose due date Deere moved out is back at once
      counts
    end

    NO_QUOTE = "No Quote:".freeze

    private

    # Every quote line already answered "No Quote" by SASH in JDSN: Deere's Bulk Quote page then shows no lines (the
    # "empty grid"), so there is nothing to read or prepare. Said plainly on the RFQ (details_error starting "No Quote:"),
    # and the sync does not try to read it (RfqSyncJob#targets). Cleared when a line is open again.
    def mark_no_quote(rfq, responses)
      if responses.any? && responses.all? { |r| r.match?(/\Ano[\s-]*quote\z/i) }
        text = "#{NO_QUOTE} SASH answered No Quote on #{responses.size == 1 ? 'its quote line' : "all #{responses.size} quote lines"} in JDSN, " \
               "so Deere's Bulk Quote page has nothing to read. Nothing to prepare for this RFQ."
        rfq.update_columns(details_error: text, updated_at: Time.current) unless rfq.details_error == text
      elsif rfq.details_error.to_s.start_with?(NO_QUOTE)
        rfq.update_columns(details_error: nil, updated_at: Time.current)
      end
    end

    # "18 Dec 2026", a Date, or blank.
    def parse(value)
      return value.to_date if value.respond_to?(:to_date) && !value.is_a?(String)

      Date.strptime(value.to_s.strip, "%d %b %Y")
    rescue ArgumentError, TypeError
      nil
    end
  end
end
