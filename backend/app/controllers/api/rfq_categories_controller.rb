module Api
  # Part categories of the RFQ tracker (point 8 of the client feedback; RFQs page → Part categories, or "Add a new
  # category" in an RFQ's Part category dropdown): list, add, rename, change the words that pick it, remove (not one an
  # RFQ has). A rename renames it on every RFQ that has it. Every change is audited. Users with RFQ access only.
  class RfqCategoriesController < ApplicationController
    before_action { render_error("Not found.", :not_found) unless current_user&.rfq_access? }

    def index
      used = Rfq.where.not(part_category: nil).group("lower(part_category)").count
      render json: { data: RfqCategory.ordered.map { |c| json(c, used[c.name.downcase].to_i) } }
    end

    def create
      save(RfqCategory.new, "rfq.category_added")
    end

    def update
      category = RfqCategory.find(params[:id])
      before = category.name
      save(category, "rfq.category_changed", from: before) do
        Rfq.where("lower(part_category) = lower(?)", before).update_all(part_category: category.name, updated_at: Time.current) if before != category.name
      end
    end

    def destroy
      category = RfqCategory.find(params[:id])
      used = category.used
      return render_error("#{category.name} is the category of #{used} RFQ#{'s' unless used == 1}: pick another one there first.", :unprocessable_content) if used.positive?

      category.destroy!
      audit("rfq.category_removed", name: category.name)
      head :no_content
    end

    private

    # Saves the name and words given; `renamed` runs in the same transaction (the RFQs that have it).
    def save(category, action, **extra, &renamed)
      category.name = params[:name] if params.key?(:name)
      category.keywords = params[:keywords].is_a?(Array) ? params[:keywords] : params[:keywords].to_s.split(",") if params.key?(:keywords)
      saved = RfqCategory.transaction { category.save.tap { |ok| renamed&.call if ok } }
      return render_error(category.errors.full_messages.to_sentence, :unprocessable_content) unless saved

      audit(action, name: category.name, keywords: category.keywords, **extra)
      render json: { data: json(category, category.used) }
    rescue ActiveRecord::RecordNotUnique
      render_error("There is a category with this name already.", :unprocessable_content)
    end

    def json(category, used)
      { id: category.id, name: category.name, keywords: category.keywords, used: used }
    end
  end
end
