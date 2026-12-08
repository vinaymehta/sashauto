module Ai
  # Generates one cached Dashboard "AI analysis" card in a single model call from pre-computed Dashboard::Stats figures
  # (no SQL agent). Business is one of Business::VIEWS ("dtp", "gmbh", "all") and card is one of DashboardAiSummary::CARDS.
  class DashboardInsight
    def self.call(business:, card:, stats: nil, client: nil)
      new(business: business, card: card, stats: stats, client: client).call
    end

    def initialize(business:, card:, stats: nil, client: nil)
      @business = business.to_s
      @card = card.to_s
      raise ArgumentError, "Unknown business: #{@business}" unless Business::VIEWS.include?(@business)
      raise ArgumentError, "Unknown card: #{@card}" unless DashboardAiSummary::CARDS.include?(@card)

      @stats = stats
      @client = client
    end

    def call
      stats = @stats || Dashboard::Stats.call(@business)
      figures = figures_for(@card, stats)
      res = JsonInsight.complete(system: system_prompt(@card), user: figures.to_json, client: @client)
      data = res[:data]

      summary = data["summary"].to_s.strip
      raise ChatClient::Error, "The AI provider returned an empty summary." if summary.blank?

      points = if @card == "recommended"
        { "actions" => JsonInsight.clean_list(data["actions"] || data["details"], limit: 7) }
      else
        { "details" => JsonInsight.clean_list(data["details"], limit: 8) }
      end

      { summary: summary, points: points, usage: res[:usage], provider: res[:provider], model: res[:model] }
    end

    private

    def figures_for(card, stats)
      money = stats[:money] || {}
      sale = money[:open_sale] || {}
      supplier = money[:open_supplier] || {}
      ytd = money[:ytd_customer_spend] || {}
      overview = stats[:overview] || {}
      kpis = overview[:kpis] || {}
      totals = stats[:totals] || {}
      base = {
        business: Business.label(@business),
        deere_currency: sale[:currency] || "mixed (DTP and GMBH use different currencies)",
        supplier_currency: "INR"
      }

      case card
      when "summary"
        base.merge(
          open_sale: { amount: sale[:amount], orders: sale[:orders], without_price: sale[:without_price] },
          kpis: kpis.slice(:open, :due_30, :overdue, :overdue_partial, :po_coverage, :partial_outbound, :outbound),
          pipeline: trim_pipeline(overview[:pipeline]),
          ageing: Array(overview[:ageing]).map { |a| a.slice(:band, :count, :value) },
          ytd_spend: { amount: ytd[:amount], orders: ytd[:orders], without_price: ytd[:without_price],
                       from: ytd[:from]&.to_s, to: ytd[:to]&.to_s },
          open_supplier_inr: { amount: supplier.dig(:in_inr, :amount), orders: supplier[:orders] },
          top_parts_open: trim_parts(overview[:top_parts], limit: 5)
        )
      when "orders"
        base.merge(
          pipeline: trim_pipeline(overview[:pipeline]),
          kpis: {
            open: kpis[:open], due_30: kpis[:due_30], overdue: kpis[:overdue], overdue_partial: kpis[:overdue_partial],
            po_coverage: { percent: kpis.dig(:po_coverage, :percent), without_po: kpis.dig(:po_coverage, :without_po) },
            partial_outbound: kpis[:partial_outbound], outbound: kpis[:outbound]
          },
          next_shipments: trim_orders(overview[:upcoming], limit: 8),
          top_parts_open: trim_parts(overview[:top_parts], limit: 5)
        )
      when "ageing"
        base.merge(
          ageing_bands_note: "days since Firm Date: red=90+, yellow=60-89, green=30-59, none=under 30 or no Firm Date",
          ageing: Array(overview[:ageing]).map { |a| a.slice(:band, :count, :value) },
          open_total: kpis[:open],
          overdue_not_dispatched: kpis[:overdue],
          overdue_partly_dispatched: kpis[:overdue_partial],
          overdue_upcoming: trim_orders(Array(overview[:upcoming]).select { |o| o[:overdue] }, limit: 5)
        )
      when "vendors"
        base.merge(
          open_supplier: {
            orders: supplier[:orders],
            without_price: supplier[:without_price],
            total_inr: supplier.dig(:in_inr, :amount),
            by_currency: supplier[:by_currency],
            top_vendors_inr: Array(supplier[:by_vendor_inr]).first(5).map do |v|
              { vendor: v[:vendor], amount_inr: v[:amount], foreign: v[:foreign] }
            end
          },
          po_coverage: kpis[:po_coverage],
          top_parts_open: trim_parts(overview[:top_parts], limit: 5)
        )
      when "recommended"
        base.merge(
          open_sale: { amount: sale[:amount], orders: sale[:orders], without_price: sale[:without_price] },
          ytd_spend: { amount: ytd[:amount], orders: ytd[:orders] },
          kpis: {
            open: kpis[:open], due_30: kpis[:due_30], overdue: kpis[:overdue], overdue_partial: kpis[:overdue_partial],
            po_coverage_percent: kpis.dig(:po_coverage, :percent), without_po: kpis.dig(:po_coverage, :without_po),
            partial_outbound: kpis[:partial_outbound], outbound: kpis[:outbound]
          },
          pipeline: trim_pipeline(overview[:pipeline]),
          ageing: Array(overview[:ageing]).map { |a| a.slice(:band, :count, :value) },
          open_supplier: {
            orders: supplier[:orders], without_price: supplier[:without_price], total_inr: supplier.dig(:in_inr, :amount),
            top_vendors_inr: Array(supplier[:by_vendor_inr]).first(5).map { |v| { vendor: v[:vendor], amount_inr: v[:amount] } }
          },
          top_parts_open: trim_parts(overview[:top_parts], limit: 5),
          overdue_upcoming: trim_orders(Array(overview[:upcoming]).select { |o| o[:overdue] }, limit: 5),
          open_product_conflicts: totals[:open_conflicts]
        )
      end
    end

    def trim_pipeline(items)
      Array(items).map { |p| p.slice(:status, :count, :value) }
    end

    def trim_parts(items, limit:)
      Array(items).first(limit).map { |p| { part: p[:part_number], orders: p[:orders], qty: p[:qty], value: p[:value] } }
    end

    def trim_orders(items, limit:)
      Array(items).first(limit).map do |o|
        { po: "#{o[:po_number]}/#{o[:po_line_number]}", part: o[:part_number], ship_date: o[:ship_date]&.to_s,
          qty: o[:qty], value: o[:value], status: o[:status], has_po: o[:po], overdue: o[:overdue] }
      end
    end

    def system_prompt(card)
      role = "You are a concise supply-chain analyst for SASH Autotech (John Deere supplier: DTP US and GMBH Faridabad)."
      rules = "Analyse ONLY the JSON figures provided. Every number and entity must match the JSON; never invent figures. " \
              "Format all numbers cleanly with thousand separators and the given currency (e.g. $1,549,770.51 or 1,549,770.51 EUR, INR totals as ₹63,028,354.71; do not assume USD when deere_currency is mixed). " \
              "Do NOT frame bullets as strengths/weaknesses. Plain text strings only (no markdown, no footers like 'Data and filters used' or 'Needs action')."

      if card == "recommended"
        <<~TEXT.squish
          #{role} #{rules}
          Reply with ONLY valid JSON (no markdown fences):
          {"summary":"1-2 crisp sentences on overall priorities","actions":["5-7 concrete, prioritized action items with formatted figures, POs/parts/vendors"]}
        TEXT
      else
        area = DashboardAiSummary::TITLES.fetch(card)
        <<~TEXT.squish
          #{role} Give a factual, detailed breakdown of the "#{area}" Dashboard area. #{rules}
          Reply with ONLY valid JSON (no markdown fences):
          {"summary":"2-3 crisp sentences summarizing this area","details":["5-8 detailed bullet points breaking down exact metrics, pipeline/ageing/vendor splits, top parts or shipments, and overdue/un-PO'd exposure"]}
        TEXT
      end
    end
  end
end
