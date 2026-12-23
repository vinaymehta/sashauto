module Rfqs
  # Quote / NQ per part (client feedback 22 Dec 2026, points 5 and 6). SASH decides for every part (listed quote line) of
  # an RFQ whether to quote it or not (NQ); who and when are kept and each change is in the audit log. The daily
  # Rfqs::DecisionReminderJob uses the rest:
  # - an RFQ that arrived (Rfq#arrived_on: first seen in a JDSN dump) 7 or more days ago and still has a part without a
  #   decision gets a reminder email, then every 3 days until its due date (decision_reminded_on: the last one);
  # - after the due date (at Deere: Rfq.deere_today), parts still without a decision become NQ (decision_auto; Quote when
  #   the quote went to Deere with a Price typed for the part) and the RFQ goes to the archive;
  # - when Deere moves an archived RFQ's due date out again, it comes back and its automatic NQs are taken back.
  # An RFQ whose every line SASH already answered No Quote in JDSN (Rfqs::DueDates::NO_QUOTE) has nothing to decide.
  module Decisions
    REMIND_AFTER_DAYS = 7
    REMIND_EVERY_DAYS = 3
    # The RFQ has a listed part without a decision, or no parts read from JDSN yet (nothing could be decided).
    UNDECIDED_SQL = "(EXISTS (SELECT 1 FROM rfq_lines l WHERE l.rfq_id = rfqs.id AND l.listed AND l.decision IS NULL) " \
                    "OR NOT EXISTS (SELECT 1 FROM rfq_lines l WHERE l.rfq_id = rfqs.id AND l.listed))".freeze

    module_function

    # Sets `decision` ("quote", "nq", or nil to clear it) on these lines of one RFQ for `user`. Lines that already have it
    # are left alone. Returns the lines changed, each with the decision it had before ([line, was]).
    def set(lines, decision, user:, now: Time.current)
      lines.filter_map do |line|
        next if line.decision == decision && !line.decision_auto

        was = line.decision
        line.update!(decision: decision, decision_by: decision && user, decision_at: decision && now, decision_auto: false)
        [ line, was ]
      end
    end

    # An RFQ past its due date whose every part has a decision goes to the archive now (the job does the same daily, after
    # making the undecided parts NQ). True when archived.
    def archive_if_done(rfq, today: Rfq.deere_today, now: Time.current)
      return false if rfq.archived_at || rfq.due_date.nil? || rfq.due_date >= today || rfq.lines.undecided.exists?

      rfq.update!(archived_at: now)
    end

    # After the due date: parts still without a decision are decided automatically (by nobody) and the RFQ is archived
    # (an RFQ already archived keeps its date). A part of an RFQ whose quote went to Deere (Quote submitted Y) with SASH's
    # Price typed in was quoted: it becomes Quote (so Rfqs::LastQuotes keeps its price); every other part becomes NQ.
    # Returns { quote: [quote numbers], nq: [quote numbers] }.
    def close_out(rfq, now: Time.current)
      lines = rfq.lines.undecided.order(:quote_number).to_a
      made = { quote: [], nq: [] }
      Rfq.transaction do
        lines.each do |line|
          decision = rfq.quote_submitted && line.sash_price ? "quote" : "nq"
          line.update!(decision: decision, decision_auto: true, decision_by: nil, decision_at: now)
          made[decision.to_sym] << line.quote_number
        end
        rfq.update!(archived_at: rfq.archived_at || now)
      end
      made
    end

    # The RFQs past their due date at Deere (Rfq.deere_today) that still have a part without a decision: not archived yet,
    # or archived and given a new part since (Read again from JDSN). The daily job closes each out (#close_out).
    def to_close_out(today)
      Rfq.past_due(today).or(Rfq.archived.where("rfqs.due_date < ?", today).where(id: RfqLine.undecided.select(:rfq_id)))
    end

    # Archived RFQs whose due date Deere moved to today or later come back (#reopen), each audited. Run by the daily job
    # and straight after every new due date (an RFQ sync, an uploaded dump), so a moved RFQ is not left in the archive
    # with its parts NQ until the next morning. Returns the RFQs reopened.
    def reopen_moved(today = Rfq.deere_today)
      Rfq.archived.where("rfqs.due_date >= ?", today).to_a.each do |rfq|
        taken_back = reopen(rfq)
        AuditLog.record("rfq.unarchived", subject: rfq, rfq_number: rfq.rfq_number, due_date: rfq.due_date, auto_decisions_taken_back: taken_back)
      end
    end

    # The due date of an archived RFQ moved to today or later (a new JDSN dump): back to the open list, its automatic
    # decisions taken back so its parts can be decided (and reminded) again. Returns the quote numbers taken back.
    def reopen(rfq)
      lines = rfq.lines.where(decision_auto: true).order(:quote_number).to_a
      Rfq.transaction do
        lines.each { |line| line.update!(decision: nil, decision_auto: false, decision_by: nil, decision_at: nil) }
        rfq.update!(archived_at: nil, decision_reminded_on: nil, decision_reminders_count: 0)
      end
      lines.map(&:quote_number)
    end

    # Open RFQs due a reminder today: arrived REMIND_AFTER_DAYS or more days ago, not past due, a part without a decision,
    # the quote not submitted yet (Quote submitted Y: it went to Deere, nothing to decide), and no reminder in the last
    # REMIND_EVERY_DAYS - 1 days (so never two on one day).
    def reminder_due(today)
      Rfq.open.current(today).where(quote_submitted: false)
         .where(created_at: ...(today - (REMIND_AFTER_DAYS - 1)).in_time_zone.beginning_of_day)
         .where("rfqs.decision_reminded_on IS NULL OR rfqs.decision_reminded_on <= ?", today - REMIND_EVERY_DAYS)
         .where("rfqs.details_error IS NULL OR rfqs.details_error NOT LIKE ?", "#{Rfqs::DueDates::NO_QUOTE}%")
         .where(UNDECIDED_SQL)
    end

    # What the reminder says about one RFQ: number, entity, days waiting, due date and the parts without a decision (the
    # dump's part numbers while its parts are not read from JDSN yet).
    def reminder_item(rfq, today)
      lines = rfq.lines.listed
      undecided = lines.select { |l| l.decision.nil? }.sort_by(&:quote_number)
      read = lines.any?
      { rfq_number: rfq.rfq_number, entity: Rfq.entity_label(rfq.entity), days_waiting: (today - rfq.arrived_on).to_i, arrived_on: rfq.arrived_on,
        due_date: rfq.due_date, read: read, total: read ? lines.size : rfq.part_numbers.size,
        parts: read ? undecided.map { |l| [ l.part_number.presence || "Quote # #{l.quote_number}", l.description ].compact.join(" · ") } : rfq.part_numbers }
    end
  end
end
