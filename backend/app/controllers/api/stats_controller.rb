module Api
  class StatsController < ApplicationController
    before_action :require_assistant, only: %i[ai_summary refresh_ai_summary]
    rate_limit to: 60, within: 1.hour, only: :refresh_ai_summary, store: RATE_LIMIT_STORE, by: -> { current_user.id },
               with: -> { render_error "Too many AI refresh requests. Try again in a while.", :too_many_requests }

    def show
      render json: Dashboard::Stats.call(current_business)
    end

    # GET /api/stats/ai_summary: the 5 cached "AI analysis" cards for current_business.
    def ai_summary
      rows = DashboardAiSummary.where(business: current_business).index_by(&:card)
      cards = DashboardAiSummary::CARDS.map do |card|
        row = rows[card]
        {
          card: card,
          title: DashboardAiSummary::TITLES.fetch(card),
          status: row&.status || "pending",
          summary: row&.summary,
          points: row&.points || {},
          error: row&.failed? ? row.error : nil,
          generated_at: row&.generated_at
        }
      end
      render json: { cards: cards, generated_at: rows.values.filter_map(&:generated_at).max }
    end

    # POST /api/stats/ai_summary: marks the business's cards (or one `card`) running and queues Dashboard::AiSummaryJob.
    def refresh_ai_summary
      card = params[:card].presence
      return render_error("Unknown AI analysis card.", :unprocessable_content) if card && !DashboardAiSummary::CARDS.include?(card)

      cards = card ? [ card ] : DashboardAiSummary::CARDS
      DashboardAiSummary.mark_running!(current_business, cards)
      Dashboard::AiSummaryJob.perform_later(current_business, card)
      audit("dashboard.ai_summary_refreshed", business: current_business, card: card || "all")
      render json: { status: "running" }
    end

    # The open vendor POs behind the Dashboard's Total Open Value (Supplier), one row each (Dashboard::Money#supplier_rows).
    def supplier_orders
      calc = money
      rows = calc.supplier_rows
      # One vendor's POs (the Dashboard's vendor chart).
      rows = rows.select { |r| r[:vendor_id] == params[:vendor_id].to_i } if params[:vendor_id].present?
      found, page, meta = search_sort_page(rows, search: %i[number vendor part_number description po_number price_source], numeric: %i[qty price value],
                                                 default_sort: "value")
      # Totals of the POs found (all pages): per currency, and in rupees as the card shows them.
      by_currency = found.select { |r| r[:value] }.group_by { |r| r[:currency] }
                         .map { |c, l| { currency: c, amount: l.sum { |r| r[:value] }.round(2).to_s("F") } }.sort_by { |t| -t[:amount].to_d }
      render json: { data: with_images(page.map { |r| r.merge(qty: Serializers.qty(r[:qty]), po_qty: Serializers.qty(r[:po_qty]), received_qty: Serializers.qty(r[:received_qty]),
                                                              price: r[:price]&.to_s("F"), value: r[:value]&.round(2)&.to_s("F")) }),
                     meta: meta, totals: { qty: Serializers.qty(found.sum(0.to_d) { |r| r[:qty].to_d }), by_currency: by_currency,
                                           in_inr: calc.inr_total(found) } }
    end

    # The deliveries behind the Dashboard's YTD Customer Spend (Dashboard::Money#ytd_rows).
    def ytd_orders
      found, page, meta = search_sort_page(money.ytd_rows, search: %i[part_number description po_number file], numeric: %i[qty price value],
                                                 default_sort: "value")
      # Totals of the unrounded values of the rows found, as the card adds them up.
      totals = { qty: Serializers.qty(found.sum(0.to_d) { |r| r[:qty].to_d }), value: found.sum(0.to_d) { |r| r[:value] || 0 }.round(2).to_s("F") }
      render json: { data: with_images(page.map { |r| r.merge(qty: Serializers.qty(r[:qty]), price: r[:price]&.to_s("F"), value: r[:value]&.round(2)&.to_s("F")) }),
                     meta: meta, totals: totals,
                     currency: Dashboard::Overview.new(today, current_business).currency }
    end

    private

    # Rows with their part's photos (thumbnails).
    def with_images(rows)
      images = Serializers.part_images(rows.map { |r| r[:part_number] })
      rows.map { |r| r.merge(images[r[:part_number]] || { image_url: nil, images: [] }) }
    end

    def today
      Time.find_zone!(AppConfig.ageing_time_zone).today
    end

    def money
      Dashboard::Money.new(today, Dashboard::Overview.new(today, current_business))
    end
  end
end
