module Rfqs
  # SASH's Price on the working sheet (SOP Part D) when none was typed in: the part's price on its latest invoice of the
  # RFQ's own entity (an Inc RFQ: SASH Inc's invoice to Deere; an India RFQ: SASH India's), else the Product table's
  # Customer Price, else the other entity's latest invoice. The other entity's price is not the one Deere pays this
  # entity (SASH India's invoice prices run 25 to 30% under SASH Inc's), so it comes last. Without an entity: Inc, India,
  # then Products. Prices per piece, as on the invoices: the Customer Price is Deere's Unit Price per 100 pcs
  # (Products::SyncFromUpload), so it is divided by 100. The working sheet marks a Price taken from here (a comment).
  #
  #   Rfqs::SashPrice.call(%w[JXN283804], entity: "inc")
  #   # => { "JXN283804" => { price: 10.55, source: "invoice", invoice: "EX/26-27/012", invoice_date: Date, kind: "inc" } }
  class SashPrice
    KIND_ORDER = %w[inc india].freeze

    def self.call(part_numbers, entity: nil)
      new(part_numbers, entity).call
    end

    def initialize(part_numbers, entity = nil)
      @parts = Array(part_numbers).compact.uniq
      @entity = KIND_ORDER.include?(entity.to_s) ? entity.to_s : nil
    end

    # Our current rate of each part (client feedback 25 Dec 2026, point 5): its price on the latest SASH invoice, the
    # RFQ's own entity first, with the customer it was invoiced to; never the Product table. The working sheet shows it
    # beside the Price typed in, internal only (never in anything sent to a supplier).
    #
    #   Rfqs::SashPrice.invoice_rates(%w[JXN283804], entity: "inc")
    #   # => { "JXN283804" => { price:, source: "invoice", invoice:, invoice_date:, kind: "inc", customer: "John Deere (DTP)" } }
    def self.invoice_rates(part_numbers, entity: nil)
      new(part_numbers, entity).invoice_rates
    end

    def invoice_rates
      return {} if @parts.empty?

      first, last = @entity ? [ [ @entity ], KIND_ORDER - [ @entity ] ] : [ KIND_ORDER, [] ]
      found = from_invoices(first)
      from_invoices(last).each { |part, info| found[part] ||= info } if last.any?
      found
    end

    def call
      return {} if @parts.empty?

      first, last = @entity ? [ [ @entity ], KIND_ORDER - [ @entity ] ] : [ KIND_ORDER, [] ]
      found = from_invoices(first)
      Product.where(part_number: @parts - found.keys).where.not(customer_price: nil).pluck(:part_number, :customer_price).each do |part, price|
        found[part] ||= { price: price.to_d / 100, source: "product" }
      end
      from_invoices(last).each { |part, info| found[part] ||= info } if last.any?
      found
    end

    private

    def from_invoices(kinds)
      invoices = Invoice.active.where(kind: kinds)
                        .where("EXISTS (SELECT 1 FROM jsonb_array_elements(lines) l WHERE l->>'part_number' IN (?))", @parts)
                        .order(invoice_date: :desc, id: :desc).to_a
                        .sort_by.with_index { |i, n| [ kinds.index(i.kind) || kinds.size, n ] }
      invoices.each_with_object({}) do |invoice, found|
        Array(invoice.lines).each do |line|
          part = line["part_number"]
          price = line["price"].presence && (BigDecimal(line["price"].to_s) rescue nil)
          next unless @parts.include?(part) && price&.positive? && !found.key?(part)

          found[part] = { price: price, source: "invoice", invoice: invoice.invoice_number, invoice_date: invoice.invoice_date, kind: invoice.kind,
                          customer: customer(invoice) }
        end
      end
    end

    # Who the invoice went to: SASH Inc invoices John Deere (the Deere business it was for: DTP or GMBH), SASH India
    # invoices Lotus Automotive (Invoices::Reader).
    def customer(invoice)
      return "Lotus Automotive" if invoice.kind == "india"

      business = Business::LABELS[invoice.business.to_s]
      business && invoice.business != "all" ? "John Deere (#{business})" : "John Deere"
    end
  end
end
