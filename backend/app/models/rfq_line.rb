# One quote line of an RFQ (one part), from JDSN (SOP Part B): the Quote Line Items file and the Quote # pop-up. Its
# drawings are the files under the pop-up's Attached Files (RfqDrawing, internal only). drawing_status: "unknown"
# (not read from JDSN yet), "found" or "none". With no drawing an RFQ user can confirm the SOP's "no drawing" comment:
# comment_status "queued" until the RFQ sync posts it in JDSN ("posted"), or "failed" with comment_error.
# Working sheet (SOP Part D): SASH PN (Rfqs::SashNumbers), Deere shop link and image (Rfqs::ShopLookup), the online
# price with where it came from, and SASH's own MOQ, Price and Tooling Cost.
class RfqLine < ApplicationRecord
  DRAWING_STATUSES = %w[unknown found none].freeze
  COMMENT_STATUSES = %w[queued posted failed].freeze

  belongs_to :rfq
  belongs_to :comment_requested_by, class_name: "User", optional: true
  belongs_to :price_entered_by, class_name: "User", optional: true
  has_many :drawings, class_name: "RfqDrawing", dependent: :destroy
  # The part's photo from the Deere shop (shop.deere.com), for the working sheet's Image column (Rfqs::ShopLookup).
  has_one_attached :shop_image

  # Where the online price came from, in the SOP's order (Part D, Online price lookup): the first that gives a price.
  PRICE_SOURCES = {
    "deere_shop" => "shop.deere.com (zip 60191, first dealer)", "rdo" => "RDO Equipment online parts store",
    "aftermarket" => "US aftermarket seller", "other_country" => "Another country's site"
  }.freeze
  SASH_PN_SOURCES = %w[product rule manual].freeze

  validates :quote_number, presence: true
  validates :drawing_status, inclusion: { in: DRAWING_STATUSES }
  validates :comment_status, inclusion: { in: COMMENT_STATUSES }, allow_nil: true
  validates :price_source, inclusion: { in: PRICE_SOURCES.keys }, allow_nil: true
  validates :sash_pn_source, inclusion: { in: SASH_PN_SOURCES }, allow_nil: true
  validates :price_currency, format: { with: /\A[A-Z]{3}\z/ }, allow_nil: true
  validates :online_price, :sash_moq, :sash_price, :sash_tooling_cost, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true

  # Value on the working sheet: EAU × online price (in the price's currency).
  def value
    eau && online_price ? eau * online_price : nil
  end

  scope :listed, -> { where(listed: true) }
  scope :without_drawing, -> { listed.where(drawing_status: "none") }
end
