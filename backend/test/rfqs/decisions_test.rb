require "test_helper"

# Quote / NQ, the archive and the reminder (client feedback 22 Dec 2026, points 5 and 6), on Deere's date.
class DecisionsTest < ActiveSupport::TestCase
  test "Deere's day is US Central: 09:00 in India on 24 Dec is still 23 Dec at Deere" do
    at = Time.find_zone("Asia/Kolkata").parse("2026-12-24 09:00")
    assert_equal Date.new(2026, 12, 23), Rfq.deere_today(at)
  end

  test "after the due date a submitted quote's priced part becomes Quote, the rest NQ, and the RFQ is archived" do
    rfq = make_rfq(due: Date.new(2026, 12, 1), quote_submitted: true)
    priced = make_line(rfq, quote: "4000001", sash_price: 5)
    other = make_line(rfq, quote: "4000002", part: "JXA11111")
    made = Rfqs::Decisions.close_out(rfq)
    assert_equal({ quote: [ "4000001" ], nq: [ "4000002" ] }, made)
    assert_equal [ "quote", true ], [ priced.reload.decision, priced.decision_auto ]
    assert_equal "nq", other.reload.decision
    assert rfq.reload.archived_at
  end

  test "an archived RFQ given a new undecided part is closed out again" do
    rfq = make_rfq(due: Date.new(2026, 12, 1), archived_at: 1.day.ago)
    make_line(rfq)
    assert_includes Rfqs::Decisions.to_close_out(Date.new(2026, 12, 23)).to_a, rfq
  end

  test "an archived RFQ whose due date moved out comes back with its automatic decisions taken back" do
    rfq = make_rfq(due: Date.new(2027, 2, 1), archived_at: 1.day.ago)
    line = make_line(rfq, decision: "nq", decision_auto: true)
    Rfqs::Decisions.reopen_moved(Date.new(2026, 12, 23))
    assert_nil rfq.reload.archived_at
    assert_nil line.reload.decision
  end

  test "the reminder skips an RFQ whose quote was submitted" do
    today = Date.new(2026, 12, 23)
    waiting = make_rfq(number: "700010", due: Date.new(2027, 1, 10))
    submitted = make_rfq(number: "700011", due: Date.new(2027, 1, 10), quote_submitted: true)
    [ waiting, submitted ].each do |rfq|
      rfq.update_columns(created_at: today - 10)
      make_line(rfq)
    end
    due = Rfqs::Decisions.reminder_due(today).to_a
    assert_includes due, waiting
    assert_not_includes due, submitted
  end

  test "the last quote comes only from a submitted RFQ" do
    old = make_rfq(number: "700020", quote_submitted: true, quote_submitted_at: 20.days.ago)
    make_line(old, part: "JXN182059", sash_price: 12)
    unsent = make_rfq(number: "700021")
    make_line(unsent, part: "JXN182059", sash_price: 3)
    new_rfq = make_rfq(number: "700022")
    line = make_line(new_rfq, part: "JXN182059")
    assert_equal 12, Rfqs::LastQuotes.call([ line ])[line.id][:price]
  end
end
