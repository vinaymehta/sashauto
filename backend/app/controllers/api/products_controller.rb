module Api
  class ProductsController < ApplicationController
    before_action :require_assistant, only: %i[insight refresh_insight]
    rate_limit to: 60, within: 1.hour, only: :refresh_insight, store: RATE_LIMIT_STORE, by: -> { current_user.id },
               with: -> { render_error "Too many AI refresh requests. Try again in a while.", :too_many_requests }

    SORTS = {
      "part_number" => "products.part_number", "commodity_type" => "products.commodity_type",
      "source" => "products.source", "moq" => "products.moq", "updated_at" => "products.updated_at",
      "sash_part" => "products.sash_part", "vendor_part" => "products.vendor_part",
      "description" => "products.description", "weight_kg" => "products.weight_kg"
    }.freeze

    # Part details the SASH team adds or edits by hand (the Part Number never changes: orders match on it). An upload
    # only fills a blank Commodity Type, so an edited one stays.
    DETAILS = %i[description sash_part vendor_part commodity_type].freeze

    VENDOR_COUNT = "(SELECT COUNT(*) FROM vendor_products vp WHERE vp.product_id = products.id)".freeze
    # List filters (each several values, any of them matches): value => SQL condition.
    FILTERS = {
      vendors: { "none" => "#{VENDOR_COUNT} = 0", "one" => "#{VENDOR_COUNT} = 1", "many" => "#{VENDOR_COUNT} > 1" },
      vendor_price: {
        "set" => "EXISTS (SELECT 1 FROM vendor_products vp WHERE vp.product_id = products.id AND vp.price_amount IS NOT NULL)",
        "missing" => "NOT EXISTS (SELECT 1 FROM vendor_products vp WHERE vp.product_id = products.id AND vp.price_amount IS NOT NULL)"
      },
      available: {
        "yes" => "EXISTS (SELECT 1 FROM vendor_products vp WHERE vp.product_id = products.id AND vp.available_qty > 0)",
        "no" => "NOT EXISTS (SELECT 1 FROM vendor_products vp WHERE vp.product_id = products.id AND vp.available_qty > 0)"
      },
      customer_price: { "set" => "products.customer_price IS NOT NULL", "missing" => "products.customer_price IS NULL" },
      moq: { "set" => "products.moq IS NOT NULL", "missing" => "products.moq IS NULL" },
      pack: { "single" => "products.pack_size <= 1", "sets" => "products.pack_size > 1" }
    }.freeze
    NO_COMMODITY = "_none".freeze

    def index
      scope = Product.all
      if params[:q].present?
        q = params[:q].to_s.strip.first(100)
        term = "%#{Product.sanitize_sql_like(q)}%"
        # A part number also without Deere's JX, spaces or dashes (PartNumberSearch).
        scope = scope.where(PartNumberSearch.widen("part_number ILIKE :t OR commodity_type ILIKE :t OR sash_part ILIKE :t OR " \
                                                   "vendor_part ILIKE :t OR description ILIKE :t", %w[part_number sash_part vendor_part], q),
                            t: term, **PartNumberSearch.binds(q))
      end
      scope = scope.where(id: ProductConflict.open.select(:product_id)) if params[:conflicts] == "open"
      scope = scope.where(source: params[:source]) if Product::SOURCES.include?(params[:source])
      scope = filter_by_commodity(scope)
      FILTERS.each { |name, conditions| scope = where_any(scope, name, conditions) }
      scope, sort, direction = apply_sort(scope, SORTS, default: "part_number")

      products, meta = paginate(scope.with_attached_images)
      meta = meta.merge(sort: sort, direction: direction)
      conflicts = ProductConflict.open.includes(:upload_batch).where(product_id: products.map(&:id)).order(:created_at).group_by(&:product_id)
      vendors = VendorProduct.includes(:vendor).where(product_id: products.map(&:id)).group_by(&:product_id)
      render json: { data: products.map { |p| Serializers.product(p, open_conflicts: conflicts.fetch(p.id, []), vendors: vendors.fetch(p.id, [])) },
                     meta: meta, customer_currency: AppConfig.business_currency("dtp"), facets: { commodity_types: Product.where.not(commodity_type: nil).distinct.order(:commodity_type).pluck(:commodity_type) } }
    end

    # GET /api/products/thumbnails?parts=JXAW30717,JXN283804,...
    def thumbnails
      parts = params[:parts].to_s.split(",").map { |p| OrderRows::Normalizer.part_number(p) }.reject(&:blank?).uniq
      products = Product.with_attached_images.where(part_number: parts).index_by(&:part_number)
      data = products.transform_values do |p|
        first_img = p.images.first
        {
          id: p.id,
          part_number: p.part_number,
          images: Serializers.product_images(p),
          image_url: first_img ? "/api/products/#{p.id}/images/#{first_img.id}" : nil
        }
      end
      render json: { data: data }
    end

    # The part panel: the product, the vendors supplying it with each vendor's price, MOQ and Current Inventory, the
    # customer price and the price history (customer and vendor prices, newest first).
    def vendors
      product = Product.find(params[:id])
      items = product.vendor_products.includes(:vendor).joins(:vendor).order("vendors.name")
      history = product.price_changes.includes(:changed_by, :upload_batch).order(created_at: :desc, id: :desc).limit(200)
      render json: { product: Serializers.product(product, open_conflicts: product.product_conflicts.open.includes(:upload_batch)),
                     data: items.map { |vp| Serializers.product_vendor(vp) },
                     customer_price: Serializers.qty(product.customer_price),
                     history: history.map { |change| Serializers.price_change(change) } }
    end

    # A part added by the SASH team (Products → Add part): Part Number, details, pack, MOQ (sets) and customer price,
    # with the vendor that supplies it (required) and that vendor's price per piece and MOQ (pieces).
    def create
      vendor = Vendor.find_by(id: params[:vendor_id])
      return render_error("Choose the vendor that supplies this part.", :unprocessable_content, details: { vendor_id: [ "is required" ] }) unless vendor

      product = Product.new(part_number: params.require(:part_number), commodity_type: params[:commodity_type].presence,
                            source: "manual", created_by: current_user, **details,
                            pack_size: params[:pack_size].presence || 1, moq_sets: params[:moq_sets].presence,
                            customer_price: params[:customer_price].presence)
      product.price_changed_by = current_user
      item = VendorProduct.new(vendor: vendor, price_amount: params[:vendor_price].presence, moq: params[:vendor_moq].presence,
                               price_currency: vendor.currency.presence || "INR")
      item.price_changed_by = current_user
      saved = Product.transaction do
        (product.save && (item.product = product) && item.save) || raise(ActiveRecord::Rollback)
      end
      return render_validation_errors(product.errors.any? ? product : item) unless saved

      audit("product.created", subject: product, part_number: product.part_number, commodity_type: product.commodity_type, vendor_id: vendor.id)
      Vendors::CommodityFill.call(vendor.id) if product.description # the vendor's commodity letters from its parts
      render json: { data: Serializers.product(product) }, status: :created
    rescue ActiveRecord::RecordNotUnique
      render_error "A product with this Part Number already exists.", :unprocessable_content
    end

    # Admins edit the description, SASH / vendor part, pack, MOQ (used for MOQ alerts on the next upload) and customer
    # price. Blank clears a value.
    def update
      product = Product.find(params[:id])
      before = { moq: product.moq&.to_s, moq_sets: product.moq_sets&.to_s, pack_size: product.pack_size,
                 customer_price: product.customer_price&.to_s, discontinued: product.discontinued, **product.slice(*DETAILS).symbolize_keys }
      # MOQ in sets with the pack size (pieces derived), or — from older clients — MOQ in pieces.
      attrs = details
      attrs[:pack_size] = params[:pack_size] if params.key?(:pack_size)
      if params.key?(:moq_sets)
        attrs[:moq_sets] = params[:moq_sets].presence
      elsif params.key?(:moq)
        attrs[:moq] = params[:moq].presence
      end
      # Customer price (Unit Price per 100 pcs), edited by hand; the change goes to the price history.
      attrs[:customer_price] = params[:customer_price].presence if params.key?(:customer_price)
      # Discontinued: no more vendor POs for the part.
      attrs[:discontinued] = ActiveModel::Type::Boolean.new.cast(params[:discontinued]) || false if params.key?(:discontinued)
      product.price_changed_by = current_user
      if product.update(attrs)
        # Its vendors' commodity letters come from their parts' descriptions.
        Vendors::CommodityFill.call(product.vendor_products.select(:vendor_id)) if product.saved_change_to_description?
        audit("product.updated", subject: product, before: before,
                                 after: { moq: product.moq&.to_s, moq_sets: product.moq_sets&.to_s, pack_size: product.pack_size,
                                          customer_price: product.customer_price&.to_s, discontinued: product.discontinued,
                                          **product.slice(*DETAILS).symbolize_keys })
        render json: { data: Serializers.product(product, open_conflicts: product.product_conflicts.open.includes(:upload_batch)) }
      else
        render_validation_errors(product)
      end
    end

    # Products → Order summary of the business shown (Products::OrderSummary): each part's Firm, Addition and Forecast
    # in the file of each day with an upload, newest day first. Optional `from` / `to` (YYYY-MM-DD) limit the days; `q`
    # searches Part Number and Description. Paged by part, or every part at once with `all=1` (Orders → Order summary).
    # One business only: "All" is refused.
    def order_summary
      summary = order_summary_for_request or return
      # Every matching part's row, built once: for the newest day's totals and for the page (or all of them).
      all_rows = summary.rows(summary.entries(params[:q]))
      rows, meta = if params[:all] == "1"
        total = all_rows.size
        [ all_rows, { page: 1, per_page: total, total: total, total_pages: 1, from: total.zero? ? 0 : 1, to: total } ]
      else
        paginate_array(all_rows)
      end
      # The newest shown day over every matching part (not just this page): Firm, Qty added and taken off, parts changed.
      latest = summary.days.any? ? all_rows.map { |row| row.values.first } : []
      # The product of each shown part, to open its panel from the row.
      product_ids = Product.where(part_number: rows.map(&:part_number)).pluck(:part_number, :id).to_h
      added = latest.sum { |(_, addition, _)| [ addition, 0 ].max }
      reduced = latest.sum { |(_, addition, _)| [ addition, 0 ].min }
      render json: {
        latest: summary.days.any? ? { date: summary.days.first.date.iso8601, firm: Serializers.qty(latest.sum(&:first)), added: Serializers.qty(added),
                                      reduced: Serializers.qty(reduced), changed: latest.count { |(_, addition, _)| !addition.zero? },
                                      forecast: Serializers.qty(latest.sum(&:last)) } : nil,
        business: current_business,
        days: summary.days.map { |day| { date: day.date.iso8601, upload_id: day.upload.id, filename: day.upload.original_filename, version: day.upload.version_label } },
        available_dates: summary.all_days.map { |day| { date: day.date.iso8601, filename: day.upload.original_filename, version: day.upload.version_label } },
        first_date: summary.all_days.last&.date&.iso8601, last_date: summary.all_days.first&.date&.iso8601,
        data: rows.map do |row|
          { serial: row.serial, part_number: row.part_number, product_id: product_ids[row.part_number], description: row.description, moq: Serializers.qty(row.moq),
            values: row.values.map { |values| values.map { |qty| Serializers.qty(qty) } } }
        end,
        meta: meta
      }
    end

    # The Order summary as an .xlsx file, laid out like SASH's: the date over each day's three columns, then S No, Part
    # Number, Description, MOQ and Firm / Addition / Forecast per day. Same days and search as the page, every part.
    def order_summary_export
      summary = order_summary_for_request or return
      days = summary.days
      headers = [ [ nil, nil, nil, nil ] + days.flat_map { |day| [ day.date.strftime("%d.%m.%Y"), nil, nil ] },
                  [ "S No", "Part Number", "Description", "MOQ" ] + days.flat_map { [ "Firm", "Addition", "Forecast" ] } ]
      rows = summary.rows(summary.entries(params[:q])).map do |row|
        [ row.serial, row.part_number, row.description, row.moq&.to_d ] + row.values.flatten
      end
      audit("order_summary.exported", business: current_business, parts: rows.size, days: days.size)
      # As in SASH's file: Addition green above 0 and red below 0.
      colors = { signed: days.each_index.map { |i| 4 + (i * 3) + 1 } }
      send_data ExcelExport::XlsxWriter.call(headers, rows, sheet_name: "Order Summary", freeze_columns: 4, colors: colors),
                filename: "#{Business.label(current_business)} - Order Summary #{Date.current.iso8601}.xlsx",
                type: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", disposition: "attachment"
    end

    # GET /api/products/:id/insight: cached one-call AI insight; triggers regeneration if missing or stale.
    def insight
      product = Product.find(params[:id])
      record = PartAiInsight.find_by(part_number: product.part_number)
      if record.nil? || (!record.running? && !record.failed? && record.stale?)
        record = PartAiInsight.upsert_by!(part_number: product.part_number, &:running!)
        Ai::PartInsightJob.perform_later(product.part_number)
      end
      render json: insight_json(product.part_number, record)
    end

    # POST /api/products/:id/insight: forces regeneration of this part's AI insight.
    def refresh_insight
      product = Product.find(params[:id])
      record = PartAiInsight.upsert_by!(part_number: product.part_number, &:running!)
      Ai::PartInsightJob.perform_later(product.part_number)
      audit("product.insight_refreshed", subject: product, part_number: product.part_number)
      render json: insight_json(product.part_number, record)
    end

    private

    def insight_json(part_number, record)
      {
        part_number: part_number,
        status: record.status,
        summary: record.summary,
        points: Array(record.points),
        error: record.failed? ? record.error : nil,
        generated_at: record.generated_at
      }
    end

    # The Order summary of the business shown, with the `from` / `to` days (an unreadable date is ignored); renders an
    # error and returns nil for "All".
    def order_summary_for_request
      if current_business == "all"
        render_error("Choose DTP or GMBH: the order summary is for one business.", :unprocessable_content, code: "business_required")
        return nil
      end
      dates_param = params[:dates].is_a?(Array) ? params[:dates] : params[:dates].to_s.split(",").map(&:strip).reject(&:empty?)
      dates = dates_param.filter_map do |d|
        Date.iso8601(d)
      rescue Date::Error
        nil
      end
      dates_range = %i[from to].to_h do |key|
        [ key, (Date.iso8601(params[key].to_s) if params[key].present?) ]
      rescue Date::Error
        [ key, nil ]
      end
      Products::OrderSummary.new(current_business, dates: dates.presence, **dates_range)
    end

    # Commodity Type filter: the chosen types, "_none" for parts without one.
    def filter_by_commodity(scope)
      types = multi_param(:commodity_type)
      return scope if types.empty?

      values = types - [ NO_COMMODITY ]
      values << nil if types.include?(NO_COMMODITY)
      scope.where(commodity_type: values)
    end

    # The details given in the request (blank clears one).
    def details
      DETAILS.select { |f| params.key?(f) }.to_h { |f| [ f, params[f].to_s.strip.presence ] }
    end

    def render_validation_errors(product)
      render_error product.errors.full_messages.to_sentence, :unprocessable_content, details: product.errors.to_hash
    end
  end
end
