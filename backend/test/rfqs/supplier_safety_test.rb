require "test_helper"
require "zip"

# What may reach a supplier: only clean, current sanitised drawings named by SASH PN; never a Deere original, a JD
# standard, a Deere number, the RFQ number or Deere's name.
class SupplierSafetyTest < ActiveSupport::TestCase
  setup do
    @rfq = make_rfq
    @line = make_line(@rfq, part: "JXN182059", revision: "A", sash_pn: "NS950281", sash_pn_source: "rule")
    @drawing = make_drawing(@line, sanitised: "NS950281_A.pdf")
  end

  def zip_names(file)
    Zip::File.open(file.path) { |zip| zip.map(&:name) }
  end

  test "the Supplier pack holds only the sanitised drawing, named by SASH PN" do
    file = Rfqs::SupplierPack.new(@rfq).tempfile
    assert_equal [ "NS950281_A.pdf" ], zip_names(file)
    Zip::File.open(file.path) { |zip| assert_equal "%PDF-1.4 clean", zip.read("NS950281_A.pdf") }
  ensure
    file&.close!
  end

  test "a copy older than Deere's file is refused" do
    @drawing.update!(downloaded_at: Time.current)
    assert_match(/changed after it was sanitised/, Rfqs::SupplierPack.new(@rfq).problems.join)
  end

  test "a copy missing a JD standard's note is refused" do
    standard = RfqStandard.create!(code: "JDM A1", prefix: "JDM", status: "pending")
    @drawing.drawing_standards.create!(rfq_standard: standard, reference: "JDM A1")
    assert_match(/no requirement note/, Rfqs::SupplierPack.new(@rfq).problems.join)
  end

  test "a SASH PN carrying the Deere number blocks the pack" do
    @line.update!(sash_pn: "N182059X")
    assert_raises(Rfqs::SupplierPack::Blocked) { Rfqs::SupplierPack.new(@rfq).tempfile }
  end

  test "an NQ part without a SASH PN does not block the pack" do
    make_line(@rfq, quote: "4000002", part: "JXA99999", decision: "nq")
    assert_empty Rfqs::SupplierPack.new(@rfq).problems
  end

  test "the internal pack's 03 Sanitised leaves out an outdated copy" do
    @drawing.update!(downloaded_at: Time.current)
    notes = nil
    buffer = Zip::OutputStream.write_buffer { |zip| notes = Rfqs::Pack.new(@rfq).write_into(zip, prefix: "RFQs") }
    names = Zip::File.open_buffer(buffer.string) { |zip| zip.map(&:name) }
    assert_empty names.grep(%r{03 Sanitised/.+\.pdf})
    assert_match(/left out/, notes.join)
  end

  test "the folder download keeps README.txt under INTERNAL" do
    @drawing.update!(downloaded_at: Time.current)
    file = Rfqs::FolderExport.tempfile([ @rfq ])
    names = zip_names(file)
    assert_includes names, "RFQs/INTERNAL/README.txt"
    assert_not_includes names, "RFQs/README.txt"
  ensure
    file&.close!
  end

  test "email text that names the Deere part, Deere or the RFQ is caught" do
    assert_match(/Deere part number/, Rfqs::SupplierSend.content_problems(@line, [ "see N182059" ]).join)
    assert_match(/names Deere/, Rfqs::SupplierSend.content_problems(@line, [ "John Deere" ]).join)
    assert_match(/RFQ number/, Rfqs::SupplierSend.content_problems(@line, [ "ref 700001" ]).join)
    assert_empty Rfqs::SupplierSend.content_problems(@line, [ "NS950281", "Sweeps" ])
  end

  test "the supplier email goes with only the sanitised drawing" do
    send = record_send
    assert_emails(1) { RfqSupplierMailer.with(vendor: send.vendor, batch: send.batch).request_quote.deliver_now }
    mail = ActionMailer::Base.deliveries.last
    # The only file besides SASH's own logo (shown in the email): the sanitised drawing.
    assert_equal [ "NS950281_A.pdf" ], mail.attachments.map(&:filename) - [ "sash-logo.png" ]
    text = [ mail.subject, mail.text_part&.decoded, mail.html_part&.decoded ].join(" ")
    assert_no_match(/N182059|DEERE|700001/i, text)
  end

  test "a send whose drawing changed before the email goes is taken back, not sent" do
    send = record_send
    @line.update!(sash_pn: "NS111111")
    assert_emails(0) { RfqSupplierMailer.with(vendor: send.vendor, batch: send.batch).request_quote.deliver_now }
    assert_equal 0, RfqSupplierSend.count
  end

  private

  def record_send
    user = User.create!(name: "Tester", email: "tester@example.invalid", role: "admin", password: "Long-enough-pass-123")
    vendor = Vendor.create!(name: "Test Vendor", email: "vendor@example.invalid")
    RfqSupplierSend.create!(rfq_line: @line, vendor: vendor, sent_by: user, sent_at: Time.current, batch: "b1", sash_pn: "NS950281",
                            category: "Sweeps", eau: 10, recipients: vendor.email,
                            files: [ { "drawing_id" => @drawing.id, "name" => "NS950281_A.pdf" } ])
  end
end
