require "test_helper"

# The RFQs API as the page calls it (signed in), on the test database: tabs and cards, Deere's date, the hand-typed
# SASH PN check, decisions on an archived RFQ, a confirmed "no drawing" comment. Jobs are only queued in the test,
# never run (nothing reaches Deere).
class RfqsApiTest < ActionDispatch::IntegrationTest
  setup do
    RATE_LIMIT_STORE.clear # Redis database 15, the tests' own
    @user = make_user
    sign_in
  end

  def sign_in
    post "/api/session", params: { email: @user.email, password: "Long-enough-pass-123" }, as: :json
    assert_response :success
  end

  test "tabs and cards count the tab shown, by Deere's date" do
    travel_to Time.find_zone("Asia/Kolkata").parse("2026-12-24 09:00") do
      make_rfq(number: "700101", due: Date.new(2026, 12, 23))          # still due today at Deere
      make_rfq(number: "700102", due: Date.new(2026, 12, 20))          # past due
      make_rfq(number: "700103", due: Date.new(2026, 12, 1), archived_at: 1.day.ago)
      make_rfq(number: "700104", due: Date.new(2027, 1, 5), open: false) # no longer listed
      sign_in

      get "/api/rfqs", params: { view: "past_due" }
      assert_response :success, response.body.first(300)
      counts = response.parsed_body.dig("meta", "counts")
      assert_equal [ 1, 1, 1 ], counts.values_at("current", "past_due", "archived")
      assert_equal 1, counts["open"], "the cards count the Past due tab"
      assert_equal [ "700102" ], response.parsed_body["data"].map { |r| r["rfq_number"] }

      get "/api/rfqs", params: { view: "current", status: "closed" }
      counts = response.parsed_body.dig("meta", "counts")
      assert_equal [ 1, 0, 0 ], counts.values_at("current", "past_due", "archived"), "the tabs follow Status"
    end
  end

  test "a SASH PN typed by hand that is another part's is refused" do
    rfq = make_rfq
    make_line(rfq, quote: "4000001", part: "JXN182059", sash_pn: "NS950281", sash_pn_source: "rule")
    other = make_line(rfq, quote: "4000002", part: "JXA11111")
    patch "/api/rfqs/#{rfq.id}/lines/#{other.id}", params: { sash_pn: "NS-950281" }, as: :json
    assert_response :unprocessable_content
    assert_match(/already the SASH PN of JXN182059/, response.parsed_body["error"].to_s + response.parsed_body.to_s)
  end

  test "a decision on an archived RFQ can change but not be cleared" do
    rfq = make_rfq(due: Date.new(2026, 12, 1), archived_at: 1.day.ago)
    line = make_line(rfq, decision: "nq", decision_auto: true)
    post "/api/rfqs/#{rfq.id}/decisions", params: { line_ids: [ line.id ], decision: "" }, as: :json
    assert_response :unprocessable_content
    post "/api/rfqs/#{rfq.id}/decisions", params: { line_ids: [ line.id ], decision: "quote" }, as: :json
    assert_response :success
    assert_equal "quote", line.reload.decision
  end

  test "a confirmed comment is queued for the parts actually changed, and the sync job only queued" do
    rfq = make_rfq
    without = make_line(rfq, quote: "4000001", drawing_status: "none")
    with = make_line(rfq, quote: "4000002", part: "JXA11111", drawing_status: "found")
    assert_enqueued_with(job: RfqSyncJob) do
      post "/api/rfqs/#{rfq.id}/request_drawing", params: { line_ids: [ without.id, with.id ] }, as: :json
    end
    assert_response :success
    assert_equal "queued", without.reload.comment_status
    assert_nil with.reload.comment_status
    log = AuditLog.where(action: "rfq.drawing_comment_confirmed").last
    assert_equal [ "4000001" ], log.metadata["quote_numbers"]
  end

  test "a second confirmation while a run is queued for comments queues no second run" do
    rfq = make_rfq
    first = make_line(rfq, quote: "4000001", drawing_status: "none")
    second = make_line(rfq, quote: "4000002", part: "JXA11111", drawing_status: "none")
    assert_enqueued_jobs(1, only: RfqSyncJob) do
      post "/api/rfqs/#{rfq.id}/request_drawing", params: { line_ids: [ first.id ] }, as: :json
      post "/api/rfqs/#{rfq.id}/request_drawing", params: { line_ids: [ second.id ] }, as: :json
    end
    assert_equal %w[queued queued], [ first.reload.comment_status, second.reload.comment_status ]
  end

  test "the RFQ sync's SMS code is asked for only on the RFQs page, never in the Deere sync popup, and nobody is messaged" do
    waiting = Thread.new { OtpHandoff.new(JdsnRfqPortal::OTP_KEY, label: "John Deere (JDSN)").wait_for_code(deadline: Time.now + 12) } # checks every 5 s
    sleep 0.5
    get "/api/portal_sync"
    assert_nil response.parsed_body.dig("data", "otp"), "the order sync's popup does not show it"
    get "/api/rfqs/sync"
    assert_equal "waiting", response.parsed_body.dig("data", "otp", "status")
    post "/api/rfqs/sync/otp", params: { code: "123456" }, as: :json
    assert_response :success
    assert_equal "123456", waiting.value
    assert_not AuditLog.exists?(action: PortalAlerts::EVENTS[:otp_needed])
    assert_emails 0
  end
end
