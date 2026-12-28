class ApplicationController < ActionController::Base
  include ActionController::Cookies
  include ActionController::RequestForgeryProtection

  SESSION_LIFETIME = 12.hours
  PER_PAGE_OPTIONS = [ 10, 25, 50, 100 ].freeze
  DEFAULT_PER_PAGE = 100

  protect_from_forgery with: :exception
  before_action :require_login
  before_action :require_password_change_done
  before_action :check_section_access

  rescue_from ActionController::InvalidAuthenticityToken do
    render_error "Your session has expired. Reload the page and try again.", :unprocessable_content, code: "invalid_csrf_token"
  end
  rescue_from ActiveRecord::RecordNotFound do
    render_error "Not found.", :not_found
  end
  rescue_from ActionController::ParameterMissing do |e|
    render_error "Missing parameter: #{e.param}.", :bad_request
  end

  private

  def current_user
    return @current_user if defined?(@current_user)
    @current_user = session_user
  end

  def session_user
    authenticated_at = session[:authenticated_at]
    return nil if session[:user_id].nil? || authenticated_at.nil?
    return nil if Time.zone.at(authenticated_at) < SESSION_LIFETIME.ago
    user = User.active.find_by(id: session[:user_id])
    # A password reset or change signs the account out of every session started before it.
    return nil if user&.password_changed_at && user.password_changed_at.to_i > authenticated_at
    user
  end

  def require_login
    return if current_user
    forget_signed_in
    render_error "Please sign in.", :unauthorized, code: "unauthenticated"
  end

  # Marker cookie read by the frontend's proxy.ts: pages redirect to /login before rendering when it is missing.
  # It carries no identity (the session cookie does); it only says "a sign-in happened in this browser".
  SIGNED_IN_COOKIE = :sash_signed_in

  # Expires with the session (absolute lifetime from sign-in).
  def remember_signed_in
    expires = Time.zone.at(session[:authenticated_at].to_i) + SESSION_LIFETIME
    cookies[SIGNED_IN_COOKIE] = { value: "1", expires: expires, httponly: true, same_site: :lax,
                                  secure: Rails.env.production? && AppConfig.https? }
  end

  def forget_signed_in
    cookies.delete(SIGNED_IN_COOKIE)
  end

  # An account created or reset by an admin signs in with an emailed password and must choose its own before
  # doing anything else. Controllers that stay usable meanwhile (session, password change) skip this.
  def require_password_change_done
    return unless current_user&.must_change_password?
    render_error "Choose a new password to continue.", :forbidden, code: "password_change_required"
  end

  # The section of the app each controller belongs to (User::SECTIONS; several: any of them). Reading (GET) needs view,
  # anything else edit (User#can?). :all = every signed-in user; a controller not listed is for admins only.
  SECTION_OF = {
    "api/sessions" => :all, "api/activity" => :all, "api/help" => :all, # HelpController shows each user their topics
    "api/dashboard" => %w[dashboard], "api/stats" => %w[dashboard],
    "api/orders" => %w[orders], "api/uploads" => %w[orders], "api/manual_orders" => %w[orders], "api/vendor_orders" => %w[orders], "api/purchase_orders" => %w[orders], "api/purchase_issues" => %w[orders],
    "api/order_merges" => %w[orders], "api/order_deliveries" => %w[orders], "api/invoices" => %w[orders],
    "api/products" => %w[products], "api/product_images" => %w[products], "api/available_parts" => %w[products],
    "api/product_conflicts" => %w[products],
    "api/vendors" => %w[vendors], "api/vendor_products" => %w[vendors products], "api/import_issues" => %w[products vendors],
    "api/settings" => %w[settings], "api/portal_sync" => :all, # PortalSyncController checks who (#require_sync_access)
    "api/rfqs" => :all, "api/rfq_commodities" => :all, # check who themselves: users with RFQ access only, admins included
    "api/rfq_suppliers" => :all, "api/rfq_categories" => :all, # RfqSuppliersController, RfqCategoriesController: users with RFQ access only
    "api/assistant" => :all # AssistantController reads only the data the user's sections allow (Ai::Catalog)
  }.freeze
  # Actions that only need view although they are not a GET: a delivery mark is set by the role it belongs to (the
  # Warehouse Manager's inbound / outbound with view of the Orders; OrderDeliveriesController checks the kind); the
  # purchase order preview of Admin Settings saves nothing; invoices are uploaded by role (InvoicesController: the
  # Warehouse Manager's SASH Inc invoices).
  VIEW_ACTIONS = { "api/order_deliveries" => %w[create], "api/settings" => %w[po_preview],
                   "api/invoices" => %w[preview create destroy],
                   "api/stats" => %w[refresh_ai_summary], "api/products" => %w[refresh_insight] }.freeze

  def check_section_access
    return unless current_user
    sections = SECTION_OF[controller_path]
    return if sections == :all || current_user.admin?

    level = request.get? || request.head? || VIEW_ACTIONS[controller_path]&.include?(action_name) ? "view" : "edit"
    return if sections&.any? { |section| current_user.can?(section, level) }

    render_error "You do not have permission to do this.", :forbidden
  end

  # Restricts an action to the given roles (e.g. require_role(:admin)).
  def require_role(*roles)
    render_error "You do not have permission to do this.", :forbidden unless roles.map(&:to_s).include?(current_user.role)
  end

  # Not for the Warehouse Manager (SASH US), whatever their section permissions: uploading order files, creating orders,
  # downloading the order file, Compare versions, Product summaries and removing marks or invoices.
  def refuse_warehouse_manager
    render_error "The Warehouse Manager cannot do this.", :forbidden if current_user&.role == "warehouse_manager"
  end

  def render_error(message, status, code: nil, details: nil)
    render json: { error: { message: message, code: code, details: details }.compact }, status: status
  end

  def audit(action, subject: nil, **metadata)
    AuditLog.record(action, user: current_user, subject: subject, ip: request.remote_ip, **metadata)
  end

  def require_assistant
    return render_error("The AI assistant is not set up.", :not_found) unless AppConfig.ai_assistant_enabled?
    return render_error("You have no access to Ask AI.", :forbidden) unless current_user.assistant_access?

    render_error("You have no access to any data the assistant can read.", :forbidden) if Ai::Catalog.views_for(current_user).empty?
  end

  # Server-side sorting from a whitelist: `sorts` maps public keys (the `sort` param) to fixed SQL
  # expressions, so user input never reaches ORDER BY. `direction` is asc/desc. Ties break on id.
  # Returns [scope, sort_key, direction].
  def apply_sort(scope, sorts, default:, default_direction: :asc)
    key = sorts.key?(params[:sort]) ? params[:sort] : default
    direction = %w[asc desc].include?(params[:direction]) ? params[:direction].to_sym : (key == default ? default_direction : :asc)
    column = sorts.fetch(key)
    column = Arel.sql(column) if column.is_a?(String)
    order = direction == :desc ? column.desc.nulls_last : column.asc.nulls_last
    [ scope.reorder(order).order(scope.arel_table[:id].public_send(direction)), key, direction ]
  end

  AGE_GROUPS = %w[green yellow red fresh].freeze

  # The business view of the request (Business::VIEWS): the X-Business header the app sends for the switch in the top
  # bar, or a `business` param (links); "all" when missing.
  def current_business
    @current_business ||= [ request.headers["X-Business"], params[:business] ].map(&:to_s).find { |v| Business::VIEWS.include?(v) } || "all"
  end

  # The businesses of the view: one, or both for "all".
  def businesses
    Business.of(current_business)
  end

  # Age group of an order row = days since its Firm Date (Ageing::Rules): green 30-59, yellow 60-89, red 90 or more;
  # under 30 days or no Firm Date has no group. "Today" is the browser's date (param `today`,
  # within a day of the server's) so filters match the colours the user sees; otherwise the server date.
  # Several groups can be selected (age=green,red): rows in any of them.
  # `combined_ids` / `manual_column`: see Ageing::Rules.in_bands (the Orders list).
  def filter_by_age(scope, combined_ids: [], manual_column: false)
    groups = multi_param(:age, AGE_GROUPS)
    return scope if groups.empty?

    Ageing::Rules.in_bands(scope, groups, request_today, combined_ids: combined_ids, manual_column: manual_column)
  end

  # A filter with several selected values, sent comma-separated (type=Order,Firm). Values are trimmed and
  # de-duplicated; with `allowed`, anything else is dropped. Empty means "no filter".
  def multi_param(name, allowed = nil)
    values = params[name].to_s.split(",").map(&:strip).reject(&:empty?).uniq.first(100)
    allowed ? values & allowed : values
  end

  # Keeps the rows matching any of the chosen values of a multi_param filter; `conditions`: value => SQL condition.
  def where_any(scope, name, conditions)
    picked = multi_param(name, conditions.keys)
    picked.any? ? scope.where(picked.map { |value| "(#{conditions.fetch(value)})" }.join(" OR ")) : scope
  end

  def request_today
    date = Date.iso8601(params[:today].to_s) if params[:today].present?
    date && (date - Date.current).abs <= 1 ? date : Date.current
  rescue Date::Error
    Date.current
  end

  # Server-side offset pagination. Returns [records, meta]; a page past the end is clamped to the last page.
  def paginate(scope)
    total = scope.count(:all) # COUNT(*) even when the scope has a custom SELECT
    page, per_page, meta = pagination_meta(total)
    [ scope.offset((page - 1) * per_page).limit(per_page), meta ]
  end

  # Server-side offset pagination with a pre-computed total (avoids COUNT(*) on expensive subqueries).
  def paginate_with_known_total(scope, total)
    page, per_page, meta = pagination_meta(total)
    [ scope.offset((page - 1) * per_page).limit(per_page), meta ]
  end

  # An in-memory list of row hashes searched (`q`: any of the `search` keys contains it), sorted (`sort`: a key of the
  # rows, `direction`; `numeric` keys compare as numbers, blanks last) and paged like #paginate_array:
  # [rows found (all pages), this page's rows, meta]. A :part_number key is also matched without Deere's JX, spaces or
  # dashes (PartNumberSearch).
  def search_sort_page(rows, search:, numeric:, default_sort:, default_direction: "desc")
    term = params[:q].to_s.strip.downcase
    if term.present?
      by_part = search.include?(:part_number)
      rows = rows.select { |r| search.any? { |k| r[k].to_s.downcase.include?(term) } || (by_part && PartNumberSearch.match?(r[:part_number], term)) }
    end
    key = params[:sort].to_s
    key = default_sort unless rows.first.nil? || rows.first.key?(key.to_sym)
    key = key.to_sym
    direction = %w[asc desc].include?(params[:direction]) ? params[:direction] : default_direction
    present, blank = rows.partition { |r| r[key].present? }
    present = present.sort_by { |r| numeric.include?(key) ? r[key].to_d : r[key].to_s.downcase }
    present.reverse! if direction == "desc"
    found = present + blank
    page, meta = paginate_array(found)
    [ found, page, meta.merge(sort: key.to_s, direction: direction) ]
  end

  # Same pagination contract for an in-memory array (e.g. stored validation errors).
  def paginate_array(items)
    page, per_page, meta = pagination_meta(items.size)
    [ items.slice((page - 1) * per_page, per_page) || [], meta ]
  end

  def pagination_meta(total)
    per_page = PER_PAGE_OPTIONS.include?(params[:per_page].to_i) ? params[:per_page].to_i : DEFAULT_PER_PAGE
    total_pages = [ (total.to_f / per_page).ceil, 1 ].max
    page = params[:page].to_i.clamp(1, total_pages)
    from = total.zero? ? 0 : (page - 1) * per_page + 1
    to = [ page * per_page, total ].min
    [ page, per_page, { page: page, per_page: per_page, total: total, total_pages: total_pages, from: from, to: to } ]
  end
end
