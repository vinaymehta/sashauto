require "test_helper"
require "zip"

# Saving what the JDSN sync read (Rfqs::DetailsImport), with made-up data only: no browser, no Deere.
class DetailsImportTest < ActiveSupport::TestCase
  setup do
    @rfq = make_rfq
    @dir = Dir.mktmpdir("details-test")
  end

  teardown { FileUtils.remove_entry(@dir) }

  def file(name, body)
    File.join(@dir, name).tap { |path| File.binwrite(path, body) }
  end

  def line_items(*quotes)
    rows = quotes.each_with_index.map { |q, i| "#{q},JXA1000#{i},A,PART #{i},10" }
    file("items.csv", "Quote #,Part #,Rev,Part Description,EAU\n#{rows.join("\n")}\n")
  end

  test "a quote line the file lists but the read missed is kept, and the RFQ is read again" do
    details = { line_items_path: line_items("4000001", "4000002", "4000003"),
                lines: [ { quote_number: "4000001", fields: {}, attachments: [] } ] }
    Rfqs::DetailsImport.call(@rfq, details)
    assert_equal %w[4000001 4000002 4000003], @rfq.lines.listed.order(:quote_number).pluck(:quote_number)
    assert Rfqs::DetailsImport.incomplete?(@rfq.reload)
  end

  test "a drawing that did not download marks the RFQ not fully read" do
    details = { lines: [ { quote_number: "4000001", fields: {}, attachments: [ { name: "a.pdf", error: "timeout" } ] } ] }
    Rfqs::DetailsImport.call(@rfq, details)
    assert Rfqs::DetailsImport.incomplete?(@rfq.reload)
  end

  test "a drawing Deere changed under the same name loses its old sanitised copy" do
    line = make_line(@rfq, sash_pn: "NS950281")
    drawing = make_drawing(line, filename: "a.pdf", sanitised: "NS950281_A.pdf")
    details = { lines: [ { quote_number: line.quote_number, fields: {}, attachments: [ { name: "a.pdf", path: file("a.pdf", "%PDF-1.4 rev B") } ] } ] }
    Rfqs::DetailsImport.call(@rfq, details)
    drawing.reload
    assert_equal "none", drawing.sanitise_status
    assert_not drawing.sanitised_file.attached?
  end

  test "a drawing Deere no longer lists goes" do
    line = make_line(@rfq)
    make_drawing(line, filename: "old.pdf", sanitised: "NS950281_A.pdf")
    details = { lines: [ { quote_number: line.quote_number, fields: {}, attachments: [ { name: "new.pdf", path: file("new.pdf", "%PDF-1.4 new") } ] } ] }
    Rfqs::DetailsImport.call(@rfq, details)
    assert_equal [ "new.pdf" ], line.drawings.reload.map(&:filename)
  end

  test "a zip's PDF is matched to its part with or without JX, never to another part" do
    zip = Rfqs::ZipDrawings.new(@rfq)
    assert zip.send(:match?, "JX03M7297_A.pdf", "JX03M7297")
    assert zip.send(:match?, "R85169_A.pdf", "JXR85169")
    assert_not zip.send(:match?, "A4742R_A.pdf", "JXA4742")
    assert_not zip.send(:match?, "R851690.pdf", "JXR85169")
  end

  test "re-pricing all takes off a shop price the shop no longer has, keeps a typed one" do
    user = User.create!(name: "Tester", email: "tester@example.invalid", role: "admin", password: "Long-enough-pass-123")
    shop = make_line(@rfq, quote: "4000001", online_price: 5, price_source: "deere_shop")
    typed = make_line(@rfq, quote: "4000002", part: "JXA11111", online_price: 7, price_source: "aftermarket", price_entered_by: user)
    finder = Object.new
    def finder.price_for(_part) = nil
    Rfqs::ShopPrice.call([ shop, typed ], all: true, finder: finder)
    assert_nil shop.reload.online_price
    assert_equal 7, typed.reload.online_price
  end

  test "a drawing whose standard has no note yet is held back, not sanitised" do
    line = make_line(@rfq, sash_pn: "NS950281")
    drawing = make_drawing(line)
    standard = RfqStandard.create!(code: "JDM A1", prefix: "JDM", status: "withdrawn")
    ds = drawing.drawing_standards.create!(rfq_standard: standard, reference: "JDM A1")
    sanitise = Rfqs::SanitiseDrawing.new(drawing, by: nil)
    assert_raises(Rfqs::SanitiseDrawing::NotClean) { sanitise.send(:hold_for_missing_notes, [ ds ]) }
    assert_match(/Waiting for the requirement note/, drawing.reload.sanitise_warnings.join)
  end

  def zip_of(entries)
    io = Zip::OutputStream.write_buffer { |z| entries.each { |name, body| z.put_next_entry(name) && z.write(body) } }
    file("drawings.zip", io.string)
  end

  test "a new revision inside a zip replaces the part's PDF and its sanitised copy goes" do
    line = make_line(@rfq, part: "JXN182059", sash_pn: "NS950281")
    fields = { "Part Number, Rev, Description" => "JXN182059, A, SWEEP" }
    read = ->(body) { { lines: [ { quote_number: line.quote_number, fields: fields, attachments: [ { name: "drawings.zip", path: zip_of("N182059_A.pdf" => body) } ] } ] } }
    Rfqs::DetailsImport.call(@rfq, read.("%PDF-1.4 rev A"))
    pdf = line.drawings.find_by!(filename: "N182059_A.pdf")
    attach_pdf(pdf, :sanitised_file, filename: "NS950281_A.pdf", body: "%PDF-1.4 clean")
    pdf.update!(sanitise_status: "ready", sanitised_filename: "NS950281_A.pdf", sanitised_at: Time.current)

    Rfqs::DetailsImport.call(@rfq, read.("%PDF-1.4 rev B"))
    pdf.reload
    assert_equal "%PDF-1.4 rev B", pdf.file.download
    assert_equal "none", pdf.sanitise_status
    assert_not pdf.sanitised_file.attached?
    assert_equal %w[N182059_A.pdf drawings.zip], line.drawings.pluck(:filename).sort
  end

  test "a read that fails keeps the old sanitised copy's file" do
    line = make_line(@rfq, sash_pn: "NS950281")
    drawing = make_drawing(line, filename: "a.pdf", sanitised: "NS950281_A.pdf")
    RfqLine.transaction do
      Rfqs::DetailsImport.unsanitise!(drawing)
      raise ActiveRecord::Rollback
    end
    drawing.reload
    assert_equal "ready", drawing.sanitise_status
    assert_equal "%PDF-1.4 clean", drawing.sanitised_file.download
  end
end
