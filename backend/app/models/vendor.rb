# A supplier. Its parts (with vendor part number, MOQ, weight and price) are VendorProducts. `name` is the display
# name used across the app (and matched by the price imports); `company_name` is the legal name from the vendor
# master file. `code` (e.g. "GR") is the supplier acronym in PO numbers.
class Vendor < ApplicationRecord
  TYPES = %w[business individual].freeze
  SALUTATIONS = %w[Mr. Mrs. Ms. Miss Dr.].freeze
  GST_TREATMENTS = %w[registered_regular registered_composition unregistered consumer overseas sez deemed_export].freeze
  TAX_PREFERENCES = %w[taxable tax_exempt].freeze
  CURRENCIES = %w[INR USD EUR CNY GBP].freeze
  # The concessional GST rate (goods for export): only these vendors get an Intimation Letter with their PO.
  LETTER_GST_RATE = BigDecimal("0.1")
  # One email, or several separated by commas or semicolons.
  EMAIL_LIST = /\A\s*[^\s@,;]+@[^\s@,;]+\.[^\s@,;]+(\s*[,;]\s*[^\s@,;]+@[^\s@,;]+\.[^\s@,;]+)*\s*[,;]?\s*\z/

  has_many :vendor_products, dependent: :delete_all
  has_many :products, through: :vendor_products
  has_many :vendor_orders, dependent: :restrict_with_error
  has_many :rfq_supplier_sends, dependent: :restrict_with_error

  # Supplier tags (client feedback 22 Dec 2026, point 11; Rfqs::SupplierSuggestions): commodity tags are RFQ commodity
  # letters (RfqCommodity, e.g. H = Hardware), process tags free words (Machining, Casting, …).
  MAX_PROCESS_TAGS = 20
  before_validation do
    self.commodity_tags = Array(commodity_tags).map { |t| t.to_s.strip.upcase }.reject(&:empty?).uniq.sort
    self.process_tags = Array(process_tags).map { |t| t.to_s.squish }.reject(&:empty?).uniq(&:downcase)
  end
  validate :supplier_tags_valid, if: -> { commodity_tags_changed? || process_tags_changed? }
  # Commodity letters found in the vendor's parts (Vendors::CommodityFill) are in commodity_auto while on the vendor.
  # `commodity_by_hand`: the letters are a person's edit (Edit vendor): a letter they took off is never added again by
  # the app (commodity_removed), one they put on is theirs.
  attr_accessor :commodity_by_hand
  before_save :track_commodity_edit, if: :commodity_tags_changed?

  normalizes :name, with: ->(value) { value.to_s.squish }
  # Hidden spaces pasted in with an address (a non-breaking space, 28 Dec 2026: " rks90552@gmail.com") become plain ones.
  normalizes :email, with: ->(value) { value.to_s.gsub(/[[:space:]]+/, " ").strip.downcase.presence }
  normalizes :address, :tax_officer_address, :remarks, with: ->(value) { value.to_s.strip.presence }
  normalizes :gst, :pan, with: ->(value) { value.to_s.strip.upcase.presence }
  normalizes :code, with: ->(value) { value.to_s.strip.upcase.presence }
  normalizes :phone, :mobile, :first_name, :last_name, :company_name, :payment_terms, :place_of_supply, :salutation,
             with: ->(value) { value.to_s.squish.presence }

  validates :name, presence: true, length: { maximum: 200 }, uniqueness: { case_sensitive: false }
  validates :code, length: { maximum: 20 }, format: { with: /\A[A-Z0-9]+\z/, message: "can only use letters and digits" },
                   uniqueness: { case_sensitive: false }, allow_nil: true
  validates :email, length: { maximum: 500 }, format: { with: EMAIL_LIST, message: "is not a valid email address (separate several with commas)" },
                    allow_nil: true
  validates :address, :tax_officer_address, length: { maximum: 1000 }
  validates :remarks, length: { maximum: 2000 }
  validates :gst, length: { maximum: 32 } # GSTIN for Indian vendors; vendors abroad may leave it blank
  validates :pan, length: { maximum: 10 }
  validates :phone, :mobile, length: { maximum: 200 }
  validates :vendor_type, inclusion: { in: TYPES }
  validates :salutation, inclusion: { in: SALUTATIONS }, allow_nil: true
  validates :gst_treatment, inclusion: { in: GST_TREATMENTS }, allow_nil: true
  validates :tax_preference, inclusion: { in: TAX_PREFERENCES }
  validates :currency, inclusion: { in: CURRENCIES }
  validates :lead_days, numericality: { only_integer: true, greater_than_or_equal_to: 0 }, allow_nil: true
  validates :gst_rate, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true

  # The addresses of `email` (one or several, separated by commas or semicolons). Hidden spaces around an address (a
  # non-breaking space, which `strip` keeps) are taken off too, so a vendor saved before they were cleaned still works.
  def email_list
    self.class.address_list(email)
  end

  # "a@b.com, c@d.com; e@f.com" => ["a@b.com", "c@d.com", "e@f.com"], without any kind of space around an address.
  def self.address_list(text)
    text.to_s.split(/[,;]/).map { |address| clean_address(address) }.reject(&:empty?)
  end

  def self.clean_address(address)
    address.to_s.gsub(/\A[[:space:]]+|[[:space:]]+\z/, "")
  end

  # Primary contact, e.g. "Mr. Amarjit Singh".
  def contact_name
    [ salutation, first_name, last_name ].compact.join(" ").presence
  end

  # Supplies at the concessional GST rate of 0.1%, so its POs come with an Intimation Letter.
  def intimation_letter?
    gst_rate.present? && gst_rate.to_d == LETTER_GST_RATE
  end

  private

  def track_commodity_edit
    if commodity_by_hand
      self.commodity_removed = ((commodity_removed - commodity_tags) | (Array(commodity_tags_was) - commodity_tags)).sort
    end
    self.commodity_auto = commodity_auto & commodity_tags
  end

  def supplier_tags_valid
    unknown = commodity_tags - RfqCommodity.where(letter: commodity_tags).pluck(:letter)
    errors.add(:commodity_tags, "has no commodity letter #{unknown.join(', ')}") if unknown.any?
    errors.add(:process_tags, "can be at most #{MAX_PROCESS_TAGS}") if process_tags.size > MAX_PROCESS_TAGS
    errors.add(:process_tags, "are each at most 40 characters") if process_tags.any? { |t| t.length > 40 }
  end
end
