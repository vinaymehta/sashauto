# One quote line of an RFQ (one part), from JDSN (SOP Part B): the Quote Line Items file and the Quote # pop-up. Its
# drawings are the files under the pop-up's Attached Files (RfqDrawing, internal only). drawing_status: "unknown"
# (not read from JDSN yet), "found" or "none". With no drawing an RFQ user can confirm the SOP's "no drawing" comment:
# comment_status "queued" until the RFQ sync posts it in JDSN ("posted"), or "failed" with comment_error.
# Working sheet (SOP Part D): SASH PN (Rfqs::SashNumbers), Deere shop link and image (Rfqs::ShopLookup), the online
# price with where it came from (price_looked_up_at: the last Deere shop price lookup of the part, found or not), and
# SASH's own MOQ, Price and Tooling Cost; the part's weight with its source, the supplier's price and an internal
# comment (client feedback 25 Dec 2026).
class RfqLine < ApplicationRecord
  DRAWING_STATUSES = %w[unknown found none].freeze
  COMMENT_STATUSES = %w[queued posted failed].freeze
  # SASH's decision on the part (client feedback 22 Dec 2026, point 6): quote it or NQ (no quote); nil = not decided yet.
  # decision_auto: NQ set because the RFQ's due date passed with no decision (Rfqs::DecisionReminderJob).
  DECISIONS = %w[quote nq].freeze

  belongs_to :rfq
  belongs_to :comment_requested_by, class_name: "User", optional: true
  belongs_to :price_entered_by, class_name: "User", optional: true
  belongs_to :decision_by, class_name: "User", optional: true
  belongs_to :sash_entered_by, class_name: "User", optional: true # who last typed MOQ / Price / Tooling Cost (sash_entered_at)
  has_many :drawings, class_name: "RfqDrawing", dependent: :destroy
  # Point 11: each time the part went to a supplier (Send to suppliers). Point 12: the supplier SASH's Price is based on.
  has_many :supplier_sends, class_name: "RfqSupplierSend", dependent: :delete_all
  belongs_to :quoted_vendor, class_name: "Vendor", optional: true
  # Client feedback 25 Dec 2026: who typed the weight (none: the Deere shop lookup filled it), the supplier's price and
  # the internal comment.
  belongs_to :weight_entered_by, class_name: "User", optional: true
  belongs_to :supplier_price_by, class_name: "User", optional: true
  belongs_to :internal_comment_by, class_name: "User", optional: true
  # The part's photo from the Deere shop (shop.deere.com), for the working sheet's Image column (Rfqs::ShopLookup).
  has_one_attached :shop_image

  # Where the online price came from, in the SOP's order (Part D, Online price lookup): the first that gives a price.
  PRICE_SOURCES = {
    "deere_shop" => "shop.deere.com (zip 60191, first dealer)", "rdo" => "RDO Equipment online parts store",
    "aftermarket" => "US aftermarket seller", "other_country" => "Another country's site"
  }.freeze
  # The price sources the shop lookup itself fills (Rfqs::ShopPrice); the others are typed by a person.
  LOOKED_UP_SOURCES = %w[deere_shop rdo].freeze
  SASH_PN_SOURCES = %w[product rule manual].freeze
  # The units a part's weight is kept in (point 1): as the source gives it, never converted on save.
  WEIGHT_UNITS = %w[kg g lb oz].freeze
  # The website the Deere shop lookup names as the weight's source.
  SHOP_WEIGHT_SOURCE = "shop.deere.com".freeze

  validates :quote_number, presence: true
  validates :drawing_status, inclusion: { in: DRAWING_STATUSES }
  validates :decision, inclusion: { in: DECISIONS }, allow_nil: true
  validates :comment_status, inclusion: { in: COMMENT_STATUSES }, allow_nil: true
  validates :price_source, inclusion: { in: PRICE_SOURCES.keys }, allow_nil: true
  validates :sash_pn_source, inclusion: { in: SASH_PN_SOURCES }, allow_nil: true
  validates :price_currency, format: { with: /\A[A-Z]{3}\z/ }, allow_nil: true
  validates :online_price, :sash_moq, :sash_price, :sash_tooling_cost, :supplier_price, :weight, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true
  validates :weight_unit, inclusion: { in: WEIGHT_UNITS }, allow_nil: true
  validates :supplier_price_currency, format: { with: /\A[A-Z]{3}\z/ }, allow_nil: true

  # Value on the working sheet: EAU × online price (in the price's currency).
  def value
    eau && online_price ? eau * online_price : nil
  end

  scope :listed, -> { where(listed: true) }
  scope :without_drawing, -> { listed.where(drawing_status: "none") }
  scope :undecided, -> { listed.where(decision: nil) }
end
