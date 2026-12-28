module Api
  # Commodity letters for new SASH part numbers (SOP Part E; RFQs page → Commodity letters): list, add, change, remove
  # (not a letter some part's SASH PN is built with). After a change every open RFQ's parts get their SASH PN worked out
  # again (a part that fitted no letter may fit the new one). Users with RFQ access only, as the RFQs page.
  class RfqCommoditiesController < ApplicationController
    before_action { render_error("Not found.", :not_found) unless current_user&.rfq_access? }

    def index
      used = RfqLine.where.not(commodity_letter: nil).group(:commodity_letter).count
      render json: { data: RfqCommodity.order(:letter).map { |c| json(c, used[c.letter].to_i) } }
    end

    def create
      save(RfqCommodity.new, "rfq.commodity_added")
    end

    def update
      commodity = RfqCommodity.find(params[:id])
      if params.key?(:letter) && params[:letter].to_s.upcase != commodity.letter && commodity.in_use?
        return render_error("#{commodity.letter} is used in SASH part numbers: it cannot be changed. Add a new letter instead.", :unprocessable_content)
      end

      save(commodity, "rfq.commodity_changed")
    end

    def destroy
      commodity = RfqCommodity.find(params[:id])
      return render_error("#{commodity.letter} is used in SASH part numbers: it cannot be removed.", :unprocessable_content) if commodity.in_use?

      commodity.destroy!
      audit("rfq.commodity_removed", letter: commodity.letter, name: commodity.name)
      recompute
      head :no_content
    end

    private

    def save(commodity, action)
      commodity.assign_attributes(params.permit(:letter, :name).to_h)
      commodity.keywords = params[:keywords].is_a?(Array) ? params[:keywords] : params[:keywords].to_s.split(",") if params.key?(:keywords)
      return render_error(commodity.errors.full_messages.to_sentence, :unprocessable_content) unless commodity.save

      audit(action, letter: commodity.letter, name: commodity.name, keywords: commodity.keywords)
      recompute
      render json: { data: json(commodity, RfqLine.where(commodity_letter: commodity.letter).count) }
    rescue ActiveRecord::RecordNotUnique
      render_error("There is a commodity with this letter already.", :unprocessable_content)
    end

    def recompute
      Rfqs::SashNumbers.call(RfqLine.listed.joins(:rfq).where(rfqs: { open: true }).to_a)
      Vendors::CommodityFill.call # vendors' commodity letters found in their parts' descriptions
    end

    def json(commodity, used)
      { id: commodity.id, letter: commodity.letter, name: commodity.name, keywords: commodity.keywords, used: used }
    end
  end
end
