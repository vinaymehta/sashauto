module Rfqs
  # Daily Quote / NQ upkeep of the RFQs (client feedback 22 Dec 2026, points 5 and 6; config/schedule.yml). Internal only:
  # reads and writes the app's own tables and sends one email; it never signs in to Deere or JDSN.
  # 1. Archived RFQs whose due date Deere moved to today or later come back (Rfqs::Decisions.reopen).
  # 2. RFQs past their due date (also an archived one given a new part since): parts without a decision become NQ (Quote
  #    when the quote went to Deere with a Price typed for the part), the RFQ goes to the archive (Rfqs::Decisions.close_out).
  # 3. One reminder email listing every open RFQ due a reminder today (Rfqs::Decisions.reminder_due) to the users ticked
  #    for it (User.rfq_reminder_recipients); each RFQ in it is marked reminded today. With nobody ticked nothing is sent
  #    and nothing marked, so the RFQs go in the first email once someone is.
  # Safe to run twice on one day: the rows are locked while the email goes, and an RFQ reminded today is not due again.
  class DecisionReminderJob < ApplicationJob
    queue_as :default

    # `today`: Deere's (Rfq.deere_today): at 09:00 IST it is still yesterday in the US, so an RFQ due yesterday there is
    # not closed out while Deere still takes its quote.
    def perform
      today = Rfq.deere_today
      Rfqs::Decisions.reopen_moved(today)
      close_out(today)
      remind(today)
    end

    private

    def close_out(today)
      Rfqs::Decisions.to_close_out(today).find_each do |rfq|
        made = Rfqs::Decisions.close_out(rfq)
        AuditLog.record("rfq.archived", subject: rfq, rfq_number: rfq.rfq_number, due_date: rfq.due_date, auto_nq: made[:nq], auto_quote: made[:quote])
      end
    end

    def remind(today)
      recipients = User.rfq_reminder_recipients.order(:id).pluck(:email)
      Rfq.transaction do
        rfqs = Rfqs::Decisions.reminder_due(today).order(:due_date, :rfq_number).lock.to_a
        next if rfqs.empty?

        if recipients.empty?
          Rails.logger.warn("[rfq_reminders] #{rfqs.size} RFQs wait for a Quote / NQ decision, but nobody is ticked for the reminder")
          next
        end

        items = rfqs.map { |rfq| Rfqs::Decisions.reminder_item(rfq, today) }
        RfqDecisionMailer.with(items: items, recipients: recipients, today: today).reminder.deliver_now
        Rfq.where(id: rfqs.map(&:id)).update_all([ "decision_reminded_on = ?, decision_reminders_count = decision_reminders_count + 1", today ])
        AuditLog.record("rfq.decision_reminder_sent", recipients: recipients, rfq_numbers: rfqs.map(&:rfq_number))
      end
    end
  end
end
