module Rfqs
  # SASH's Price on the working sheet (SOP Part D) when none was typed in: the part's price on its latest SASH Inc invoice
  # (to Deere), else on its latest SASH India invoice, else the Product table's Customer Price. Prices per piece, as on
  # the invoices: the Customer Price is Deere's Unit Price per 100 pcs (Products::SyncFromUpload), so it is divided by 100.
  #
  #   Rfqs::SashPrice.call(%w[JXN283804])
  #   # => { "JXN283804" => { price: 10.55, source: "invoice", invoice: "EX/26-27/012", invoice_date: Date, kind: "inc" } }
  class SashPrice
    KIND_ORDER = %w[inc india].freeze

    def self.call(part_numbers)
      new(part_numbers).call
    end

    def initialize(part_numbers)
      @parts = Array(part_numbers).compact.uniq
    end

    def call
      return {} if @parts.empty?

      found = from_invoices
      Product.where(part_number: @parts - found.keys).where.not(customer_price: nil).pluck(:part_number, :customer_price).each do |part, price|
        found[part] ||= { price: price.to_d / 100, source: "product" }
      end
      found
    end

    private

    def from_invoices
      invoices = Invoice.active
                        .where("EXISTS (SELECT 1 FROM jsonb_array_elements(lines) l WHERE l->>'part_number' IN (?))", @parts)
                        .order(invoice_date: :desc, id: :desc).to_a
                        .sort_by.with_index { |i, n| [ KIND_ORDER.index(i.kind) || KIND_ORDER.size, n ] }
      invoices.each_with_object({}) do |invoice, found|
        Array(invoice.lines).each do |line|
          part = line["part_number"]
          price = line["price"].presence && (BigDecimal(line["price"].to_s) rescue nil)
          next unless @parts.include?(part) && price&.positive? && !found.key?(part)

          found[part] = { price: price, source: "invoice", invoice: invoice.invoice_number, invoice_date: invoice.invoice_date, kind: invoice.kind }
        end
      end
    end
  end
end
