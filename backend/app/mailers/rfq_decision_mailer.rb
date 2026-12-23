# The Quote / NQ reminder (client feedback 22 Dec 2026, point 6; Rfqs::DecisionReminderJob): the open RFQs that arrived 7
# or more days ago with parts still without a Quote / NQ decision. For each: RFQ no., entity, days waiting, due date and
# the parts without a decision. One email a day at most, to User.rfq_reminder_recipients.
class RfqDecisionMailer < ApplicationMailer
  def reminder
    @items = params.fetch(:items)
    @today = params.fetch(:today)
    @url = "#{AppConfig.app_url.chomp('/')}/rfqs"
    count = @items.size
    mail(to: params.fetch(:recipients),
         subject: "RFQs waiting for a Quote / NQ decision: #{count} RFQ#{'s' unless count == 1} (#{@today.strftime('%-d %b %Y')})",
         options: { idempotency_key: "rfq-decision-reminder-#{@today.iso8601}" })
  end
end
