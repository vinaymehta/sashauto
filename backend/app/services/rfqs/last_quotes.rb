module Rfqs
  # Our last quote of the exact same Deere part (client feedback 22 Dec 2026, point 12): Deere sends a part again in new
  # RFQs, so the working sheet shows what SASH quoted it at before. The same part = the same Deere PN letters and digits
  # (SashPartNumber.bare: "JXRE 321692" = "jxre-321692"); no matching of similar parts.
  #
  # A quote = a part (still listed) on ANOTHER RFQ with SASH's Price typed in (sash_price) and not NQ; the latest by when the Price was
  # typed (sash_entered_at, else the part's updated_at). Its currency is the RFQ line's quote currency from JDSN (USD when
  # not given); the supplier is the quoted supplier picked on that sheet (blank when not picked).
  #
  #   Rfqs::LastQuotes.call(lines)   # => { line id => { price:, currency:, date:, rfq_id:, rfq_number:, quote_number:, vendor_id:, vendor_name: } }
  module LastQuotes
    BARE = "regexp_replace(upper(rfq_lines.part_number), '[^A-Z0-9]', '', 'g')".freeze

    module_function

    def call(lines)
      by_bare = lines.select { |l| SashPartNumber.bare(l.part_number).present? }.group_by { |l| SashPartNumber.bare(l.part_number) }
      return {} if by_bare.empty?

      quotes = RfqLine.listed.where("#{BARE} IN (?)", by_bare.keys).where.not(sash_price: nil)
                      .where("rfq_lines.decision IS NULL OR rfq_lines.decision <> 'nq'")
                      .includes(:rfq, :quoted_vendor)
                      .order(Arel.sql("COALESCE(rfq_lines.sash_entered_at, rfq_lines.updated_at) DESC, rfq_lines.id DESC")).to_a
      by_bare.each_with_object({}) do |(bare, own), result|
        own.each do |line|
          last = quotes.find { |q| q.rfq_id != line.rfq_id && SashPartNumber.bare(q.part_number) == bare }
          result[line.id] = json(last) if last
        end
      end
    end

    def json(quote)
      { price: quote.sash_price, currency: currency(quote), date: (quote.sash_entered_at || quote.updated_at),
        rfq_id: quote.rfq_id, rfq_number: quote.rfq.rfq_number, quote_number: quote.quote_number,
        vendor_id: quote.quoted_vendor_id, vendor_name: quote.quoted_vendor&.name }
    end

    # The currency Deere asked the quote in (Quote Line Items "Currency", or the pop-up's "Input Currency").
    def currency(line)
      code = line.line_data["Currency"].presence || line.line_data["Currency *"].presence
      return code.to_s.strip.upcase.first(3) if code.to_s.strip.match?(/\A[A-Za-z]{3}\z/)

      input = line.popup_data["Input Currency"].to_s
      return "USD" if input.blank? || input.match?(/US\s*Dollar/i)

      input.strip
    end
  end
end
