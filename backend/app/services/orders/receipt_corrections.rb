module Orders
  # Deere's own errors in the Cumulative Receipt Qty of its order files, taken out wherever the app reads it
  # (Orders::LineFigures#deere_receipts, Orders::PartLedger).
  #
  # DTP, 19 Aug 2026: Deere added that day's receipts of 7 PO lines twice (1,716 pcs that never arrived). Each line's
  # Last Receipt Qty and the SASH Inc invoices show one receipt; the cumulative rose by twice it (JXRE54029: Last
  # Receipt 487 on 19 Aug, cumulative 974, one SASH Inc invoice of 487). Every later file still carries the extra Qty,
  # so it showed goods still in transit as delivered and their Balance as still to dispatch.
  module ReceiptCorrections
    SINCE = Date.new(2026, 8, 19)
    # [business, PO, Part, PO Line] => Qty Deere counted twice.
    DOUBLED = {
      [ "dtp", "5500931319", "JXAA4295R", "00010" ] => 500,
      [ "dtp", "5500910984", "JXRE54029", "00010" ] => 487,
      [ "dtp", "5500910962", "JXAH92518", "00010" ] => 250,
      [ "dtp", "5500922580", "JXRE530194", "00010" ] => 150,
      [ "dtp", "5500910946", "JXRE545573", "00010" ] => 150,
      [ "dtp", "5500919521", "JXAH205909", "00010" ] => 149,
      [ "dtp", "5500910953", "JXDZ128224", "00010" ] => 30
    }.transform_values { |qty| BigDecimal(qty) }.freeze

    # Deere's Cumulative Receipt Qty `qty` of a PO line in a file whose Last Receipt Date is `last_receipt`, without
    # what Deere counted twice (only once that receipt is in the file).
    def self.call(qty, business:, po_number:, part_number:, po_line_number:, last_receipt:)
      extra = DOUBLED[[ business, po_number, part_number, po_line_number ]]
      return qty unless extra && qty && last_receipt && last_receipt.to_date >= SINCE

      [ qty - extra, 0.to_d ].max
    end
  end
end
