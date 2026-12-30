export type Role = "admin" | "warehouse_manager" | "employee";

export interface User {
  id: number;
  name: string;
  email: string;
  role: Role;
  active: boolean;
  must_change_password: boolean; // created or reset by an admin: must choose a password before using the app
  last_login_at: string | null;
  last_login_ip: string | null; // IP address of the last sign-in
  created_at: string;
  permissions: Record<"dashboard" | "orders" | "products" | "vendors" | "settings", "none" | "view" | "edit">; // in effect (admin: edit)
  orders_columns: string[] | null; // keys of the Orders table columns this user shows (null: not chosen, the default ones)
  table_columns: Record<string, string[]>; // keys of the columns this user shows in each other table, by table name (a table not in it: the default ones)
  deere_sync_alerts: boolean; // gets the John Deere sync popup, bell items and emails (ticked in Users → Permissions, admins too)
  rfq_access: boolean; // sees the RFQs page (only the people the RFQ SOP names; admins only when ticked)
  rfq_reminders: boolean; // gets the Quote / NQ reminder email (ticked in Users → Permissions → RFQs; needs RFQ access)
  assistant_access: boolean; // an admin ticked Ask AI for this user (Users → Permissions; admins only when ticked)
  manages_access: boolean; // may see and change Ask AI access and RFQ access in Users → Permissions (a hard-coded list on the server)
  assistant: boolean; // sees Ask AI: ticked, the AI assistant is set up, and this user can see data it reads
}

// Response of creating a user or resetting a password. When the email could not be sent, the password is
// returned once so the admin can share it.
export interface UserCredentialsResponse {
  data: User;
  email_sent: boolean;
  password?: string;
  email_error?: string;
}

export type UploadStatus = "pending" | "processing" | "completed" | "failed";

export interface UploadSummary {
  id: number;
  version: number | null;
  status: UploadStatus;
  original_filename: string;
  byte_size: number;
  uploaded_by: string | null;
  uploaded_at: string;
  completed_at: string | null;
  failed_at: string | null;
  row_count: number | null;
  change_count: number | null;
  error_message: string | null;
}

export interface ValidationError {
  rows: number[];
  column: string | null;
  message: string;
}

export interface UploadWarning {
  code: string;
  count: number;
  message: string;
}

export interface UploadStats {
  source_row_count: number | null;
  row_count: number | null;
  duplicate_rows_merged: number | null;
  unknown_quantity_count: number | null;
  compared_count: number | null;
  increase_count: number | null;
  decrease_count: number | null;
  unchanged_count: number | null;
  new_row_count: number | null;
  missing_row_count: number | null;
  rescheduled_count?: number | null;
  address_change_count?: number | null;
  moq_alert_count?: number | null;
}

// One email sent for an upload; each kind has its own template.
export type EmailKind = "quantity_changes" | "address_changes" | "moq_alerts" | "ship_to_alerts" | "ageing";

export interface EmailInfo {
  id: number;
  kind: EmailKind;
  count: number;
  status: "pending" | "sent" | "failed";
  recipients: string[];
  subject: string;
  attempts: number;
  last_error: string | null;
  last_attempt_at: string | null;
  sent_at: string | null;
}

export interface UploadDetail extends UploadSummary {
  file_sha256: string;
  storage_key: string | null;
  previous_version: number | null;
  error_code: string | null;
  problem_count: number;
  problem_columns: Record<string, number>;
  warnings: UploadWarning[];
  stats: UploadStats;
  emails: EmailInfo[];
}

// Per PO + PO Line + Part + Ship Date. added: only in this upload (old Qty 0); removed: only in the previous one (new Qty 0);
// rescheduled: the same Qty moved from previous_ship_date to ship_date on the same PO line (difference 0).
export type Direction = "increase" | "decrease" | "added" | "removed" | "rescheduled";
export type OrderType = "Order" | "Forecast" | "Firm";

export interface QuantityChange {
  id: number;
  po_number: string;
  po_line_number: string;
  part_number: string;
  commodity_type: string | null;
  order_type: OrderType;
  ship_date: string;
  ship_to_location: string;
  direction: Direction;
  previous_ship_date: string | null;
  old_qty: string;
  new_qty: string;
  difference: string;
  firm_date?: string | null; // the order's Effective Firm Date (age colour)
  part_description?: string | null; // the order file's Description, else the product's
  previous_order_type?: OrderType | null; // Changes tab: the row's Type in the previous upload
}

// Comparison tab: one order line (PO + PO Line + Part + Ship Date) that differs between two versions (uploads).
// direction "changed": same Qty, other fields changed (Type, Due Date, Ship To).
export interface VersionDiffLine {
  po_number: string;
  po_line_number: string;
  part_number: string;
  part_description: string | null;
  order_type: OrderType;
  ship_date: string;
  previous_ship_date: string | null;
  old_qty: string;
  new_qty: string;
  difference: string;
  direction: Direction | "changed";
  fields: { label: string; old: string | null; new: string | null }[];
}

export interface VersionDiffPage {
  data: VersionDiffLine[];
  meta: PageMeta & { counts: Partial<Record<Direction | "changed", number>> };
}

export interface ProductConflict {
  id: number;
  product_id: number;
  existing_commodity_type: string | null;
  incoming_commodity_type: string;
  status: "open" | "resolved";
  resolution: string | null;
  resolved_at: string | null;
  created_at: string;
  version: number | null;
  uploaded_at?: string | null;
}

// One change of a part's customer or vendor price (price history), newest first.
export interface PriceChange {
  id: number;
  kind: "customer" | "vendor";
  vendor_name: string | null;
  currency: string | null;
  source: "upload" | "manual" | "import";
  created_at: string;
  old_amount: string | null;
  new_amount: string | null;
  old_set_amount: string | null;
  new_set_amount: string | null;
  changed_by: string | null;
  upload: string | null;
}

// A photo of a part, served by the API (Products → part panel → Images).
export interface ProductImage {
  id: number;
  filename: string;
  url: string;
}

export interface Product {
  id: number;
  part_number: string;
  discontinued: boolean; // no more vendor POs (Generate PO refused, left out of the MOQ check)
  commodity_type: string | null;
  sash_part: string | null;
  vendor_part: string | null;
  description: string | null;
  pack_size: number; // pieces in one set (1 = sold singly)
  moq: string | null; // MOQ in pieces
  moq_sets: string | null; // MOQ in sets — what order Qty is compared with
  moq_text: string | null; // MOQ as written in the vendor file
  customer_price: string | null; // customer's (Deere) Unit Price per 100 pcs, from the order file or edited
  customer_currency?: Currency; // currency of customer_price (DTP's)
  weight_kg: string | null;
  source: "upload" | "manual";
  created_at: string;
  updated_at: string;
  open_conflicts: ProductConflict[];
  images?: ProductImage[]; // photos, oldest first
  // Products list only: vendors supplying it, the lowest vendor price per piece, pieces vendors have available.
  vendor_count?: number;
  best_vendor_price?: { amount: string; currency: Currency; vendor: string; vendor_id?: number } | null;
  available_qty?: string | null;
}

export interface PageMeta {
  page: number;
  per_page: number;
  total: number;
  total_pages: number;
  from: number;
  to: number;
}

export interface Paginated<T> {
  data: T[];
  meta: PageMeta;
}

export interface Dashboard {
  latest_upload: UploadDetail | null;
  uploads_in_progress: number;
  open_product_conflicts: number;
  // Detections from manual order creates/edits since the latest upload.
  manual_detections: { quantity_changes: number; address_changes: number; moq_alerts: number };
}

export type ActivityKind = "changes" | "no_changes" | "baseline" | "upload_failed" | "email_failed" | "conflicts" | "delivered"
  | "otp_needed" | "otp_timed_out" | "sync_failed"; // the last three: John Deere sync alerts (open the Deere sync popup)

// Inbound (received at SASH US) / outbound (delivered to Deere) mark on an order, set by the Warehouse Manager.
// Order status steps: received / dispatched (SASH Faridabad, admin) → inbound / outbound (SASH US, Warehouse Manager).
export type DeliveryKind = "received" | "dispatched" | "inbound" | "outbound";
export interface OrderDeliveryInfo {
  id: number;
  kind: DeliveryKind;
  label: string;
  delivered_on: string;
  note: string | null;
  invoice_number: string | null; // SASH India invoice number (dispatched)
  // Its invoices one by one with the order row each was sent for (dispatched orders list import; empty otherwise).
  invoice_lines?: { invoice: string; date: string; qty: string | null; order_key: string }[];
  marked_by: string | null;
  created_at: string;
}

// Status of an order row: its furthest mark, or further its uploaded invoices' (dispatch: part of the Qty dispatched on
// SASH India invoices, dispatched: all of it; outbound: all delivered on SASH Inc invoices).
export type OrderStatus = "none" | "received" | "dispatch" | "dispatched" | "inbound" | "delivery" | "outbound"; // delivery: Partial outbound (part of the Qty on SASH Inc invoices)
// Statuses of an order SASH India has dispatched in full: nothing of it is left to make, so no vendor PO to place.
export const MADE_STATUSES: readonly OrderStatus[] = ["dispatched", "inbound", "delivery", "outbound"];
// Place order is offered for an order with a Qty that is not dispatched in full. A combined order is judged by the
// server (its rows may be dispatched one by one), so it is always offered.
export const canPlaceOrder = (row: Pick<OrderRow, "qty" | "status" | "combined" | "member_of">) =>
  !!row.combined || !!row.member_of || (row.qty !== null && Number(row.qty) > 0 && !MADE_STATUSES.includes(row.status ?? "none"));

// An uploaded SASH invoice: "india" (SASH Autotech Pvt. Ltd. → Lotus Automotive: dispatched) or "inc" (SASH Autotech,
// Inc. → John Deere: outbound).
export type InvoiceKind = "india" | "inc";

// Qty of an order row on one uploaded invoice (Orders list).
export interface InvoiceMove {
  kind: InvoiceKind;
  invoice_id: number;
  invoice_number: string;
  invoice_date: string;
  qty: string;
}

// One dispatch or outbound in Order details: the invoice, the order row (PO Line, Ship Date) and who uploaded it.
export interface InvoiceAllocationInfo {
  id: number;
  invoice_id: number;
  kind: InvoiceKind;
  label: string;
  invoice_number: string;
  invoice_date: string;
  po_line_number: string;
  ship_date: string;
  order_type: OrderType;
  manual_order_id: number | null;
  qty: string;
  order_qty: string | null;
  uploaded_by: string | null;
  uploaded_at: string;
  filename: string;
  has_file: boolean;
}

// Orders → Actions → Upload SASH India / SASH Inc invoice: the invoice read from the file and the order rows each line
// goes to (before / after: dispatched or outbound Qty of the row), with the Qty no order takes (unmatched).
export interface InvoicePreview {
  id?: number; // once saved
  kind: InvoiceKind;
  label: string;
  exporter: string | null;
  invoice_number: string;
  invoice_date: string;
  filename: string;
  warnings: string[];
  total_qty: string;
  matched_qty: string;
  unmatched_qty: string;
  lines: {
    index: number; po_number: string | null; po_date: string | null; part_number: string; description: string | null; qty: string;
    allocations: { order_id: number; manual: boolean; business: "dtp" | "gmbh" | null; order_type: OrderType; po_line_number: string;
                   ship_date: string; qty_now: string | null; order_qty: string; before: string; qty: string; after: string;
                   left: string }[]; // left: after this invoice, the Balance (India) or Qty still in transit (Inc)
    unmatched_qty: string | null;
    reason: string | null;
  }[];
}

export interface ActivityItem {
  id: string;
  kind: ActivityKind;
  title: string;
  description: string;
  at: string;
  href: string;
  unread: boolean; // newer than the user's last "Mark as read"
}

export interface ActivityFeed {
  items: ActivityItem[];
  unread_count: number;
}

export type QuantitySource = "qty" | "previous_qty" | "unknown";

export interface SnapshotRow {
  id: number;
  ship_to_location: string;
  order_type: OrderType;
  po_number: string;
  po_line_number: string;
  part_number: string;
  ship_date: string;
  commodity_type: string | null;
  quantity_source: QuantitySource;
  current_release_number: string | null;
  source_row_numbers: number[];
  qty: string | null;
  previous_qty: string | null;
  effective_qty: string | null;
  firm_date?: string | null; // the order's Firm Date (age colour)
}

export interface SnapshotRowsPage extends Paginated<SnapshotRow> {
  ship_to_locations: string[];
}

export interface TrendPoint {
  version: number;
  completed_at: string;
  increases: number;
  decreases: number;
  compared: number | null;
  baseline: boolean;
}

export interface Stats {
  latest: (UploadSummary & { previous_version: number | null; increase_count: number | null; decrease_count: number | null;
                             compared_count: number | null; unknown_quantity_count: number | null }) | null;
  totals: {
    versions: number; failed_uploads: number; in_progress: number; products: number; open_conflicts: number;
    emails_sent: number; emails_failed: number; emails_pending: number;
  };
  last_30_days: { versions: number; increases: number; decreases: number };
  trend: TrendPoint[];
  composition: {
    by_type: Record<string, number>;
    by_quantity_source: Record<string, number>;
    by_ship_to: Record<string, number>;
    ship_dates: { first: string | null; last: string | null };
  } | null;
  top_changes: { version: number | null; upload_id?: number; completed_at?: string; changes: QuantityChange[] };
  recent_uploads: UploadSummary[];
  // Executive figures (amounts as decimal strings). Sale values are Qty × Unit Price ÷ 100 in USD; supplier values are
  // per currency (no exchange rate). without_price: orders left out because they have no price.
  // by_date: value per ship date (the graphs group it by week or month); by_vendor: open supplier value per vendor
  // and currency; series_from: first date of the spend series.
  money: {
    open_sale: MoneyTotal & { by_date: DateAmount[] };
    open_supplier: { by_currency: { currency: string; amount: string }[]; orders: number; without_price: number;
                     by_vendor: { vendor: string; currency: string; amount: string }[];
                     // All in rupees at the Settings exchange rates (rates: ₹ per unit used; not_converted: currencies without a rate).
                     in_inr: { amount: string; rates: Record<string, string>; not_converted: string[] };
                     by_vendor_inr: { vendor: string; vendor_id?: number; amount: string; foreign: { currency: string; amount: string }[] }[] };
    ytd_customer_spend: MoneyTotal & { from: string; to: string; series_from: string; by_date: DateAmount[] };
  };
  overview: DashboardOverview;
}

// currency: of the shown business (Settings); null in "All" when DTP and GMBH use different ones.
export interface MoneyTotal { amount: string; orders: number; without_price: number; currency: string | null }

// Dashboard operations figures (Dashboard::Overview), from the current order data. A bucket is a number of orders and
// their value (USD, Qty × Unit Price ÷ 100).
export interface OrderBucket { count: number; value: string }
export interface DashboardOrder {
  id: number; manual: boolean; po_number: string; po_line_number: string; part_number: string; order_type: OrderType;
  ship_date: string; qty: string; value: string; status: PipelineStatus; po: boolean; order_placed: boolean; overdue: boolean;
  image_url?: string | null; images?: ProductImage[];
}
export type PipelineStatus = "none" | "received" | "dispatched" | "inbound" | "delivery" | "outbound";
export interface DashboardOverview {
  kpis: { open: OrderBucket; due_30: OrderBucket; overdue: OrderBucket;
          // Late rows partly sent that still have quantity to dispatch (kept apart from overdue: nothing sent yet).
          overdue_partial?: { count: number; qty: string; value: string };
          po_coverage: { percent: number; covered: OrderBucket; without_po: OrderBucket };
          partial_outbound?: OrderBucket; outbound?: OrderBucket };
  pipeline: (OrderBucket & { status: PipelineStatus })[];
  ageing: (OrderBucket & { band: "red" | "yellow" | "green" | "none" })[];
  outlook: { date: string; firm: string; forecast: string }[];
  // product_id / moq (sets) / customer_price (per 100 pcs): the part on the Products page; open_orders: its open orders.
  top_parts: { part_number: string; description: string | null; orders: number; qty: string; value: string;
               product_id: number | null; moq: string | null; customer_price: string | null; open_orders: DashboardOrder[];
               image_url?: string | null; images?: ProductImage[] }[];
  upcoming: DashboardOrder[];
}
export interface DateAmount { date: string; amount: string }

export interface OrderRow {
  id: number;
  part_description?: string | null; // the product's Description (Products), Orders list only
  image_url?: string | null;
  images?: ProductImage[];
  revenue?: string | null; // Qty × Unit Price ÷ 100 (Orders list)
  discontinued?: boolean; // Orders list: the part is discontinued (no vendor PO can be placed)
  order_type: OrderType;
  due_date: string | null;
  ship_date: string;
  unit: string | null;
  plant_code: string | null;
  po_number: string;
  po_line_number: string;
  part_number: string;
  commodity_type: string | null;
  qty: string | null;
  previous_qty: string | null;
  last_asn_qty: string | null;
  last_asn_date: string | null;
  last_receipt_qty: string | null;
  last_receipt_date: string | null;
  last_packing_list_number: string | null;
  crossdock_location: string | null;
  ship_to_location: string;
  dock_number: string | null;
  supplier_part_number: string | null;
  last_released_date: string | null;
  last_updated_date: string | null;
  quantity_source: QuantitySource;
  history_count?: number;
  source_row_number?: number | null;
  source_data?: Record<string, string | number | null>;
  manual?: boolean; // created by hand (Create order), not imported
  business?: "dtp" | "gmbh"; // the business the order belongs to (Orders list)
  placed?: boolean; // has a PO generated (Orders list only)
  order_placed?: boolean; // every PO of it is ticked "Order placed" (sent to the vendor; Orders list only)
  ordered_qty?: string | null; // sets ordered by its POs so far (Orders list only)
  kept?: boolean; // kept on Orders by a status mark, though no longer in the latest upload
  file_day?: string | null; // a kept row: the day of the old Deere file it comes from
  other_ship_to?: boolean; // Ship To is not the default address
  below_moq?: boolean; // the part needs MOQ: its balance to order (Firm Qty less PO issued) is below its MOQ
  moq?: string | null; // the part's MOQ (sets), sent with below_moq
  moq_balance?: string | null; // the part's balance still to order, sent with below_moq
  // First order of a combined order: the combined Qty and its orders (below-MOQ orders combined until the MOQ).
  combined?: { total: string; moq: string; members: { id: number; po_line_number: string; ship_date: string; qty: string; manual: boolean }[] };
  // Orders list: a row of a combined order (listed on its own, with its own values from the file): the combined order's
  // first row (its PO and Status are recorded there), total Qty and number of rows. Its PO and Status are the combined order's.
  member_of?: { id: number; total: string; count: number };
  firm_date?: string | null; // Effective Firm Date: from the order file, else the day the order (or the combined order it starts) first reached the MOQ
  came_firm_date?: string | null; // Firm Date: the day the order first came as Firm / Order (its first upload; a manual order: added)
  deliveries?: Partial<Record<DeliveryKind, OrderDeliveryInfo>>; // Orders list only
  // Orders list: the SASH India invoice shown for this row, and all its invoices (with date and Qty) when it was sent in parts.
  dispatch_invoice?: string | null;
  dispatch_invoices?: string[];
  // Orders list: the row's status (marks and uploaded invoices) and its Qty on the invoices. order_qty: the Qty when
  // dispatched (Deere's later Qty is only what is still open), shipped_qty: dispatched on SASH India invoices (null:
  // none), balance_qty: Order Qty − shipped, outbound_qty: delivered on SASH Inc invoices (null: none).
  status?: OrderStatus;
  order_qty?: string | null;
  shipped_qty?: string | null;
  balance_qty?: string | null;
  qty_change?: QtyChange | null; // set when the system changed Order / Shipped Qty (see QtyChangeTip)
  outbound_qty?: string | null;
  invoice_moves?: InvoiceMove[];
}

// One field of the manual order form: an Excel column of the Supplier Requirements export.
export interface ManualOrderField {
  label: string;
  required: boolean;
  kind: "type" | "date" | "quantity" | "number" | "text";
  options?: string[];
}

export interface ManualOrderWarning {
  code: "duplicate_order" | "below_moq";
  message: string;
}

// A completed upload, to choose which upload's order data the Orders page shows.
export interface UploadChoice {
  id: number;
  original_filename: string;
  uploaded_at: string;
  completed_at: string;
  uploaded_by: string | null;
  business: "dtp" | "gmbh";
}

export interface OrderHistory {
  data: OrderRow[];
  headers: string[];
  // moq: the part's MOQ in sets (order Qty counts sets); moq_pcs: in pieces; pack_size: pieces per set.
  group: { po_number: string; part_number: string; order_type: OrderType; description: string | null; moq: string | null; moq_pcs: string | null; pack_size: number; image_url?: string | null; images?: ProductImage[] };
  combined?: ScheduleGroup[]; // combined orders among the rows (imported orders only)
  invoices?: InvoiceAllocationInfo[]; // every dispatch and outbound of the rows on uploaded invoices, oldest first
  // The Deere file the order and its Schedule come from; latest false: an old file (the order is kept for its history),
  // in_latest_ids: the Schedule rows still in the latest file.
  file?: { name: string; day: string | null; latest: boolean; latest_day: string | null; in_latest_ids: number[] };
}

// A combined order in the Order details Schedule. manual_ids: orders an admin added by hand; removed_ids: orders
// taken out of it; candidate_ids: orders the admin can still add; placed: its PO is generated, so it can no longer
// change.
export interface ScheduleGroup {
  anchor_id: number;
  member_ids: number[];
  manual_ids: number[];
  removed_ids: number[];
  total: string;
  moq: string;
  below_moq: boolean;
  placed: boolean;
  candidate_ids: number[];
  firm_date?: string | null; // the day the combined order reached the MOQ (null while below it)
}

export interface RelatedItem {
  value: string;
  types: OrderType[];
  rows: number;
}

// Cards above the Orders table (current order data): open Firm / Order orders not yet delivered to Deere, those with no
// vendor PO yet, those still below the MOQ, and those 90+ days since their Firm Date.
export interface OrdersSummary {
  open: number;
  po_pending: number;
  po_generated: number; // open orders with a vendor PO
  no_qty: number; // open orders with no PO and nothing to order: no Qty, or dispatched by SASH India already
  below_moq: number; // parts that need MOQ (balance to order below the MOQ)
  aged: number;
  in_transit: number; // Dispatch or Dispatched (part or all sent from India), not yet delivered to SASH US
  fulfilled: number; // delivered to Deere
  partial_outbound?: number; // part delivered to Deere
}

export interface OrdersPage {
  data: OrderRow[];
  meta: PageMeta & { sort?: string; direction?: "asc" | "desc"; revenue?: string; kept_revenue?: string; kept_rows?: number }; // revenue (revenue=1): of every listed row; kept_*: of those from older files
  // The shown upload; `latest` = the current order data (it also lists the manual orders).
  source: { uploaded_at: string; original_filename: string; upload_id: number; latest: boolean; business?: "dtp" | "gmbh" } | null;
  facets: { ship_to_locations: string[]; commodity_types: string[]; vendors?: { id: number; name: string }[] } | null;
  columns?: { key: string; label: string }[];
}

export type VendorType = "business" | "individual";
export type GstTreatment = "registered_regular" | "registered_composition" | "unregistered" | "consumer" | "overseas" | "sez" | "deemed_export";

// name: the display name used across the app; company_name: the legal name; code: the supplier acronym in PO numbers.
export interface Vendor {
  id: number;
  name: string;
  code: string | null;
  vendor_type: VendorType;
  salutation: string | null;
  first_name: string | null;
  last_name: string | null;
  company_name: string | null;
  email: string | null; // one or several, separated by commas
  phone: string | null; // work phone
  mobile: string | null;
  language: string;
  address: string | null;
  gst: string | null;
  gst_treatment: GstTreatment | null;
  place_of_supply: string | null;
  pan: string | null;
  tax_preference: "taxable" | "tax_exempt";
  currency: Currency;
  payment_terms: string | null;
  lead_days: number | null; // days the vendor needs from the PO to dispatch
  gst_rate: string | null; // e.g. "18" or "0.1" (%)
  tax_officer_address: string | null; // jurisdictional tax officer, for the Intimation Letter
  portal_enabled: boolean;
  remarks: string | null;
  commodity_tags: string[]; // RFQ commodity letters (e.g. H = Hardware): suppliers suggested for RFQ parts of these
  commodity_auto: string[]; // the commodity_tags found in the vendor's part descriptions (Vendors::CommodityFill)
  process_tags: string[]; // free words, e.g. Machining, Casting (matched against the RFQ part's description)
  product_count: number;
  available_count: number; // parts with an "Current Inventory" quantity (pieces the vendor has now)
  created_at: string;
  updated_at: string;
}

export type Currency = "INR" | "USD" | "EUR" | "CNY" | "GBP";

export interface VendorProduct {
  id: number;
  vendor_id: number;
  product_id: number;
  part_number: string;
  commodity_type: string | null;
  sash_part: string | null;
  vendor_part: string | null;
  description: string | null;
  pack_size: number;
  moq: string | null; // in pieces
  moq_sets: string | null;
  moq_text: string | null; // as written in the vendor file
  weight_kg: string | null;
  price_amount: string | null; // per piece
  set_price_amount: string | null; // per set
  price_currency: Currency;
  price_note: string | null;
  price_text: string | null; // as written in the vendor file
  updated_at: string;
  available_qty: string | null; // "Current Inventory": pieces the vendor has available now
  vendor_name: string;
}

// Products → Order summary of one business (DTP or GMBH): the days with an upload, newest first (each day's last upload),
// and per part [Firm, Addition, Forecast] of each day in the same order, as decimal strings. Firm counts Firm and Order
// rows; Addition is Firm less the previous day's Firm. first_date / last_date: the oldest and newest day of all.
export interface OrderSummaryDay {
  date: string; // YYYY-MM-DD (IST)
  upload_id: number;
  filename: string;
  version: string | null;
}

export interface OrderSummaryRow {
  serial: number; // S No: place among all the parts, by Part Number
  part_number: string;
  product_id?: number | null; // the part's product (opens its panel)
  description: string | null;
  moq: string | null; // sets when the part has sets, otherwise pieces
  values: [string, string, string][];
}

export interface OrderSummaryPage extends Paginated<OrderSummaryRow> {
  days: OrderSummaryDay[];
  available_dates?: { date: string; filename: string; version: string | null }[];
  // The newest shown day over every matching part: Firm, Qty added / taken off, parts whose Firm changed, Forecast.
  latest: { date: string; firm: string; added: string; reduced: string; changed: number; forecast: string } | null;
  first_date: string | null;
  last_date: string | null;
}

export interface ProductVendor {
  id: number;
  vendor_id: number;
  vendor_name: string;
  pack_size: number;
  price_amount: string | null; // per piece
  set_price_amount: string | null; // per set
  moq: string | null; // in pieces
  moq_sets: string | null;
  moq_text: string | null;
  price_currency: Currency;
  price_note: string | null;
  price_text: string | null;
  available_qty: string | null; // "Current Inventory": pieces the vendor has now
  lead_days: number | null; // the vendor's lead time: Vendor Ship Due Date = PO date + this
  intimation_letter: boolean; // the vendor is at the 0.1% GST rate: its PO comes with an Intimation Letter
}

// A vendor order is placed in sets or in pieces; order Qty always counts sets.
export type OrderUnit = "sets" | "pcs";

export interface VendorOrderInfo {
  id: number;
  number: string;
  source?: "app" | "file"; // file: recorded from an uploaded vendor PO list (no PDF)
  goods_received_at?: string | null; // the vendor's material at SASH Faridabad (received in full)
  received_qty?: string; // pieces received so far (receipts)
  goods_received_by?: string | null;
  vendor_id: number;
  vendor_name: string;
  ship_date: string | null; // Vendor Ship Due Date, chosen when placing; null for orders placed before it existed
  intimation_letter: boolean; // an Intimation Letter comes with this PO (vendor at the 0.1% GST rate)
  qty: string;
  unit: OrderUnit;
  price_amount: string | null;
  price_currency: Currency | null;
  price_note: string | null;
  order_placed_at: string | null; // the admin ticked "Order placed" (the PO was sent to the vendor)
  order_placed_by: string | null;
  created_at: string;
}

export interface VendorOrderPlacementInfo {
  id: number;
  po_number: string;
  po_line_number: string;
  part_number: string;
  order_type: OrderType;
  ship_date: string;
  due_date: string | null;
  order_qty: string;
  ordered_qty: string; // sets this PO orders (part of the order Qty)
  moq: string | null;
  placed_by: string | null;
  placed_at: string;
  vendor_orders: VendorOrderInfo[];
}

// The email to send a vendor with its PO (the app never sends it): shown to copy, or downloaded as an .eml file.
export interface EmailDraft {
  to: string[];
  subject: string;
  body: string; // plain text
  // The message by paragraph, with SASH's highlights: green / yellow (underlined) or strong (bold underlined).
  paragraphs?: { text: string; style?: "green" | "yellow" | "strong" }[];
  html?: string; // the same, formatted, for pasting into an email
}

export interface VendorOrderWarning { vendor_order_id?: number; vendor_id: number; vendor_name: string; message: string }

export interface VendorOrderState {
  // qty: a combined order's total; combined: how many orders it combines (null when not combined); dispatched: the part
  // of it SASH India has dispatched already (not to order), to_order: the rest, still to make; ordered / remaining:
  // sets ordered by the POs so far, and still to order (to_order less ordered).
  order: { id: number; po_number: string; po_line_number: string; part_number: string; order_type: OrderType; ship_date: string; qty: string | null;
           dispatched: string; to_order: string; ordered: string; remaining: string; combined?: number | null };
  moq: string | null; // the part's MOQ in sets (order Qty counts sets)
  moq_pcs: string | null;
  pack_size: number;
  vendors: ProductVendor[];
  placements: VendorOrderPlacementInfo[]; // one per Generate PO, oldest first
  warnings: VendorOrderWarning[];
  can_place: boolean;
}

export interface VendorImportResult {
  vendors_created: number;
  products_created: number; // Part Numbers that were not in Products yet
  issues: number; // problems recorded on the Import issues tab
  added: number;
  updated: number;
  skipped: { row: number; message: string }[];
}

// A part whose balance still to order (qty = Firm Qty less PO issued) is below its MOQ (per_part), or one order below
// it (a manual order, or an upload before the per-part check).
export interface MoqAlert {
  id: number;
  po_number: string; // per part: its PO Numbers
  part_number: string;
  order_type: OrderType;
  ship_date: string;
  qty: string;
  moq: string;
  description: string | null;
  sash_part: string | null;
  firm_qty: string | null;
  po_issued_qty: string | null;
  received_qty: string | null;
  per_part: boolean;
  manual: boolean;
  part_description?: string | null; // the order file's Description, else the product's
}

export interface AddressChange {
  id: number;
  po_number: string;
  part_number: string;
  order_type: OrderType;
  ship_date: string;
  old_address: string | null;
  new_address: string | null;
  part_description?: string | null; // the order file's Description, else the product's
}

// Changes tab of the Orders page: one change of an upload, a quantity or date change (QuantityChange) or a Ship To
// Address change (direction "address"), in one list.
export type ChangeKind = Direction | "address";
export type AnyChange = QuantityChange | (AddressChange & { direction: "address" });

export interface AllChangesPage {
  data: AnyChange[];
  meta: PageMeta & { counts: Partial<Record<ChangeKind, number>>; net: string };
}

// The fields of one vendor workbook row, as text (keys of Vendors::Importer::COLUMNS).
export type ImportRowData = Partial<Record<"part_number" | "sash_part" | "vendor_part" | "description" | "moq" | "weight_kg" | "vendor_name" | "price", string | null>>;

// A problem from a vendor workbook import: a skipped row, or a value that could not be read.
export interface ImportIssue {
  id: number;
  filename: string;
  excel_row: number;
  // vendor_details: a vendor details / tax officer row not saved; vendor_commodity: its Commodity cell not read (row saved)
  kind: "skipped" | "unreadable" | "vendor_details" | "vendor_commodity";
  field: string | null;
  message: string;
  row_data: ImportRowData;
  status: "open" | "resolved" | "dismissed";
  resolution: "fixed" | "deleted" | "reimported" | "linked" | "created" | "replaced" | null; // replaced: the part's row of a later import
  created_at: string;
  resolved_at: string | null;
  imported_by: string | null;
  resolved_by: string | null;
  part_number: string | null;
  vendor_name: string | null;
  vendor_id: number | null;
  product_id: number | null;
  has_part: boolean;
  // Vendor details rows: the file ("details" can be added as a new vendor), the Vendor Code and the vendors offered first.
  source: "details" | "tax_officer" | null;
  vendor_code: string | null;
  candidates: { id: number; name: string; code: string | null }[];
}

// Result of importing the vendor master file (details) or the jurisdictional tax officer file. issues: rows not saved
// (no matching vendor, or a possible duplicate), listed on the Import issues tab.
export interface VendorDetailsImportResult {
  kind: "details" | "tax_officer";
  rows: number;
  created: number;
  updated: number;
  unchanged: number;
  issues: number;
}

// One business setting on the Settings page. source: where its value is from ("app": saved on the page, "env": .env);
// value: the saved value (never sent for secrets); env_value: the .env value (not for secrets); set: has any value.
export interface AppSettingItem {
  key: string;
  label: string;
  group: string;
  kind: "text" | "textarea" | "secret" | "select" | "toggle" | "html";
  hint: string | null;
  options: string[] | null; // a toggle's two: [off, on]
  labels: Record<string, string> | null; // option => what it means (shown beside a toggle)
  default_value: string | null; // what applies when not set (shown on the page)
  source: "app" | "env" | "none";
  value: string | null;
  env_value: string | null;
  set: boolean;
}

// Orders → Import dispatched list: rows of the file, orders marked Dispatched (and from how many rows), and the rows
// skipped with the reason.
export interface DispatchImportResult {
  rows: number;
  orders_marked: number;
  rows_marked: number;
  skipped: { row: number; po_number: string | null; part_number: string | null; invoice_number: string | null; date: string | null; reason: string }[];
  // Rows marked under our order data's PO (found by Part Number and date), not the PO the file names.
  po_corrected: { row: number; file_po: string | null; po_number: string; part_number: string | null; invoice_number: string | null; date: string | null }[];
}

// Product summary (click a Part Number): the part's Firm / Order Qty in the shown order data, dispatched from India, in
// transit, delivered to Deere and still to dispatch, in total and per PO, plus its Forecast, vendor PO Qty and product.
export interface PartSummaryFigures {
  ordered: string;
  dispatched: string;
  in_transit: string;
  delivered: string;
  pending: string; // still to dispatch as per SASH (Ordered − Dispatched)
  pending_dtp: string; // still open in Deere's latest file (Ordered − Delivered)
  orders: number; // Firm / Order rows
  open_orders: number; // of them still to dispatch
  revenue_ordered: string; // Qty ordered × Deere Unit Price ÷ 100, in the business's currency
  revenue_dispatched?: string; // Qty dispatched (in transit and delivered) × Deere Unit Price ÷ 100
  revenue_delivered: string; // Qty delivered × Deere Unit Price ÷ 100
  revenue_in_transit?: string; // (Dispatched − Delivered) × Deere Unit Price ÷ 100
  revenue_pending_dtp?: string; // Pending as per DTP × Deere Unit Price ÷ 100
  revenue_pending?: string; // Pending to dispatch × Deere Unit Price ÷ 100
  unpriced: number; // rows without a Deere price (left out of the revenue)
}

// Dashboard fulfilment figures (/api/orders/fulfilment): the Product summary's totals over the current order data, in
// total and per business of the view.
export interface Fulfilment {
  currency: string | null;
  files: { business: string; name: string; completed_at: string }[];
  totals: PartSummaryFigures;
  by_business: (PartSummaryFigures & { business: string; currency: string })[];
  top_parts: (PartSummaryFigures & { part_number: string; description: string | null; product_id?: number | null; image_url?: string | null; images?: ProductImage[] })[]; // the 10 with the most value ordered
}

export interface PartSummary {
  part_number: string;
  description: string | null;
  product_id?: number | null;
  image_url?: string | null;
  images?: ProductImage[];
  moq: string | null;
  pack_size: number | null;
  discontinued: boolean;
  currency: string | null; // of the Deere prices (null: the businesses shown use different ones)
  vendors: { vendor_id: number; name: string; price: string | null; set_price: string | null; currency: string; price_text: string | null; note: string | null;
             pack_size: number; moq: string | null }[];
  totals: PartSummaryFigures & { forecast: string; vendor_po: string; pos: number };
  pos: (PartSummaryFigures & { po_number: string; types: string[]; next_ship_date: string | null; last_ship_date: string })[];
}

// Product summary → Info: each Qty Deere added to or removed from a PO line of the part, file by file, with what was
// dispatched against it (GET /api/orders/part_ledger).
// The original sheet of an uploaded order file (GET /api/uploads/:id/sheet): [Excel row number, cells from column A].
export interface UploadSheet {
  filename: string;
  sheet_name: string;
  header_row: number | null;
  rows: [number, (string | number | null)[]][];
  highlight?: number[]; // rows to colour, when the sheet says (the dispatched orders list)
  layout?: SheetLayout; // a sheet laid out as a page (an .xlsx invoice): drawn as Excel shows it
}

// How Excel shows a sheet (ExcelImport::SheetView layout): widths and heights in px, merged cells as [row1, col1, row2,
// col2] (rows from 1, columns from 0), and each cell's style as an index into `styles` (null: a plain cell).
export interface SheetLayout {
  columns: number[];
  heights: Record<string, number>;
  default_height: number;
  hidden_rows: number[];
  merges: [number, number, number, number][];
  styles: SheetCellStyle[];
  cell_styles: Record<string, (number | null)[]>;
}

// Border sides: [width px, CSS style].
export interface SheetCellStyle {
  b?: boolean; i?: boolean; u?: boolean; size?: number; color?: string; fill?: string;
  h?: "left" | "center" | "right" | "centerContinuous" | "justify"; v?: "top" | "center"; wrap?: boolean;
  border?: Partial<Record<"l" | "r" | "t" | "b", [number, string]>>;
}

// One row of the Info table, in date order (firm_date: the day it happened). Deere's changes: added (an order), moved,
// received by Deere, removed. The route of each order, as rows of their own with its ship date: sent_india (a SASH India
// invoice: sent from India to SASH Inc), sent_deere (a SASH Inc invoice: sent to Deere).
export interface PartLedgerRow {
  kind: "added" | "moved" | "received" | "removed" | "sent_india" | "sent_deere";
  business: string;
  po_number: string | null; // null: an invoice row over orders of several POs
  po_line_number: string | null;
  ship_date: string | null;
  firm_date: string | null;
  price: string | null;
  qty: string;
  shipped: string;
  balance: string | null; // added and removed only
  // added: the part moved in from `moved_dates`; moved: moved to `moved_dates`.
  moved_in: string;
  moved_dates: string[];
  // received: Deere's last receipt on the line in that file; `by_invoices`: SASH Inc invoices explain (part of) it.
  receipt?: { qty: string; date: string } | null;
  by_invoices?: boolean;
  // received: `sent_refs` the SASH Inc invoices (Sent to Deere rows) that already took this Qty off; `deducted` the part
  // none covers, taken off on this row (negative; "0" when all of it was taken off at Sent to Deere).
  deducted?: string | null;
  sent_refs?: { invoice: string; date: string | null; qty: string }[];
  // added: every invoice its Qty went on; sent_india / sent_deere: the row's invoice.
  invoices: (PartLedgerInvoice & { kind: "india" | "inc" })[];
  file_date: string | null;
  file_name: string | null; // the exact file file_rows are of
  file_upload_id: number | null; // its upload, to view it (null: not stored)
  file_rows: number[];
  manual: boolean;
}

// file_id: the uploaded invoice's file, to open (null: not uploaded in the app, e.g. only on the dispatched orders list).
// from_list: an India invoice from the dispatched orders list (opens the list made again from the app's data).
export interface PartLedgerInvoice { invoice: string; date: string | null; qty: string; file_id: number | null; file_name: string | null; from_list: boolean }

export interface PartLedger {
  rows: PartLedgerRow[];
  // qty: the Quantity column's total (ordered less sent to Deere, less received_unsent: received with no SASH Inc
  // invoice to cover it); ordered_qty: added − moved − removed, checked against the Product summary's Total ordered.
  // india / inc: Qty sent from India and sent to Deere; received: received by Deere.
  total: {
    qty: string; ordered_qty: string; received_unsent: string;
    shipped: string; balance: string; ordered: string | null; dispatched: string | null; removed: string; received: string;
    india: string; inc: string; charge: boolean; matches: boolean;
  };
  latest_files: { business: string; file_date: string | null; file_name: string | null; file_upload_id: number | null; rows: number[]; open: string }[];
  multiple_businesses: boolean;
}

// PO summary (PO Number link): each Firm / Order line of one PO with the Product summary figures, and the PO's totals.
// The system changed a row's Ordered / Dispatched Qty ([was, now]), with the causes (red i).
export interface QtyChange {
  ordered: [string, string];
  dispatched: [string, string];
  causes: string[];
}

export interface PoSummaryLine extends PartSummaryFigures {
  qty_change?: QtyChange | null;
  part_number: string;
  description: string | null;
  po_line_number: string;
  order_type: string;
  ship_date: string;
  ship_to_location: string;
  status: OrderStatus;
  manual?: boolean;
  kept?: boolean;
  file_day?: string | null;
}

export interface PoSummary {
  po_number: string;
  currency: string | null;
  totals: PartSummaryFigures & { parts: number; forecast: string; forecast_rows: number };
  lines: PoSummaryLine[];
}

// Products → Product summary: every part of the shown order data with its Product summary figures.
export interface PartsSummaryRow extends PartSummaryFigures {
  part_number: string;
  description: string | null;
  moq: string | null;
  forecast: string;
  pos: number;
}

// Purchase orders page: one vendor PO (generated here, or recorded from an uploaded vendor PO list) and its order.
export interface PurchaseOrderRow {
  id: number; number: string; source: "app" | "file"; vendor_id: number; vendor_name: string; qty: string; unit: OrderUnit;
  po_number: string; po_line_number: string; part_number: string; order_type: OrderType; ship_date: string; business: "dtp" | "gmbh" | null;
  placed_at: string; filename: string | null;
  order_placed_at: string | null; order_placed_by: string | null; goods_received_at: string | null; goods_received_by: string | null;
  order_date: string | null; // the day SASH received the Deere order (its first upload as Firm / Order)
  received_qty: string; receipts: { id: number; received_on: string; invoice_number: string; qty: string }[];
}
export interface VendorPoImportInfo {
  id: number; kind: "orders" | "received"; business: "dtp" | "gmbh"; filename: string; uploaded_by: string | null; uploaded_at: string; rows: number; created: number;
  skipped: { row: number; part_number: string; po_number: string; vendor: string; vendor_po: string; reason: string }[];
  conflicts: PurchaseConflict[]; // rows uploaded again with other values, to override or keep
}
// A row of an upload that was uploaded before with other values: a vendor PO (vendor PO number / Qty) or an invoice's
// lines of a part (Qty received).
export interface PurchaseConflict {
  id: number; kind: "orders" | "received"; status: "open" | "overridden" | "kept"; row: number; part_number: string;
  po_number?: string; ship_date?: string; invoice_number?: string; vendor: string;
  old: { number?: string; qty: string; received_on?: string | null }; new: { number?: string; qty: string; received_on?: string | null };
}
export interface PurchaseOrdersPage extends Paginated<PurchaseOrderRow> {
  imports: VendorPoImportInfo[];
  counts: { total: number; file: number; app: number; awaiting: number; issues: number }; // awaiting: goods not received in full; issues: open
  facets: { vendors: { id: number; name: string }[]; order_types: string[] }; // the Filter panel's choices (the business shown)
}

// Purchase orders → Import issues: a row of an uploaded vendor PO list or Purchase Received file not recorded.
export interface PurchaseIssue {
  id: number; status: "open" | "resolved" | "dismissed"; kind: "orders" | "received";
  reason_kind: "vendor" | "order" | "recorded" | "forecast" | "qty" | "received" | "columns" | "other"; reason: string;
  excel_row: number | null; business: "dtp" | "gmbh"; filename: string; uploaded_at: string; uploaded_by: string | null;
  part_number: string | null; po_number: string | null; vendor: string | null; reference: string | null; qty: string | null; date: string | null;
  row_data: Record<string, string | null>; // the row as read from the file
  resolution: string | null; resolved_by: string | null; resolved_at: string | null;
}

// Different Ship To (/api/orders/ship_to_alerts): rows of each business's latest upload going to another address than its
// default Ship To, as the alert email lists them.
export interface ShipToAlertRow {
  business: string; po_number: string; po_line_number: string; part_number: string; description: string | null;
  order_type: string; ship_date: string; qty: string | null; ship_to: string | null;
}
export interface ShipToAlerts {
  rows: ShipToAlertRow[];
  files: { business: string; name: string }[];
  defaults: Record<string, string>;
}

// Help page (GET /api/help): the topics the user may see, written in backend config/help_topics.yml. Text may mark
// **bold** words.
// A step: its text, or with a screenshot (GET /api/help/images/<image>) and the app page it happens on.
export type HelpStep = string | { text: string; image?: string; page?: string };
export interface HelpSection {
  heading?: string;
  text?: string;
  steps?: HelpStep[]; // numbered
  bullets?: string[];
  table?: { columns: string[]; rows: string[][] };
}
export interface HelpVideo {
  url: string; // served by the backend in ranges, for the page's player
  size: number;
  captions?: string; // WebVTT captions of the narration (bundled videos)
}
export interface HelpTopic {
  key: string;
  title: string;
  category: string;
  summary?: string;
  sections?: HelpSection[];
  messages?: { message: string; meaning: string }[];
  access: string;
  video: HelpVideo | null;
}
export interface HelpResponse { data: HelpTopic[] }

// RFQs page: one John Deere RFQ of a SASH entity from the JDSN RFQ dumps, with SASH's tracker columns.
export type RfqEntity = "india" | "inc";
export interface Rfq {
  id: number;
  entity: RfqEntity;
  entity_label: string;
  rfq_number: string;
  description: string | null;
  program: string | null;
  part_numbers: string[];
  /** The dump's Part Number(s) cell ends in "More Exist": JDSN cut the list short. */
  parts_cut_short: boolean;
  units: string | null;
  rfq_type: string | null;
  request_purpose: string | null;
  quote_status: string | null;
  due_date: string | null;
  previous_due_date: string | null; // before the last change of the Quote Due Date
  due_date_changed_at: string | null;
  part_category: string | null;
  quote_submitted: boolean;
  quote_submitted_at: string | null;
  quote_submitted_by: string | null;
  quote_submitted_changed_at: string | null; // who last changed Quote submitted (to Y or N) and when
  quote_submitted_changed_by: string | null;
  quote_submitted_can_undo: boolean; // this user made that change in the last 30 minutes: Undo is offered
  archived_at: string | null; // due date passed and every part decided (undecided ones became NQ): in the Archived tab
  tab: "current" | "past_due" | "archived"; // the RFQs list tab it is in (Open, Past due, Archived): shown while searching all tabs
  arrived_on: string; // first seen in a JDSN dump: the Quote / NQ reminder counts the days waiting from it
  decision_reminded_on: string | null; // the day the last Quote / NQ reminder email named it
  open: boolean; // listed in the entity's latest dump
  closed_at: string | null;
  new: boolean; // first listed (or back) in the entity's latest dump
  due_changed: boolean; // its due date changed in the entity's latest dump
  first_seen_at: string;
  row_data: Record<string, string | null>; // the dump's row under its own column names
  details_synced_at: string | null; // parts and drawings last read from the RFQ in JDSN (null: not yet)
  details_error: string | null; // what went wrong on that read
  no_quote: boolean; // SASH answered No Quote on every line in JDSN (details_error says so): nothing to read or prepare
  // its parts: all, without drawing, drawing in JDSN but no file in the app yet, drawing not read yet, comment confirmed
  // or posted, decided Quote / NQ
  line_counts: { lines: number; without_drawing: number; not_downloaded?: number; not_checked?: number; requested: number; quote?: number; nq?: number };
}

// One part of an RFQ (a quote line in JDSN) with its Deere drawings and the "no drawing" comment's state.
export type RfqDecision = "quote" | "nq";

export interface RfqLine {
  id: number;
  decision: RfqDecision | null; // Quote / NQ for this part (null: not decided yet)
  decision_by: string | null;
  decision_at: string | null;
  decision_auto: boolean; // made NQ because the due date passed with no decision
  quote_number: string;
  part_number: string | null;
  revision: string | null;
  description: string | null;
  unit: string | null;
  eau: string | null;
  usage: string | null;
  moq: string | null; // Order (release) Quantity of the quote line pop-up
  first_use_date: string | null;
  buyer: string | null;
  request_purpose: string | null;
  parts_usage_type: string | null;
  drawing_status: "unknown" | "found" | "none";
  drawing_checked_at: string | null;
  comment_status: "queued" | "posted" | "failed" | null; // queued: confirmed, the next JDSN run posts it
  comment_requested_by: string | null;
  comment_requested_at: string | null;
  comment_posted_at: string | null;
  comment_error: string | null;
  popup_data: Record<string, string>;
  drawings: {
    id: number; filename: string; byte_size: number; downloaded_at: string;
    sanitise_status: "none" | "ready" | "approved" | "rejected"; sanitise_warnings: string[];
    sanitised_filename: string | null; sanitised_by: string | null; sanitised_at: string | null;
    standards: { id: number; reference: string; requirement: string | null; status: string | null; drawing_practice: boolean; has_file: boolean }[];
  }[];
  // Working sheet (SOP Part D / E)
  commodity_letter: string | null;
  commodity_manual: boolean; // the letter was chosen by an RFQ user (else from the description)
  sash_pn: string | null;
  sash_pn_source: "product" | "rule" | "manual" | null; // product: the part's SASH PN in Products; rule: letters + commodity + digits
  sash_pn_note: string | null; // why there is no SASH PN yet (no / several letters fit, a clash) or a remark
  sash_pn_problem: string | null; // the SASH PN is (or carries) the Deere part number (saved before that was refused)
  shop_url: string | null;
  shop_description: string | null;
  shop_checked_at: string | null;
  has_image: boolean;
  online_price: string | null;
  price_currency: string | null;
  price_source: "deere_shop" | "rdo" | "aftermarket" | "other_country" | null;
  price_note: string | null;
  price_entered_by: string | null;
  price_entered_at: string | null;
  price_looked_up_at: string | null; // last Deere shop price lookup of the part (found a price or not)
  // Who gave the online price (25 Dec feedback, point 4): typed by a person or filled by the Deere shop lookup; null: no price.
  price_origin: "entered" | "looked_up" | null;
  value: string | null; // EAU × online price, in the price's currency
  sash_moq: string | null;
  sash_price: string | null;
  // Where SASH's Price came from: typed in, the part's latest invoice, or the Product table (null: no price anywhere).
  sash_price_source: { source: "entered" | "invoice" | "product"; invoice?: string; invoice_date?: string; kind?: "inc" | "india"; customer?: string } | null;
  // 25 Dec 2026 feedback. Point 1: the part's weight with its source (website name and link); weight_entered_by null =
  // filled by the Deere shop lookup, else who typed it (weight_at: when either happened).
  weight: string | null;
  weight_unit: "kg" | "g" | "lb" | "oz" | null;
  weight_source: string | null;
  weight_url: string | null;
  weight_entered_by: string | null;
  weight_at: string | null;
  // Point 2a: the price the supplier quoted (beside SASH's own Price), who saved it and when.
  supplier_price: string | null;
  supplier_price_currency: string | null;
  supplier_price_by: string | null;
  supplier_price_at: string | null;
  // Point 2e: free-text internal comment.
  internal_comment: string | null;
  internal_comment_by: string | null;
  internal_comment_at: string | null;
  // Point 5: our current rate, the part's price on the latest SASH invoice (the RFQ's entity first), with its customer.
  // Internal only. null: never invoiced.
  invoice_rate: { price: string; invoice: string; invoice_date: string | null; kind: "inc" | "india"; customer: string } | null;
  sash_tooling_cost: string | null;
  sash_entered_by: string | null; // who last typed MOQ / Price / Tooling Cost, and when
  sash_entered_at: string | null;
  quoted_vendor_id: number | null; // the supplier SASH's Price is based on (point 12)
  quoted_vendor_name: string | null;
  supplier_sends: { vendor_id: number; vendor_name: string; sent_at: string; sent_by: string | null }[]; // latest first (point 11)
  // Our last quote of the exact same Deere PN on another RFQ (point 12); null: never quoted before.
  last_quote: {
    price: string; currency: string; date: string; rfq_id: number; rfq_number: string; quote_number: string;
    vendor_id: number | null; vendor_name: string | null;
  } | null;
  // The other RFQs the same Deere part (letters and digits) is on, latest due date first, with the RFQ list's tab each
  // is in (point 6). Empty: on no other RFQ.
  other_rfqs: RfqOtherRfq[];
}

export type RfqTab = "current" | "past_due" | "archived";
// eau: the part's EAU on that RFQ (25 Dec feedback, point 10; null when JDSN gave none).
export interface RfqOtherRfq { id: number; rfq_number: string; entity: string; tab: RfqTab; due_date: string | null; open: boolean; eau: string | null }

// One line of an RFQ's Log (point 1): what changed, when, by whom (a person, "JDSN sync" or "System"), on which part.
export interface RfqLogEntry {
  id: string;
  at: string;
  who: string;
  who_key: string; // "u<user id>", "sync" or "system": the Who filter's value
  type: string;
  type_label: string;
  quote_number: string | null;
  part_number: string | null;
  sash_pn: string | null;
  group: string; // the part it is about ("q:<quote #>", "p:<Deere PN>") or "rfq" (the whole RFQ): the part-wise Log's headings
  text: string;
}
export interface RfqLogPage {
  data: RfqLogEntry[];
  meta: PageMeta;
  group_counts: Record<string, number>; // each part's (group's) number of changes, every page
  options: {
    parts: { quote_number: string; part_number: string | null; sash_pn: string | null; listed: boolean }[];
    who: { key: string; name: string }[];
    types: { key: string; label: string }[];
  };
}

export interface RfqDetail extends Rfq {
  line_items_file: string | null;
  comment_text: string; // the exact comment the SOP posts on a part without drawing
  price_sources: Record<NonNullable<RfqLine["price_source"]>, string>; // in the SOP's order
  lines: RfqLine[];
}

export interface RfqCommodity { id: number; letter: string; name: string; keywords: string[]; used: number }

export interface RfqDumpInfo {
  id: number;
  entity: RfqEntity;
  source: "jdsn" | "upload";
  filename: string;
  created_at: string;
  uploaded_by: string | null;
  rfqs: number;
  new: number;
  due_changed: number;
  closed: number;
}

export interface RfqCounts {
  open: number; new: number; due_changed: number; due_soon: number; not_submitted: number; closed: number; no_drawing: number; no_details: number;
  current: number; past_due: number; archived: number; // the list's tabs: Open (due today or later), Past due, Archived
}

export interface RfqsPage {
  data: Rfq[];
  meta: PageMeta & { sort: string; direction: "asc" | "desc"; counts: RfqCounts };
  dumps: Record<RfqEntity, RfqDumpInfo | null>;
}

export interface RfqSyncResult {
  entity: RfqEntity;
  status: "imported" | "failed";
  dump_id?: number;
  file?: string;
  rfqs?: number;
  new?: number;
  due_changed?: number;
  closed?: number;
  message?: string;
}

export interface RfqSyncDetail {
  rfq_number: string;
  entity: RfqEntity;
  status: "read" | "failed" | "skipped";
  lines?: number;
  drawings?: number;
  without_drawing?: number;
  comments_posted?: number;
  message?: string | null;
}

export interface RfqSyncStatus {
  state: "never" | "queued" | "running" | "done" | "failed";
  scope?: "full" | "details"; // full: both RFQ lists, then parts and drawings; details: only some RFQs' parts and drawings
  step?: string | null; // what the running sync is doing ("Reading RFQ 721454 (2 of 5)")
  details?: RfqSyncDetail[];
  running: boolean;
  trigger?: "manual" | "schedule";
  by?: string | null;
  requested_at?: string;
  started_at?: string;
  finished_at?: string;
  results?: RfqSyncResult[];
  error?: string | null;
  otp?: { status: "waiting" | "submitted"; message: string; requested_at: string; expires_at?: string } | null;
  session_expired_at?: string | null; // the saved JDSN sign-in expired (the keep-alive found Deere asking for an SMS code)
}

// Ask AI: a query the assistant ran to find an answer.
export interface AssistantStep {
  purpose: string;
  sql: string;
  at: string;
  row_count?: number;
  truncated?: boolean;
  error?: string;
  columns?: string[]; // the result's columns, and its first rows (at most 50), for the data view
  rows?: (string | number | boolean | null)[][];
  ms?: number; // how long the query took
}

export interface AssistantMessage {
  id: number;
  role: "user" | "assistant";
  content: string | null;
  status: "pending" | "running" | "done" | "failed";
  steps: AssistantStep[];
  error: string | null;
  provider: string | null;
  model: string | null;
  usage: Record<string, number>;
  suggestions: string[]; // follow-up questions the assistant suggests under its answer
  feedback: "up" | "down" | null; // the user's rating of the answer
  feedback_note: string | null;
  created_at: string;
  updated_at: string;
}

export interface AssistantConversation {
  id: number;
  title: string;
  business: string | null;
  updated_at: string;
  busy: boolean;
  messages: AssistantMessage[];
}

export interface AssistantOverview {
  provider: string;
  model: string | null;
  views: string[]; // the data this user's questions can read
  conversations: { id: number; title: string; business: string | null; updated_at: string }[];
}

export type DashboardAiCardKey = "summary" | "orders" | "ageing" | "vendors" | "recommended";
export type AiInsightStatus = "pending" | "running" | "done" | "failed";

export interface DashboardAiCard {
  card: DashboardAiCardKey;
  title: string;
  status: AiInsightStatus;
  summary: string | null;
  points: {
    details?: string[];
    actions?: string[];
    strengths?: string[];
    improvements?: string[];
  };
  error: string | null;
  generated_at: string | null;
}

export interface DashboardAiSummaryResponse {
  cards: DashboardAiCard[];
  generated_at: string | null;
}

export interface PartAiInsightResponse {
  part_number: string;
  status: AiInsightStatus;
  summary: string | null;
  points: string[];
  error: string | null;
  generated_at: string | null;
}

// Invoices page: an uploaded SASH India / SASH Inc invoice (.pdf or .xlsx). `file_id`: the invoice to download its file
// from (null: the file is not stored); unmatched_qty: Qty of its lines no order row took.
export interface InvoiceListRow {
  id: number;
  kind: InvoiceKind;
  label: string;
  invoice_number: string;
  invoice_date: string;
  business: "dtp" | "gmbh" | null;
  original_filename: string;
  has_file: boolean;
  file_id: number | null;
  line_count: number;
  total_qty: string;
  matched_qty: string;
  parts_count: number;
  unmatched_qty: string;
  uploaded_by: string | null;
  created_at: string;
  removed_at: string | null;
  removed_by: string | null;
}

export interface InvoicesPage {
  data: InvoiceListRow[];
  meta: PageMeta & { sort: string; direction: "asc" | "desc"; counts: Record<"india" | "inc", number> }; // counts: per tab
}

// One invoice opened on the Invoices page: each line (PO, Part, Qty) with the order rows its Qty went to and the Qty no
// order took (with the reason).
export interface InvoiceDetail extends InvoiceListRow {
  exporter: string | null;
  lines: {
    index: number; po_number: string | null; po_date: string | null; part_number: string; description: string | null; qty: string;
    price: string | null;
    allocations: { id: number; order_row_id: number | null; manual_order_id: number | null; po_number: string; po_line_number: string;
                   part_number: string; order_type: OrderType; ship_date: string; order_qty: string | null; qty: string }[];
    unmatched_qty: string | null;
    reason: string | null;
  }[];
}
