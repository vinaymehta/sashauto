module Rfqs
  # Daily Quote / NQ upkeep of the RFQs (client feedback 22 Dec 2026, points 5 and 6; config/schedule.yml). Internal only:
  # reads and writes the app's own tables and sends one email; it never signs in to Deere or JDSN.
  # 1. Archived RFQs whose due date Deere moved to today or later come back (Rfqs::Decisions.reopen).
  # 2. RFQs past their due date: parts without a decision become NQ, the RFQ goes to the archive (Rfqs::Decisions.close_out).
  # 3. One reminder email listing every open RFQ due a reminder today (Rfqs::Decisions.reminder_due) to the users ticked
  #    for it (User.rfq_reminder_recipients); each RFQ in it is marked reminded today. With nobody ticked nothing is sent
  #    and nothing marked, so the RFQs go in the first email once someone is.
  # Safe to run twice on one day: the rows are locked while the email goes, and an RFQ reminded today is not due again.
  class DecisionReminderJob < ApplicationJob
    queue_as :default

    def perform
      today = Date.current
      reopen(today)
      close_out(today)
      remind(today)
    end

    private

    def reopen(today)
      Rfq.archived.where("rfqs.due_date >= ?", today).find_each do |rfq|
        taken_back = Rfqs::Decisions.reopen(rfq)
        AuditLog.record("rfq.unarchived", subject: rfq, rfq_number: rfq.rfq_number, due_date: rfq.due_date, auto_nq_taken_back: taken_back)
      end
    end

    def close_out(today)
      Rfq.past_due(today).find_each do |rfq|
        made_nq = Rfqs::Decisions.close_out(rfq)
        AuditLog.record("rfq.archived", subject: rfq, rfq_number: rfq.rfq_number, due_date: rfq.due_date, auto_nq: made_nq)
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
