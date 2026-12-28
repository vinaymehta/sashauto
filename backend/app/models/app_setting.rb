# One business setting edited on the Settings page (AppSetting::DEFINITIONS lists them). AppConfig reads a setting
# before .env, so a value saved here replaces the .env value without a restart; blank falls back to .env.
class AppSetting < ApplicationRecord
  belongs_to :updated_by, class_name: "User", optional: true

  # default: what applies when neither the page nor .env has a value (shown on the page). labels: option => what it
  # means, shown beside a toggle.
  Definition = Data.define(:key, :label, :group, :kind, :hint, :options, :default, :labels)
  def self.define(key, label, group, kind: :text, hint: nil, options: nil, default: nil, labels: nil)
    Definition.new(key: key, label: label, group: group, kind: kind, hint: hint, options: options, default: default, labels: labels)
  end
  private_class_method :define

  CURRENCIES = %w[USD EUR INR GBP].freeze

  # Every setting the page shows, in page order. kind: text, textarea (address lines), secret (never sent back to the
  # browser), select (options), toggle (a switch between its two options: off, on), html (rich text,
  # VendorOrders::RichText).
  DEFINITIONS = [
    define("COMPANY_NAME", "Company name", "Company", hint: "On purchase orders, Intimation Letters and emails"),
    define("COMPANY_ADDRESS", "Address", "Company", kind: :textarea, hint: "Delivery and invoice address on purchase orders"),
    define("COMPANY_GST", "GSTIN", "Company"),
    define("COMPANY_PHONE", "Phone", "Company"),
    define("COMPANY_EMAIL", "Email", "Company"),
    define("COMPANY_TERMS_URL", "Terms and conditions URL", "Company", hint: "Linked on purchase orders"),
    define("COMPANY_CIN", "CIN", "Company", hint: "Printed on purchase orders to overseas vendors", default: AppConfig::COMPANY_DEFAULTS[:cin]),
    define("COMPANY_PAN", "PAN", "Company", hint: "Printed on purchase orders to overseas vendors", default: AppConfig::COMPANY_DEFAULTS[:pan]),
    define("PO_FORMAT", "PO format for Indian vendors", "Purchase Order", kind: :select, options: AppConfig::PO_FORMATS, default: "sash",
           hint: "sash: SASH's purchase order form; standard: the app's own layout with Terms and Conditions. Overseas vendors always get the export form"),
    define("PO_DELIVERY_TERMS", "Terms of Delivery (India PO)", "Purchase Order", default: AppConfig::PO_DELIVERY_TERMS_DEFAULT,
           hint: "In the Terms of Delivery box of the SASH format PO"),
    define("PO_PAYMENT_TERMS", "Mode/Terms of Payment (India PO)", "Purchase Order", default: AppConfig::PO_PAYMENT_TERMS_DEFAULT,
           hint: "On the SASH format PO when the vendor has no payment terms of its own"),
    define("INDIA_PO_REQUIREMENTS", "Requirements (India PO)", "Purchase Order", kind: :html, default: AppConfig::EXPORT_PO_REQUIREMENTS_DEFAULT,
           hint: "The numbered Requirements on the SASH format PO; highlight = a black bar; {company} is filled in"),
    define("INDIA_PO_NOTICES", "Notices (India PO)", "Purchase Order", kind: :html, default: AppConfig::PO_NOTICES_DEFAULT,
           hint: "At the foot of the SASH format PO: the first paragraph beside the PAN, the others across the page"),
    define("PO_TERMS", "Terms and Conditions (India PO, Standard format)", "Purchase Order", kind: :html, default: AppConfig::PO_TERMS_DEFAULT,
           hint: "At the foot of Standard format POs; {company} and {terms_url} are filled in"),
    define("EXPORT_PO_REQUIREMENTS", "Requirements (overseas PO)", "Purchase Order", kind: :html, default: AppConfig::EXPORT_PO_REQUIREMENTS_DEFAULT,
           hint: "The numbered Requirements on overseas POs; highlight = a black bar; {company} is filled in"),
    define("EXPORT_PO_NOTICES", "Notices (overseas PO)", "Purchase Order", kind: :html, default: AppConfig::PO_NOTICES_DEFAULT,
           hint: "At the foot of overseas POs: the first paragraph beside the PAN, the others across the page"),
    define("INTIMATION_RCMC_COUNCIL", "Export promotion council", "Intimation Letter", hint: "e.g. EEPC INDIA"),
    define("INTIMATION_RCMC_NO", "RCMC number", "Intimation Letter"),
    define("INTIMATION_RCMC_DATE", "RCMC date", "Intimation Letter", hint: "As printed, e.g. 01/04/2026"),
    define("INTIMATION_EXPORT_DAYS", "Export within (days)", "Intimation Letter"),
    define("INTIMATION_SIGNATORY_NAME", "Signatory name", "Intimation Letter"),
    define("INTIMATION_SIGNATORY_TITLE", "Signatory title", "Intimation Letter"),
    define("ADMIN_NOTIFICATION_EMAILS", "Alert email recipients", "Notifications",
           hint: "Comma-separated. Blank: every active admin"),
    define("DEFAULT_SHIP_TO", "Default Ship To (DTP)", "Notifications", hint: "DTP orders shipped anywhere else are flagged and emailed",
           default: AppConfig::DEFAULT_SHIP_TOS["dtp"]),
    define("DEFAULT_SHIP_TO_GMBH", "Default Ship To (GMBH)", "Notifications", hint: "GMBH orders shipped anywhere else are flagged and emailed",
           default: AppConfig::DEFAULT_SHIP_TOS["gmbh"]),
    define("SLACK_WEBHOOK_URL", "Slack webhook URL", "Notifications", kind: :secret, hint: "Portal OTP requests and failures"),
    # Email through Resend (AppConfig.mail_from / resend_api_key): blank here = the .env value.
    define("RESEND_FROM", "Sender email", "Email",
           hint: "From address of every email (alerts, digests, RFQs to suppliers), e.g. SASH Autotech <rfq@sashautotech.com>. " \
                 "Its domain must be verified in Resend, or the emails fail. Blank: RESEND_FROM in .env"),
    define("RESEND_API_KEY", "Resend API key", "Email", kind: :secret,
           hint: "The key from resend.com → API Keys. Blank: RESEND_API_KEY in .env"),
    define("SECURE_PORTAL_USERNAME", "Deere portal username", "Deere portal"),
    define("SECURE_PORTAL_PASSWORD", "Deere portal password", "Deere portal", kind: :secret),
    define("PORTAL_SUPPLIER_DTP", "DTP supplier in the portal", "Deere portal",
           hint: "Supplier number (or part of the name) of the portal's Supplier option to download for DTP",
           default: "0000383803 (SASH Autotech, Inc. - Wood Dale, IL)"),
    define("PORTAL_SUPPLIER_GMBH", "GMBH supplier in the portal", "Deere portal",
           hint: "Supplier number (or part of the name) of the portal's Supplier option to download for GMBH",
           default: "0000372699 (SASH AUTOTECH PVT LIMITED - FARIDABAD)"),
    define("CURRENCY_DTP", "DTP currency", "Businesses", kind: :select, options: CURRENCIES, hint: "Currency of DTP's Deere Unit Price",
           default: "USD"),
    define("CURRENCY_GMBH", "GMBH currency", "Businesses", kind: :select, options: CURRENCIES, hint: "Currency of GMBH's Deere Unit Price",
           default: "USD"),
    define("PRICE_MODEL", "Latest price for every order", "Businesses", kind: :toggle, options: AppConfig::PRICE_MODELS, default: AppConfig::PRICE_MODELS.first,
           labels: { "order_date" => "Off: each order at the price it came with (an order that came before a price change keeps the old price)",
                     "latest" => "On: every order at Deere's latest price, whatever its date" },
           hint: "Which Deere price values the orders on the Dashboard, the Orders list and the Product and PO summaries. " \
                 "Off: the price in Deere's file on the day the order first came. On: Deere's latest price for every order"),
    # Rupees per unit of each foreign currency: vendor POs priced in USD, EUR or GBP are turned into ₹ so the Dashboard
    # shows one supplier total and one vendor chart.
    define("RATE_USD", "1 USD in ₹", "Businesses", hint: "Exchange rate for vendor POs priced in US dollars (Dashboard supplier value)", default: "88.50"),
    define("RATE_EUR", "1 EUR in ₹", "Businesses", hint: "Exchange rate for vendor POs priced in euros (Dashboard supplier value)", default: "103.00"),
    define("RATE_GBP", "1 GBP in ₹", "Businesses", hint: "Exchange rate for vendor POs priced in pounds (Dashboard supplier value)", default: "118.00"),
    # AI assistant (Ask AI, Ai::ChatClient): any OpenAI-compatible provider; the menu shows Ask AI once a key is set.
    define("AI_PROVIDER", "AI provider", "AI assistant", kind: :select, options: Ai::ChatClient::PRESETS.keys,
           hint: "The AI company that answers Ask AI questions; none until one is chosen. Custom: any other OpenAI-compatible service " \
                 "(set its address below)"),
    define("AI_API_KEY", "API key", "AI assistant", kind: :secret,
           hint: "The provider's API key. Ask AI shows in the menu once a provider is chosen and this is set (not needed for Ollama)"),
    define("AI_MODEL", "Model", "AI assistant",
           hint: "The provider's model name, exactly as in its documentation. Can be left blank only if the chosen provider has a default model"),
    define("AI_BASE_URL", "API address", "AI assistant",
           hint: "Only for Custom, or to change a provider's address, e.g. https://api.example.com/v1"),
    define("AI_REASONING_EFFORT", "Thinking depth", "AI assistant",
           hint: "Optional. For providers that support it, e.g. low, high or max. Blank: the provider's default")
  ].freeze
  KEYS = DEFINITIONS.map(&:key).freeze
  CACHE_KEY = "app_settings/v1".freeze

  validates :key, inclusion: { in: KEYS }, uniqueness: true

  after_commit { Rails.cache.delete(CACHE_KEY) }

  # key => value of every saved setting (cached; cleared on save).
  def self.values
    Rails.cache.fetch(CACHE_KEY, expires_in: 10.minutes) { where.not(value: [ nil, "" ]).pluck(:key, :value).to_h }
  end

  # The saved value, or nil (then .env applies). Never fails: without the table (e.g. before migrating) it is nil.
  def self.[](key)
    values[key]
  rescue ActiveRecord::ActiveRecordError, PG::Error
    nil
  end
end
