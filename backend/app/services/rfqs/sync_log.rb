module Rfqs
  # What a JDSN read changed on an RFQ (client feedback 24 Dec 2026, point 1: the working sheet's Log shows part-wise
  # what changed, when and by whom): one AuditLog row "rfq.sync_change" per change, with no user ("JDSN sync" in the
  # Log; the person's name for an RFQ list they uploaded by hand). Written only when a value really changed, so a sync
  # that finds nothing new adds nothing. Rfqs::ChangeLog turns them into readable lines.
  #
  # `change` is one of CHANGES; `line` names the part (quote number and Deere PN).
  #
  #   Rfqs::SyncLog.record(rfq, "due_date", from: "2027-01-12", to: "2027-01-19")
  #   Rfqs::SyncLog.record(rfq, "drawing_revised", line: line, filename: "JXRE1234.pdf", was_sanitised: true)
  module SyncLog
    ACTION = "rfq.sync_change".freeze
    CHANGES = %w[rfq_added rfq_listed_again rfq_closed rfq_fields due_date part_added part_listed_again part_removed part_fields
                 drawing_new drawing_revised drawing_removed comment_posted comment_failed].freeze

    module_function

    def record(rfq, change, line: nil, user: nil, **data)
      raise ArgumentError, "unknown change #{change.inspect}" unless CHANGES.include?(change)

      part = line ? { quote_number: line.quote_number, part_number: line.part_number } : {}
      AuditLog.record(ACTION, user: user, subject: rfq, rfq_number: rfq.rfq_number, change: change, **part, **data)
    end

    # { field => [was, now] } as text (a number without its ".0", a day as 2027-01-19), for the Log.
    def pairs(changes)
      changes.transform_values { |pair| pair.map { |v| text(v) } }
    end

    def text(value)
      case value
      when nil then nil
      when BigDecimal then value.to_s("F").delete_suffix(".0")
      when Date then value.iso8601
      else value.to_s
      end
    end
  end
end
