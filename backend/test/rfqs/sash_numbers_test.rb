require "test_helper"

# A SASH PN is what suppliers see: it must never show the Deere number, two Deere parts never share one, and a number
# once given stays.
class SashNumbersTest < ActiveSupport::TestCase
  setup do
    RfqCommodity.create!(letter: "S", name: "Sweeps", keywords: %w[SWEEP])
    @rfq = make_rfq
  end

  test "a SASH PN that is or carries the Deere number is refused, with or without JX" do
    assert_match(/same as the Deere/, SashPartNumber.problem("JXRE321692", "JXRE321692"))
    assert_match(/carries/, SashPartNumber.problem("RE321692", "JXRE321692"))
    assert_match(/carries/, SashPartNumber.problem("SA-R114282", "JXR114282"))
    assert_nil SashPartNumber.problem("ERD296123", "JXRE321692")
    assert_nil SashPartNumber.problem("NS950281", "JXN182059")
  end

  test "the rule: letters reversed, commodity letter, digits reversed" do
    assert_equal "NS950281", Rfqs::SashNumbers.generate("JXN182059", "S")
    assert_equal "HAB909502", Rfqs::SashNumbers.generate("JXAH205909", "B")
  end

  test "a keyword with a dash matches the description" do
    RfqCommodity.create!(letter: "R", name: "Rings", keywords: %w[O-RING])
    assert_equal [ "R", [ "R" ] ], Rfqs::SashNumbers.new.commodity_for("O-RING, 25 MM")
  end

  test "a description that fits two letters gets no number" do
    RfqCommodity.create!(letter: "H", name: "Hardware", keywords: %w[BOLT])
    RfqCommodity.create!(letter: "D", name: "Discs", keywords: %w[DISK])
    line = make_line(@rfq, part: "JXN164595", description: "BOLT DOUBLE DISK")
    Rfqs::SashNumbers.call([ line ])
    assert_nil line.reload.sash_pn
    assert_match(/choose one/, line.sash_pn_note)
  end

  test "a number once given stays when the commodity keywords change" do
    RfqCommodity.create!(letter: "B", name: "Blades", keywords: %w[BLADE])
    line = make_line(@rfq, part: "JXAH205909", description: "MOWER BLADE")
    Rfqs::SashNumbers.call([ line ])
    assert_equal "HAB909502", line.reload.sash_pn

    RfqCommodity.create!(letter: "M", name: "Mowers", keywords: %w[MOWER])
    Rfqs::SashNumbers.call([ line.reload ])
    assert_equal "HAB909502", line.reload.sash_pn
  end

  test "Products' SASH part is used" do
    make_product("JXA22628", "SA-2015")
    line = make_line(@rfq, part: "JXA22628")
    Rfqs::SashNumbers.call([ line ])
    assert_equal [ "SA-2015", "product" ], [ line.reload.sash_pn, line.sash_pn_source ]
  end

  test "Products' SASH part that carries the Deere number is not used" do
    make_product("JXR114282", "R114282")
    line = make_line(@rfq, part: "JXR114282")
    Rfqs::SashNumbers.call([ line ])
    assert_equal "RS282411", line.reload.sash_pn
    assert_match(/Not taken from Products/, line.sash_pn_note)
  end

  test "Products' SASH part given to two Deere parts is not used" do
    make_product("JXRE546906", "SA-3380")
    make_product("JXDZ128224", "SA-3380")
    line = make_line(@rfq, part: "JXRE546906")
    Rfqs::SashNumbers.call([ line ])
    assert_not_equal "SA-3380", line.reload.sash_pn
    assert_match(/also the SASH PN of JXDZ128224/, line.sash_pn_note)
  end

  test "a repeat part keeps the number typed by hand on an earlier RFQ" do
    make_line(@rfq, part: "JXN182059", sash_pn: "SAX-100", sash_pn_source: "manual")
    later = make_rfq(number: "700002")
    line = make_line(later, quote: "4000009", part: "JXN182059")
    Rfqs::SashNumbers.call([ line ])
    assert_equal [ "SAX-100", "manual" ], [ line.reload.sash_pn, line.sash_pn_source ]
  end

  test "a number already given to another part is found as taken" do
    make_line(@rfq, part: "JXN182059", sash_pn: "NS950281", sash_pn_source: "rule")
    assert_match(/JXN182059/, Rfqs::SashNumbers.taken_by("NS-950281", "JXA11111"))
    assert_nil Rfqs::SashNumbers.taken_by("NS950281", "JXN182059")
  end

  test "a letter chosen on the part goes before a number typed on another RFQ" do
    RfqCommodity.create!(letter: "T", name: "Belts", keywords: %w[BELT])
    make_line(@rfq, part: "JXN182059", sash_pn: "SAX-100", sash_pn_source: "manual")
    later = make_rfq(number: "700002")
    line = make_line(later, quote: "4000009", part: "JXN182059", commodity_letter: "T", commodity_manual: true)
    Rfqs::SashNumbers.call([ line ])
    assert_equal [ "NT950281", "rule" ], [ line.reload.sash_pn, line.sash_pn_source ]
  end

  test "a copied number is never copied on, so clearing the typed one is not undone" do
    typed = make_line(@rfq, part: "JXN182059", sash_pn: "SAX-100", sash_pn_source: "manual")
    copy = make_line(make_rfq(number: "700002"), quote: "4000009", part: "JXN182059")
    Rfqs::SashNumbers.call([ copy ])
    assert copy.reload.sash_pn_copied
    typed.update!(sash_pn: nil, sash_pn_source: nil) # cleared: worked out again
    Rfqs::SashNumbers.call([ typed ])
    assert_equal [ "NS950281", "rule" ], [ typed.reload.sash_pn, typed.sash_pn_source ]
  end

  test "a number made with a chosen letter on a sanitised drawing stays when a number is typed for the part later" do
    RfqCommodity.create!(letter: "T", name: "Belts", keywords: %w[BELT])
    line = make_line(@rfq, part: "JXN182059", commodity_letter: "T", commodity_manual: true)
    Rfqs::SashNumbers.call([ line ])
    make_drawing(line, sanitised: "NT950281_A.pdf")
    make_line(make_rfq(number: "700002"), quote: "4000009", part: "JXN182059", sash_pn: "SAX-200", sash_pn_source: "manual")
    Rfqs::SashNumbers.call([ line.reload ])
    assert_equal "NT950281", line.reload.sash_pn
  end
end
