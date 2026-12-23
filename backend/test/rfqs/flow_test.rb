require "test_helper"
require "zip"
require "open3"

# The whole RFQ flow on one real RFQ's files (724352: its JDSN dump, Quote Line Items and the drawing of JXM125661),
# copied from the development database into tmp/test_fixtures (git-ignored, never committed): dump → details → SASH PN
# → sanitise → working sheet → packs → supplier email → Quote / NQ → archive → reopen. The JDSN read itself is given
# as made-up portal output; nothing goes to Deere, JDSN, the shop or Sidekiq (test_helper blocks it).
class RfqFlowTest < ActiveSupport::TestCase
  FIXTURES = Rails.root.join("tmp/test_fixtures")
  DRAWING = "jxm125661_A.2 (1).pdf".freeze

  setup do
    skip "no real RFQ files in tmp/test_fixtures" unless FIXTURES.join("dump_india.xlsx").exist?
    @dir = Dir.mktmpdir("flow")
    RfqCommodity.create!(letter: "T", name: "Belts", keywords: %w[BELT])
    @user = make_user
  end

  teardown { FileUtils.remove_entry(@dir) if @dir }

  def copy(name, as: name)
    File.join(@dir, as).tap { |path| FileUtils.cp(FIXTURES.join(name), path) }
  end

  def pdf_text(data)
    path = File.join(@dir, "check-#{SecureRandom.hex(3)}.pdf")
    File.binwrite(path, data)
    [ Open3.capture3("pdftotext", path, "-").first, Open3.capture3("pdfinfo", path).first ]
  end

  test "the whole flow keeps Deere's data internal and every rule holds" do
    # 1. Part A: the India dump.
    dump = Rfqs::DumpImport.call(path: copy("dump_india.xlsx"), filename: "dump.xlsx", entity: "india", source: "jdsn")
    assert_operator dump.rfqs_count, :>, 10
    rfq = Rfq.find_by!(entity: "india", rfq_number: "724352")
    rfq.update!(due_date: Date.new(2027, 1, 20))

    # 2. Part B: the grid showed only one of the two quote lines; the file lists both.
    items = Dir[FIXTURES.join("line_items_724352.*")].first
    details = { line_items_path: copy(File.basename(items)),
                lines: [ { quote_number: "4784968", fields: { "Part Number, Rev, Description" => "JXM125661, A, BELT, S/T AUGER DRIVE 2R3V" },
                           attachments: [ { name: DRAWING, path: copy(DRAWING.tr(" ", "_"), as: DRAWING) } ] } ] }
    Rfqs::DetailsImport.call(rfq, details)
    rfq.reload
    assert_equal %w[4784968 4784969], rfq.lines.listed.order(:quote_number).pluck(:quote_number), "the unread line is kept from the file"
    assert Rfqs::DetailsImport.incomplete?(rfq), "the RFQ is marked to be read again"
    assert_includes RfqSync.not_read.map { |r| r[:rfq_number] }, "724352"

    # 3. Part E: the SASH PN by the rule (belt: T), never the Deere number.
    line = rfq.lines.find_by!(quote_number: "4784968")
    assert_equal "MT166521", line.sash_pn
    assert_nil SashPartNumber.problem(line.sash_pn, line.part_number)

    # 4. Part F: prepared and sanitised automatically (the shop lookup is blocked in tests and only logged).
    RfqPrepareJob.perform_now([ rfq.id ])
    drawing = line.drawings.sole
    assert_equal "ready", drawing.reload.sanitise_status, "sanitise warnings: #{drawing.sanitise_warnings.inspect}"
    assert_equal "MT166521_A.pdf", drawing.sanitised_filename
    text, info = pdf_text(drawing.sanitised_file.download)
    assert_includes text.gsub(/\s/, ""), "MT166521"
    assert_no_match(/JXM125661|M125661|DEERE|JOHN/i, text)
    assert_no_match(/^(Title|Author|Creator|Producer):[ \t]*\S/, info)

    # 5. The working sheet (internal) and the full pack: originals only under INTERNAL, the clean copy in 03 Sanitised.
    assert Rfqs::WorkingSheetExport.call(rfq).bytesize.positive?
    file = Rfqs::FolderExport.tempfile([ rfq ])
    names = Zip::File.open(file.path) { |zip| zip.map(&:name) }
    file.close!
    originals = names.grep(/\.pdf\z/i).reject { |n| n.include?("03 Sanitised/") }
    assert originals.all? { |n| n.include?("/INTERNAL/") }, originals.inspect
    assert_includes names.grep(%r{03 Sanitised/}), "RFQs/John Deere (JDSN)/RFQ 724352/03 Sanitised/MT166521_A.pdf"

    # 6. The Supplier pack: only the clean copy (the other part has no drawing: left out, not a blocker).
    pack = Rfqs::SupplierPack.new(rfq)
    assert_empty pack.problems
    zip = pack.tempfile
    assert_equal [ "MT166521_A.pdf" ], Zip::File.open(zip.path) { |z| z.map(&:name) }
    zip.close!

    # 7. Send to a supplier: one email, the clean drawing only, no Deere number, name or RFQ number.
    vendor = Vendor.create!(name: "Belt Maker", email: "belts@example.invalid")
    Rfqs::SupplierSend.new(rfq, [ { vendor_id: vendor.id, line_ids: [ line.id ] } ], user: @user).call
    perform_enqueued_jobs(only: ActionMailer::MailDeliveryJob)
    mail = ActionMailer::Base.deliveries.sole
    assert_equal [ "MT166521_A.pdf" ], mail.attachments.map(&:filename) - [ "sash-logo.png" ]
    assert_no_match(/JXM125661|M125661|DEERE|724352/i, [ mail.subject, mail.text_part&.decoded, mail.html_part&.decoded ].join(" "))
    assert_equal 1, RfqSupplierSend.count

    # 8. Quote / NQ: the quote went to Deere with a price on the belt; after the due date at Deere the job archives it.
    line.update!(sash_price: 4.5)
    rfq.update!(quote_submitted: true, quote_submitted_at: Time.current)
    travel_to Time.find_zone("Asia/Kolkata").parse("2027-01-21 09:00") do
      assert_equal Date.new(2027, 1, 20), Rfq.deere_today, "09:00 IST on the 21st is still the 20th at Deere"
      Rfqs::DecisionReminderJob.perform_now
      assert_nil rfq.reload.archived_at, "not archived while Deere still takes the quote"
    end
    travel_to Time.find_zone("Asia/Kolkata").parse("2027-01-22 09:00") do
      Rfqs::DecisionReminderJob.perform_now
    end
    rfq.reload
    assert rfq.archived_at
    assert_equal [ "quote", true ], [ line.reload.decision, line.decision_auto ]
    assert_equal "nq", rfq.lines.find_by!(quote_number: "4784969").decision

    # 9. The same part in a later RFQ: same SASH PN, last quote shown.
    later = make_rfq(number: "799999", entity: "india")
    again = make_line(later, quote: "4999999", part: "JXM125661", description: "BELT, S/T AUGER DRIVE 2R3V")
    Rfqs::SashNumbers.call([ again ])
    assert_equal "MT166521", again.reload.sash_pn
    assert_equal BigDecimal("4.5"), Rfqs::LastQuotes.call([ again ])[again.id][:price]

    # 10. Deere moves the due date out: the RFQ comes back, its automatic decisions taken back.
    rfq.update!(due_date: Date.new(2027, 3, 1))
    travel_to(Time.find_zone("Asia/Kolkata").parse("2027-01-22 10:00")) { Rfqs::Decisions.reopen_moved }
    assert_nil rfq.reload.archived_at
    assert_nil line.reload.decision

    # 11. Deere replaces the drawing under the same name: the old clean copy goes and nothing can be sent until it is
    # sanitised again.
    changed = File.join(@dir, "changed.pdf")
    File.binwrite(changed, File.binread(FIXTURES.join(DRAWING.tr(" ", "_"))) + "\n% revision B\n")
    Rfqs::DetailsImport.call(rfq, { lines: [ { quote_number: "4784968", fields: {}, attachments: [ { name: DRAWING, path: changed } ] } ] })
    assert_equal "none", drawing.reload.sanitise_status
    assert_not drawing.sanitised_file.attached?
    assert_raises(Rfqs::SupplierPack::Blocked) { Rfqs::SupplierPack.new(rfq).tempfile }
  end
end
