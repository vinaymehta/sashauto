// Settings pages, grouped in categories as on the Admin Settings page. `group` is the AppSetting group the page edits
// (backend AppSetting::DEFINITIONS); `href` links to another page instead (e.g. Users).
export interface SettingsSection {
  slug: string;
  title: string;
  description: string;
  category: string;
  group?: string;
  href?: string;
}

// Integrations (Deere portal) is hidden for now; uncomment it here and its page below to show it again.
export const SETTINGS_CATEGORIES = ["Organization", "Documents", "Notifications", "AI" /* , "Integrations" */] as const;

export const SETTINGS_SECTIONS: SettingsSection[] = [
  { slug: "company", title: "Company profile", category: "Organization", group: "Company",
    description: "Name, address, GSTIN and contact details on purchase orders, letters and emails." },
  { slug: "businesses", title: "Businesses", category: "Organization", group: "Businesses",
    description: "Currency of DTP's and GMBH's Deere prices, and the exchange rates that turn USD, EUR and GBP vendor prices into rupees on the dashboard." },
  { slug: "purchase-order", title: "Purchase Order", category: "Documents", group: "Purchase Order",
    description: "India PO format, and the wording of India and overseas purchase orders: Requirements, notices, Terms and Conditions." },
  { slug: "intimation-letter", title: "Intimation Letter", category: "Documents", group: "Intimation Letter",
    description: "Export council registration, export period and signatory printed on the letter." },
  { slug: "notifications", title: "Alerts and Slack", category: "Notifications", group: "Notifications",
    description: "Who gets the alert emails, the default Ship To and the Slack webhook." },
  { slug: "email", title: "Email", category: "Notifications", group: "Email",
    description: "Sender address and Resend API key for every email the app sends. Blank: the values in .env." },
  { slug: "ai-assistant", title: "AI assistant", category: "AI", group: "AI assistant",
    description: "Which AI company and model answer Ask AI questions, and its API key. Change it any time; no restart needed." },
  // { slug: "deere-portal", title: "Deere portal", category: "Integrations", group: "Deere portal",
  //   description: "Portal login and the supplier to download for DTP and GMBH." },
];

export const sectionHref = (s: SettingsSection) => s.href ?? `/settings/${s.slug}`;
