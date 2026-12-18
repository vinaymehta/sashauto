"use client";

import { can } from "@/lib/permissions";
import { useSession } from "@/components/session";
import Link from "next/link";
import { createContext, useContext, useMemo, useState, type ReactNode } from "react";
import type { DashboardOrder, DashboardOverview, DateAmount, Fulfilment, OrderRow, PartSummaryFigures, OrdersSummary, PipelineStatus, ProductVendor, Stats } from "@/lib/types";
import { todayParam } from "@/components/age";
import { OrderDetailPanel } from "@/components/orders/history-row";
import { OrdersSlider, type OrdersSliderConfig } from "@/components/orders/orders-slider";
import { FigureSlider, type FigureSliderConfig } from "@/components/orders/figure-slider";
import { PoSlider, type PoSliderConfig } from "@/components/orders/po-slider";
import { RelatedLink } from "@/components/orders/related-popover";
import { PartThumbnail } from "@/components/products/part-thumbnail";
import { StatusPill } from "@/components/orders/delivery-cell";
import { Badge } from "@/components/ui/badge";
import { SortTh, type SortDirection } from "@/components/ui/sort-header";
import { formatCount, formatDate, formatQty } from "@/lib/format";
import { groupByPeriod, PeriodToggle, type Period } from "@/components/charts/month-bars";
import { TimeChart } from "@/components/charts/time-chart";
import { PieChart } from "@/components/charts/pie-chart";
import { AlertIcon, BoxIcon, CalendarIcon, CheckIcon, ChevronDownIcon, FileIcon, TruckIcon, UploadIcon } from "@/components/icons";
import { useApi } from "@/components/use-api";
import { Button } from "@/components/ui/button";
import { Alert, EmptyState } from "@/components/ui/feedback";
import { PageHeader } from "@/components/ui/panel";
import { DashboardAiAnalysisSection } from "@/components/assistant/ai-analysis-card";
import { InfoTip } from "@/components/ui/info-tip";
import { BusinessPicker } from "@/components/business-switch";
import { Sheet } from "@/components/ui/sheet";
import { formatMoq, formatPrice } from "@/components/vendors/price-format";
import { Skeleton } from "@/components/ui/skeleton";
import { ColumnsMenu } from "@/components/ui/columns-menu";
import { useTableColumns, type ColumnDef } from "@/components/use-table-columns";
import { TINTS, type Tint } from "@/components/ui/tint";

// Amounts with the currency sign (INR with Indian digit grouping), 2 decimal places; `compact` writes $104K / ₹51L.
function formatMoney(amount: string | number, currency: string, compact = false) {
  return new Intl.NumberFormat(currency === "INR" ? "en-IN" : "en-US", {
    style: "currency", currency, minimumFractionDigits: compact ? 0 : 2, maximumFractionDigits: compact ? 1 : 2, notation: compact ? "compact" : "standard",
  }).format(Number(amount));
}
// Deere amounts in the shown business's currency (Settings). In "All" with different currencies the amounts are added
// up as plain numbers (a notice says so). The page provides the currency; `useMoney` formats with it.
const CurrencyContext = createContext<string | null>("USD");
const moneyIn = (currency: string | null) => (v: string | number, compact = false) => (currency ? formatMoney(v, currency, compact)
  : new Intl.NumberFormat("en-US", { minimumFractionDigits: compact ? 0 : 2, maximumFractionDigits: compact ? 1 : 2, notation: compact ? "compact" : "standard" }).format(Number(v)));
const useMoney = () => moneyIn(useContext(CurrencyContext));
const plural = (n: number, word: string) => `${formatCount(n)} ${word}${n === 1 ? "" : "s"}`;
// Counted as the card's list counts: order lines (a combined order is several lines).
const ordersText = (n: number, missing: number) => `${plural(n, "order line")}${missing ? ` · ${formatCount(missing)} without a price` : ""}`;

const STATUS: Record<PipelineStatus, { label: string; hint: string; color: string }> = {
  none: { label: "No status", hint: "Not yet received at SASH Faridabad", color: "bg-neutral-400" },
  received: { label: "Received", hint: "At SASH Faridabad", color: "bg-tint-violet-ink" },
  dispatched: { label: "Dispatched", hint: "Shipped from Faridabad", color: "bg-tint-amber-ink" },
  inbound: { label: "Inbound", hint: "At SASH US, to deliver to Deere", color: "bg-series-a" },
  delivery: { label: "Partial outbound", hint: "Part delivered to Deere", color: "bg-tint-amber-ink" },
  outbound: { label: "Outbound", hint: "Delivered to Deere in full", color: "bg-age-green-ink" },
};
const AGE = {
  red: { label: "90+ days", color: "bg-age-red-ink" },
  yellow: { label: "60–89 days", color: "bg-age-yellow-ink" },
  green: { label: "30–59 days", color: "bg-age-green-ink" },
  none: { label: "Under 30 days or no Effective Firm Date", color: "bg-neutral-300" },
} as const;

function Card({ title, description, info, action, children, className = "" }: {
  title: string; description?: string; info?: ReactNode; action?: ReactNode; children: ReactNode; className?: string;
}) {
  return (
    // The header's action (e.g. the period switch) goes under the title when the card itself is narrow (container query).
    <section className={`@container flex flex-col overflow-hidden rounded-lg border border-line bg-surface shadow-card ${className}`}>
      <header className="flex flex-col gap-3 px-4 pb-4 pt-5 sm:px-6 sm:pt-6 @xl:flex-row @xl:items-start @xl:justify-between">
        <div className="min-w-0">
          <h2 className="flex items-center gap-1.5 text-lg font-semibold text-ink">{title}{info && <InfoTip label={`About ${title}`}>{info}</InfoTip>}</h2>
          {description && <p className="mt-0.5 text-sm text-ink-muted">{description}</p>}
        </div>
        {action}
      </header>
      <div className="flex-1 px-4 pb-5 sm:px-6 sm:pb-6">{children}</div>
    </section>
  );
}

// A figure card: tinted icon and label, the value (`extra`: amounts in other currencies), a detail line and, below,
// optional content (e.g. a progress bar). `size="lg"` for the three money figures. `href` makes it a link.
function StatCard({ label, value, extra, detail, icon, tint, href, onClick, size = "md", tone, info, children }: {
  label: string; value: string; extra?: string; detail?: ReactNode; icon: ReactNode; tint: Tint; href?: string;
  onClick?: () => void; size?: "md" | "lg"; tone?: "bad"; info?: ReactNode; children?: ReactNode;
}) {
  const body = (
    <>
      <div className="flex items-center gap-2 text-sm font-medium text-ink-muted">
        <span aria-hidden className={`flex h-7 w-7 items-center justify-center rounded-md ${TINTS[tint].chip}`}>{icon}</span>
        <span className="min-w-0 flex-1 leading-tight">{label}</span>
        {info && <InfoTip label={`About ${label}`}>{info}</InfoTip>}
      </div>
      <p className={`tabular mt-3 font-bold tracking-tight ${size === "lg" ? "text-3xl" : "text-2xl"} ${tone === "bad" ? "text-age-red-ink" : "text-neutral-900"}`}>{value}</p>
      {extra && <p className="tabular mt-0.5 text-sm font-semibold text-ink">+ {extra}</p>}
      {detail && <p className="mt-1 text-sm text-ink-muted">{detail}</p>}
      {children}
    </>
  );
  const className = `block w-full text-left rounded-lg border border-line bg-gradient-to-b ${TINTS[tint].wash} via-white to-white px-5 py-5 shadow-card sm:px-6`;
  if (onClick) {
    // A div acting as a button: the card holds its InfoTip, itself a <button>.
    return (
      <div role="button" tabIndex={0} onClick={onClick}
           onKeyDown={(e) => { if (e.target === e.currentTarget && (e.key === "Enter" || e.key === " ")) { e.preventDefault(); onClick(); } }}
           className={`${className} cursor-pointer transition-all duration-200 hover:-translate-y-0.5 hover:border-neutral-300 focus:outline-none focus-visible:ring-2 focus-visible:ring-accent/40`}>{body}</div>
    );
  }
  return href
    ? <Link href={href} className={`${className} transition-all duration-200 hover:-translate-y-0.5 hover:border-neutral-300`}>{body}</Link>
    : <div className={className}>{body}</div>;
}

export default function DashboardPage() {
  const { data, error, loading, reload } = useApi<Stats>("/api/stats");
  // Partial outbound / Outbound cards: counted as the Orders page lists them (its tabs), with old deliveries Deere
  // dropped since; the Dashboard's own figures when Orders cannot be read.
  const me = useSession().user;
  const listed = useApi<OrdersSummary>(can(me, "orders") ? "/api/orders/summary" : null, { today: todayParam(), dashboard: 1 });
  // Order whose Order details panel is open (from Next shipments or a part's open orders).
  const [order, setOrder] = useState<DashboardOrder | null>(null);
  // Slider of orders matching a clicked KPI card or pipeline step.
  const [ordersSlider, setOrdersSlider] = useState<OrdersSliderConfig | null>(null);
  // Slider of the rows behind a money figure (Fulfilment, Total Open Value, YTD), adding up to the card.
  const [figureSlider, setFigureSlider] = useState<FigureSliderConfig | null>(null);
  // Slider of a card's orders grouped by Deere PO (Open orders, Partial outbound, Outbound).
  const [poSlider, setPoSlider] = useState<PoSliderConfig | null>(null);

  const canUpload = can(me, "orders", "edit");
  const header = (
    <PageHeader
      title="Dashboard"
      description="Open orders with Deere and vendors, where they stand, and Deere's spend with SASH this financial year."
      actions={<div className="flex flex-wrap items-center gap-2"><BusinessPicker />
        {/* Uploading is an Orders action: only for users who may edit the Orders. */}
        {canUpload && <Link href="/orders?upload=1"><Button variant="primary"><UploadIcon size={15} />Upload data dump file</Button></Link>}</div>}
    />
  );

  if (error) return <>{header}<Alert title="Could not load the dashboard">{error.message}</Alert></>;
  if (loading && !data) return <>{header}<DashboardSkeleton /></>;
  if (!data) return null;

  const { latest, totals, money, overview } = data;
  if (!latest) {
    return (
      <>
        {header}
        <section className="rounded-lg border border-line bg-surface shadow-card">
          <EmptyState title="No uploads yet" description="Upload the first Supplier Requirements export to see the order values."
                      action={<Link href="/orders"><Button variant="primary">Go to Orders</Button></Link>} />
        </section>
      </>
    );
  }

  const attention = [
    overview.kpis.overdue.count > 0 && {
      text: `${plural(overview.kpis.overdue.count, "order")} past the ship date and not dispatched yet`,
      onClick: () => setOrdersSlider({ title: "Past ship date", description: "Late open orders not dispatched yet", filters: { type: "Firm,Order", timing: "overdue", status: "none,received", late: 1 }, icon: <AlertIcon size={18} /> , shipDate: true }),
    },
    totals.open_conflicts > 0 && { text: `${totals.open_conflicts} Commodity Type conflict${totals.open_conflicts === 1 ? "" : "s"} to review`, href: "/products?conflicts=open" },
    totals.in_progress > 0 && { text: `${totals.in_progress} upload${totals.in_progress === 1 ? " is" : "s are"} processing`, href: "/orders" },
  ].filter(Boolean) as ({ text: string; href: string; onClick?: undefined } | { text: string; onClick: () => void; href?: undefined })[];

  const { kpis } = overview;
  const usd = moneyIn(money.open_sale.currency);
  const sale = money.open_sale;
  const supplier = money.open_supplier;
  const ytd = money.ytd_customer_spend;

  return (
    <CurrencyContext.Provider value={money.open_sale.currency}>
      {header}
      <div className="space-y-5">
        {attention.length > 0 && (
          <div className="flex animate-fade-in flex-wrap items-center gap-x-5 gap-y-2 rounded-lg border border-neutral-300 border-l-4 border-l-neutral-900 bg-white px-6 py-4 text-sm shadow-card">
            <span className="inline-flex items-center gap-2 font-semibold text-neutral-900"><AlertIcon size={15} />Needs attention</span>
            {attention.map((a) => (
              a.onClick ? (
                <button key={a.text} type="button" onClick={a.onClick} className="cursor-pointer text-neutral-700 underline decoration-neutral-300 underline-offset-2 hover:text-neutral-900 hover:decoration-neutral-900">{a.text}</button>
              ) : (
                <Link key={a.text} href={a.href!} className="text-neutral-700 underline decoration-neutral-300 underline-offset-2 hover:text-neutral-900 hover:decoration-neutral-900">{a.text}</Link>
              )
            ))}
          </div>
        )}

        <DashboardAiAnalysisSection />

        {/* Money (Dashboard::Money). */}
        <div className="grid gap-4 sm:grid-cols-2 xl:grid-cols-3">
          {!money.open_sale.currency && (
            <div className="md:col-span-3">
              <Alert tone="warning" title="DTP and GMBH use different currencies">
                In All, Deere amounts of both are added up without a currency. Choose DTP or GMBH in the top bar for exact values.
              </Alert>
            </div>
          )}
          <StatCard size="lg" label="Total Open Value (Sale)" info={<>Value of Deere orders <b>not yet delivered</b>: the Firm and Order rows the Orders page lists as open (latest upload, orders kept from an older Deere file, and manual orders), without a &quot;Delivered to Deere&quot; (Outbound) status. Value = the Quantity Deere still lists open × Unit Price ÷ 100 (Deere prices are per 100 pcs), so it equals Pending as per DTP; an order kept from an older Deere file is counted but has no open value. Freight already billed on a SASH Inc invoice is not open, even while Deere&apos;s file still lists it. In the business&apos;s currency (Settings). Forecast is not counted.</>} icon={<BoxIcon size={16} />} tint="violet"
                    onClick={() => setFigureSlider({ kind: "lines", figure: "pending_dtp", qtyLabel: "Open Quantity", title: "Total Open Value (Sale)", description: "The Quantity John Deere still lists open on each order line, at John Deere's price (Admin Settings → Businesses)", icon: <BoxIcon size={18} /> })}
                    value={usd(sale.amount)}
                    detail={ordersText(sale.orders, sale.without_price)} />
          <StatCard size="lg" label="Total Open Value (Supplier)" info={<>What vendors <b>still owe</b>: each vendor PO&apos;s quantity not yet received at SASH Faridabad (PO quantity − goods received on Purchase Received) × the vendor&apos;s unit price, whatever the Deere order&apos;s status. POs priced in USD, EUR or GBP are turned into rupees at the exchange rates in Admin Settings → Businesses. A PO without a price is listed with no value (unknown, not counted). GMBH&apos;s 45… POs are left out.</>} icon={<TruckIcon size={16} />} tint="amber"
                    onClick={() => setFigureSlider({ kind: "supplier", title: "Total Open Value (Supplier)", description: "Vendor POs with quantity still to receive at SASH Faridabad, with the price used for each", icon: <TruckIcon size={18} /> })}
                    value={supplier.by_currency.length ? formatMoney(supplier.in_inr.amount, "INR") : "—"}
                    detail={plural(supplier.orders, "vendor PO")} />
          <StatCard size="lg" label="YTD Customer Spend with SASH" info={<>Value of the goods <b>delivered to Deere from 1 April</b> (start of the financial year) to today: DTP on SASH Inc invoices (by invoice date), GMBH by Deere&apos;s Cumulative Receipt Quantity (by the day it rose in Deere&apos;s daily file). DTP at the price on the SASH Inc invoice (what was billed), GMBH at Deere&apos;s Unit Price ÷ 100 (the price setting in Admin Settings → Businesses), in the business&apos;s currency (Settings). Freight is not counted. Goods Deere has received but SASH Inc has not invoiced yet are not counted here (they are in Delivered to Deere).</>} icon={<CalendarIcon size={16} />} tint="aqua"
                    onClick={() => setFigureSlider({ kind: "ytd", title: "YTD Customer Spend with SASH", description: `Goods delivered to John Deere from ${formatDate(ytd.from)} to ${formatDate(ytd.to)}`, icon: <CalendarIcon size={18} /> })}
                    value={usd(ytd.amount)}
                    detail={`${formatDate(ytd.from)} – ${formatDate(ytd.to)} · ${formatCount(ytd.orders)} ${ytd.orders === 1 ? "delivery" : "deliveries"}${ytd.without_price ? ` · ${formatCount(ytd.without_price)} without a price` : ""}`} />
        </div>

        {/* Operations (Dashboard::Overview). */}
        <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-3 xl:grid-cols-6">
          <StatCard label="Open orders" info={<>Firm and Order orders <b>not yet delivered to Deere</b>, counted row by row as the Orders page lists them (each row of a combined order counts, and orders kept from an older Deere file too). The amount is their value.</>} icon={<FileIcon size={16} />} tint="neutral"
                    onClick={() => setPoSlider({ title: "Open orders", description: "Firm and Order orders not yet delivered to Deere", filters: { type: "Firm,Order" }, icon: <FileIcon size={18} /> , view: "open" })}
                    value={formatCount(kpis.open.count)} detail={`${usd(kpis.open.value, true)} · Firm and Order`} />
          <StatCard label="Shipping in 30 days" info={<>Open orders with a <b>ship date from today to 30 days ahead</b>, and their value. They are listed in Next shipments.</>} icon={<CalendarIcon size={16} />} tint="violet"
                    onClick={() => setOrdersSlider({ title: "Shipping in 30 days", description: `Open orders due by ${formatDate(addDays(30))}`, filters: { type: "Firm,Order", timing: "next30" }, icon: <CalendarIcon size={18} /> , shipDate: true })}
                    value={formatCount(kpis.due_30.count)} detail={`${usd(kpis.due_30.value, true)} due by ${formatDate(addDays(30))}`} />
          <StatCard label="Past ship date" info={<>Orders whose <b>ship date has passed</b> and that are <b>not dispatched yet</b> (still with SASH India or the vendor): the late orders that still need action, and their value. Rows covered by goods sent on an earlier ship date of the same PO line, rows Deere lists at Quantity 0 and freight charges are not counted. Dispatched orders are on Orders → Dispatched. A combined order counts by its last ship date. Below, apart: late rows partly sent that still have quantity to dispatch.</>} icon={<AlertIcon size={16} />} tint="dec" tone={kpis.overdue.count ? "bad" : undefined}
                    onClick={() => setOrdersSlider({ title: "Past ship date", description: "Late open orders not dispatched yet", filters: { type: "Firm,Order", timing: "overdue", status: "none,received", late: 1 }, icon: <AlertIcon size={18} /> , shipDate: true })}
                    value={formatCount(kpis.overdue.count)} detail={`${usd(kpis.overdue.value, true)} not dispatched yet`
                      + (kpis.overdue_partial?.count ? ` · ${formatCount(kpis.overdue_partial.count)} more partly sent (${formatCount(Number(kpis.overdue_partial.qty))} pcs, ${usd(kpis.overdue_partial.value, true)} still to send)` : "")} />
          <StatCard label="PO coverage" info={<>Share of the <b>open order value that already has a vendor PO</b> (Generate PO). A vendor PO covers its order up to its quantity (a PO for half the open quantity covers half the value). Freight is not counted. Below: open orders with a Quantity and no PO yet.</>} icon={<CheckIcon size={16} />} tint="aqua"
                    onClick={() => setOrdersSlider({ title: "Orders without vendor PO", description: "Open orders without a vendor PO generated yet", filters: { type: "Firm,Order", po: "none" }, icon: <CheckIcon size={18} />, noVendorPo: true })}
                    value={`${kpis.po_coverage.percent.toLocaleString("en-US", { maximumFractionDigits: 1 })}%`}
                    detail={`${plural(kpis.po_coverage.without_po.count, "open order")} without a vendor PO`}>
            <Progress percent={kpis.po_coverage.percent} />
          </StatCard>
          <StatCard label="Partial outbound" info={<>Firm and Order orders with <b>part of the quantity delivered to Deere</b>: on SASH Inc invoices or by Deere&apos;s receipts (Cumulative Receipt Quantity). The remaining balance is still to deliver.</>} icon={<TruckIcon size={16} />} tint="amber"
                    onClick={() => setPoSlider({ title: "Partial outbound", description: "Orders with part of the quantity delivered to Deere", filters: { status: "delivery" }, icon: <TruckIcon size={18} /> , view: "partial" })}
                    value={formatCount(listed.data?.partial_outbound ?? kpis.partial_outbound?.count ?? 0)} detail="Part delivered to Deere, as listed on Orders" />
          <StatCard label="Outbound (fulfilled)" info={<>Orders <b>delivered to Deere in full</b>: Outbound mark, fulfilled on SASH Inc invoices, or all that was sent received by Deere (Deere&apos;s Cumulative Receipt Quantity), including orders Deere no longer lists. Freight billed on a SASH Inc invoice counts as delivered.</>} icon={<CheckIcon size={16} />} tint="inc"
                    onClick={() => setPoSlider({ title: "Outbound (fulfilled)", description: "Orders delivered to Deere in full", filters: { status: "outbound" }, icon: <CheckIcon size={18} /> , view: "outbound" })}
                    value={formatCount(listed.data?.fulfilled ?? kpis.outbound?.count ?? 0)} detail="Delivered to Deere in full: the Orders fulfilled tab" />
        </div>

        {can(me, "orders") && <FulfilmentSection onSelectFigure={setFigureSlider} />}

        <div className="grid gap-5 xl:grid-cols-3">
          <SaleChart points={sale.by_date} />
          <Card title="Open Value (Supplier) by vendor" info={<>Total Open Value (Supplier) split by <b>vendor</b>: one slice per vendor, with its amount and share. Amounts in other currencies are turned into rupees at the exchange rates in Admin Settings → Businesses.</>} description="Vendor POs not yet received at SASH Faridabad">
            {supplier.by_currency.length === 0 ? <Empty>No open vendor POs.</Empty> : (
              <PieChart centerValue={formatMoney(supplier.in_inr.amount, "INR", true)} centerLabel="Total"
                        items={supplier.by_vendor_inr.map((v) => ({
                          label: v.vendor, value: Number(v.amount), display: formatMoney(v.amount, "INR", true),
                          // The vendor opens its open POs: each PO's part, Qty, price and value.
                          node: v.vendor_id ? (
                            <button type="button" title={`Open POs of ${v.vendor}`}
                                    onClick={() => setFigureSlider({ kind: "supplier", vendor_id: v.vendor_id, title: v.vendor,
                                                                     description: "Open vendor POs (not yet received at SASH Faridabad) with their cost", icon: <TruckIcon size={18} /> })}
                                    className="max-w-full truncate text-left text-ink underline decoration-neutral-300 underline-offset-2 hover:text-accent hover:decoration-accent">
                              {v.vendor}
                            </button>
                          ) : undefined,
                          hint: [formatMoney(v.amount, "INR"), ...v.foreign.map((f) => `from ${formatMoney(f.amount, f.currency)}`)].join(" "),
                        }))} />
            )}
          </Card>
        </div>

        <div className="grid gap-5 lg:grid-cols-2 xl:grid-cols-3">
          <Card title="Order pipeline" info={<>Open orders by their <b>latest status</b>: No status → Received (at SASH Faridabad) → Dispatched (from Faridabad) → Inbound (at SASH US) → Partial outbound (part delivered to Deere). Orders delivered to Deere (Outbound) are no longer open.</>} description="Open orders by their latest status">
            <Pipeline items={overview.pipeline} onSelect={(status) => setOrdersSlider({ title: `Pipeline: ${STATUS[status].label}`, description: STATUS[status].hint, filters: status === "outbound" ? { status: "outbound" } : { type: "Firm,Order", status: status === "dispatched" ? "dispatch,dispatched" : status }, icon: <TruckIcon size={18} /> })} />
          </Card>
          <Card title="Ageing since Effective Firm Date" info={<>Open orders by <b>days since their Effective Firm Date</b>: 90+ red, 60–89 yellow, 30–59 green; under 30 days or no Effective Firm Date grey. The same colours as on the Orders page.</>} description="Open orders by days since their Effective Firm Date">
            <Ageing items={overview.ageing} onSelect={(band) => setOrdersSlider({ title: `Ageing: ${AGE[band].label}`, description: `Open orders aged ${AGE[band].label} since Effective Firm Date`, filters: { type: "Firm,Order", age: band }, icon: <CalendarIcon size={18} /> , firmDate: true })} />
          </Card>
          <OutlookChart points={overview.outlook} />
        </div>

        <div className="grid gap-5 xl:grid-cols-2">
          <Card title="Top parts by open value" info={<>The <b>8 parts with the most open value</b>, with their open orders and quantity, and their share of the total open value. Click a part for its details: open orders and vendors.</>} description="Parts with the most Firm and Order value not yet delivered">
            <TopParts items={overview.top_parts} total={Number(kpis.open.value)} onOpenOrder={setOrder} />
          </Card>
          <Card title="Next shipments" info={<>The next <b>8 open orders to ship</b> within 30 days, overdue first, with their status and whether a vendor PO has been generated.</>} description="Open orders shipping in the next 30 days, overdue first"
                action={<button type="button" onClick={() => setOrdersSlider({ title: "Next shipments", description: "Open orders shipping in the next 30 days, overdue first", filters: { type: "Firm,Order", timing: "overdue,next30" }, icon: <CalendarIcon size={18} /> , shipDate: true })} className="shrink-0 text-sm text-ink-muted hover:text-ink cursor-pointer">All orders →</button>}>
            <Upcoming items={overview.upcoming} onOpenOrder={setOrder} />
          </Card>
        </div>

        <SpendChart points={ytd.by_date} yearStart={ytd.from} />
      </div>
      {poSlider && <PoSlider config={poSlider} onClose={() => setPoSlider(null)} />}
      {figureSlider && (
        <FigureSlider config={figureSlider} onClose={() => setFigureSlider(null)} onOpenOrder={(o) => setOrder({ ...o, value: "0", status: "none", po: false, order_placed: false, overdue: false })} />
      )}
      {ordersSlider && (
        <OrdersSlider config={ordersSlider} onClose={() => setOrdersSlider(null)} onOpenOrder={(o) => setOrder(o as DashboardOrder)} />
      )}
      {order && (
        // The Orders page's panel; it loads the order itself (only these fields are needed to start).
        <OrderDetailPanel key={`${order.manual ? "m" : "r"}${order.id}`} onClose={() => setOrder(null)} onPlaced={reload} onDeleted={() => { setOrder(null); reload(); }}
                          row={{ id: order.id, manual: order.manual, po_number: order.po_number, po_line_number: order.po_line_number,
                                 part_number: order.part_number, order_type: order.order_type, ship_date: order.ship_date, qty: order.qty,
                                 image_url: order.image_url, images: order.images } as OrderRow} />
      )}
    </CurrencyContext.Provider>
  );
}

const SALE_COLOR = "#3b72e0";
const FORECAST_COLOR = "#a5b8f0";
const SPEND_COLOR = "#0f9f6e";
const ahead = (period: Period) => (period === "month" ? "this month by week" : `next ${period === "6m" ? "6" : "12"} months`);

// Open Value (Sale) by ship date: this month by week, the next 6 or 12 months. Open orders already past the period's
// start (overdue) are shown apart, above the chart.
function SaleChart({ points }: { points: DateAmount[] }) {
  const usd = useMoney();
  const [period, setPeriod] = useState<Period>("6m");
  const all = groupByPeriod(points.map((p) => ({ date: p.date, values: [Number(p.amount)] })), period, { ahead: true, earlier: true, series: 1 });
  const overdue = all.find((b) => b.key === "earlier");
  const bars = all.filter((b) => b.key !== "earlier");
  return (
    <Card title="Open Value (Sale) by ship date" className="xl:col-span-2" action={<PeriodToggle value={period} onChange={setPeriod} />}
          info={<>Open order value (as in Total Open Value (Sale)) by <b>ship date</b>: this month by week, or the next 6 or 12 months by month. <b>Overdue</b> is the value of open orders whose ship date is before the period shown. Hover the chart for exact amounts.</>}
          description={`Firm and Order orders not yet delivered to Deere, ${ahead(period)}`}>
      {points.length === 0 ? <Empty>No open orders.</Empty> : (
        <>
          {overdue && (
            <p className="mb-3 inline-flex items-center gap-2 rounded-md bg-age-red px-2.5 py-1 text-xs text-age-red-ink">
              <AlertIcon size={13} /><span><b className="tabular">{usd(overdue.values[0]!)}</b> overdue (ship date {overdue.sublabel})</span>
            </p>
          )}
          <TimeChart items={bars} series={[{ label: "Open value", color: SALE_COLOR }]} format={(v) => usd(v, true)} exact={(v) => usd(v)} />
        </>
      )}
    </Card>
  );
}

// Demand outlook: confirmed (Firm + Order) and Forecast value by ship date, ahead, stacked.
function OutlookChart({ points }: { points: DashboardOverview["outlook"] }) {
  const usd = useMoney();
  const [period, setPeriod] = useState<Period>("6m");
  const bars = groupByPeriod(points.map((p) => ({ date: p.date, values: [Number(p.firm), Number(p.forecast)] })), period, { ahead: true, series: 2 });
  return (
    <Card title="Demand outlook" className="lg:col-span-2 xl:col-span-1" action={<PeriodToggle value={period} onChange={setPeriod} />}
          info={<>Value of Deere&apos;s orders by <b>ship date from this month on</b>: confirmed orders (Firm + Order) and <b>Forecast</b> stacked, including orders already delivered. Shows the demand coming up.</>}
          description={`Confirmed orders and forecast by ship date, ${ahead(period)}`}>
      <TimeChart items={bars} series={[{ label: "Firm + Order", color: SALE_COLOR }, { label: "Forecast", color: FORECAST_COLOR }]}
                 format={(v) => usd(v, true)} exact={(v) => usd(v)} />
    </Card>
  );
}

// Customer spend with SASH by ship date: this month by week, the last 6 months, or this financial year.
function SpendChart({ points, yearStart }: { points: DateAmount[]; yearStart: string }) {
  const usd = useMoney();
  const [period, setPeriod] = useState<Period>("year");
  const bars = groupByPeriod(points.map((p) => ({ date: p.date, values: [Number(p.amount)] })), period, { yearStart, series: 1 });
  return (
    <Card title="Customer Spend with SASH" action={<PeriodToggle value={period} onChange={setPeriod} />}
          info={<>Deere&apos;s Firm and Order order value by <b>ship date</b>: this month by week, the last 6 months, or this financial year by month (adds up to YTD Customer Spend).</>}
          description={`Firm and Order orders by ship date, ${period === "year" ? `financial year from ${formatDate(yearStart)}` : period === "6m" ? "last 6 months" : "this month by week"}`}>
      <TimeChart items={bars} series={[{ label: "Spend", color: SPEND_COLOR }]} format={(v) => usd(v, true)} exact={(v) => usd(v)} />
    </Card>
  );
}

function addDays(days: number) {
  const d = new Date();
  d.setDate(d.getDate() + days);
  return d.toLocaleDateString("en-CA");
}

function Empty({ children }: { children: ReactNode }) {
  return <p className="py-10 text-center text-sm text-ink-muted">{children}</p>;
}

function Progress({ percent }: { percent: number }) {
  return (
    <div className="mt-3 h-2 overflow-hidden rounded-full bg-neutral-100" role="progressbar" aria-valuenow={percent} aria-valuemin={0} aria-valuemax={100}>
      <div className="h-full rounded-full bg-tint-aqua-ink transition-[width] duration-500" style={{ width: `${Math.min(percent, 100)}%` }} />
    </div>
  );
}

// Each status step with its number of open orders, their value and a bar against the largest step; a step opens its
// orders in the orders slider.
function Pipeline({ items, onSelect }: { items: DashboardOverview["pipeline"]; onSelect: (status: PipelineStatus) => void }) {
  const usd = useMoney();
  const max = Math.max(1, ...items.map((i) => i.count));
  return (
    <ol className="-mx-2 space-y-1">
      {items.map((item, i) => (
        <li key={item.status}>
          <button type="button" onClick={() => onSelect(item.status)} className="block w-full text-left rounded-md px-2 py-1.5 transition-colors hover:bg-neutral-50 cursor-pointer">
          <div className="mb-1.5 flex items-baseline justify-between gap-3 text-sm">
            <span className="flex min-w-0 items-center gap-2">
              <span className="flex h-5 w-5 shrink-0 items-center justify-center rounded-full bg-neutral-100 text-2xs font-semibold text-ink-muted">{i + 1}</span>
              <span className="truncate font-medium text-ink" title={STATUS[item.status].hint}>{STATUS[item.status].label}</span>
            </span>
            <span className="tabular shrink-0 text-ink">{formatCount(item.count)}<span className="ml-1.5 text-xs text-ink-muted">{usd(item.value, true)}</span></span>
          </div>
          <div className="h-2 overflow-hidden rounded-full bg-neutral-100">
            <div className={`h-full rounded-full transition-[width] duration-500 ${STATUS[item.status].color}`}
                 style={{ width: `${Math.max((item.count / max) * 100, item.count ? 2 : 0)}%` }} />
          </div>
          <p className="mt-1 text-xs text-ink-faint">{STATUS[item.status].hint}</p>
          </button>
        </li>
      ))}
    </ol>
  );
}

// One stacked bar of the age groups (share of open orders), then each group with its orders and value.
function Ageing({ items, onSelect }: { items: DashboardOverview["ageing"]; onSelect: (band: "red" | "yellow" | "green") => void }) {
  const usd = useMoney();
  const total = items.reduce((a, i) => a + i.count, 0);
  return (
    <div>
      <div className="flex h-3 overflow-hidden rounded-full bg-neutral-100">
        {total > 0 && items.map((item) => item.count ? (
          <div key={item.band} className={AGE[item.band].color} style={{ width: `${(item.count / total) * 100}%` }}
               title={`${AGE[item.band].label}: ${plural(item.count, "order")}`} />
        ) : null)}
      </div>
      <ul className="-mx-2 mt-5 divide-y divide-neutral-100">
        {items.map((item) => {
          const row = (
            <>
              <span aria-hidden className={`h-2.5 w-2.5 shrink-0 rounded-sm ${AGE[item.band].color}`} />
              <span className="min-w-0 flex-1 truncate text-ink">{AGE[item.band].label}</span>
              <span className="tabular text-ink">{formatCount(item.count)}</span>
              <span className="tabular w-16 text-right text-xs text-ink-muted">{usd(item.value, true)}</span>
              <span className="tabular w-10 text-right text-xs text-ink-muted">{total ? Math.round((item.count / total) * 100) : 0}%</span>
            </>
          );
          // Each colour group opens its orders (the Age group filter); the uncoloured rest has no filter.
          return (
            <li key={item.band}>
              {item.band === "none"
                ? <span className="flex items-center gap-3 px-2 py-2.5 text-sm">{row}</span>
                : <button type="button" onClick={() => onSelect(item.band as "red" | "yellow" | "green")} className="-mx-0 flex w-full text-left items-center gap-3 rounded-md px-2 py-2.5 text-sm transition-colors hover:bg-neutral-50 cursor-pointer">{row}</button>}
            </li>
          );
        })}
      </ul>
    </div>
  );
}

// Each part opens its detail panel (PartPanel).
function TopParts({ items, total, onOpenOrder }: { items: DashboardOverview["top_parts"]; total: number; onOpenOrder: (order: DashboardOrder) => void }) {
  const usd = useMoney();
  const [open, setOpen] = useState<DashboardOverview["top_parts"][number] | null>(null);
  if (items.length === 0) return <Empty>No open orders.</Empty>;
  const max = Math.max(1, ...items.map((p) => Number(p.value)));
  return (
    <>
      <ul className="-mx-4 divide-y divide-neutral-100 border-t border-line sm:-mx-6">
        {items.map((p, i) => (
          <li key={p.part_number}>
            <button type="button" onClick={() => setOpen(p)} aria-haspopup="dialog"
                    className={`flex w-full items-center gap-3 px-4 py-3 text-left transition-colors hover:bg-neutral-50 sm:px-6 ${open?.part_number === p.part_number ? "bg-tint-violet/40" : ""}`}>
              <span className="tabular w-5 shrink-0 text-xs font-semibold text-ink-faint">{i + 1}</span>
              <PartThumbnail imageUrl={p.image_url} images={p.images} alt={p.part_number} size="md" />
              <span className="min-w-0 flex-1">
                <span className="block truncate font-medium text-ink">{p.part_number}</span>
                <span className="block truncate text-xs text-ink-muted" title={p.description ?? undefined}>
                  {p.description ?? "—"} · {plural(p.orders, "order")} · {formatQty(p.qty)} pcs
                </span>
                <span className="mt-1.5 block h-1.5 overflow-hidden rounded-full bg-neutral-100">
                  <span className="block h-full rounded-full bg-tint-violet-ink" style={{ width: `${(Number(p.value) / max) * 100}%` }} />
                </span>
              </span>
              <span className="shrink-0 text-right">
                <span className="tabular block font-semibold text-ink">{usd(p.value, true)}</span>
                <span className="tabular block text-xs text-ink-muted">{total ? Math.round((Number(p.value) / total) * 100) : 0}% of open</span>
              </span>
            </button>
          </li>
        ))}
      </ul>
      {open && <PartPanel part={open} total={total} onClose={() => setOpen(null)} onOpenOrder={(o) => { setOpen(null); onOpenOrder(o); }} />}
    </>
  );
}

// The columns of a part panel's open orders and vendors tables (Columns chooses and orders them per user); `sort`: the
// key the header sorts by.
const PART_ORDER_COLUMNS: ColumnDef[] = [
  { key: "po", label: "PO & Line", sort: "po_number" },
  { key: "ship_date", label: "Ship Date", sort: "ship_date" },
  { key: "qty", label: "Quantity", sort: "qty", align: "right" },
  { key: "value", label: "Value", sort: "value", align: "right" },
  { key: "status", label: "Status", sort: "status" },
  { key: "vendor_po", label: "Vendor PO", sort: "vendor_po" },
];
const PART_VENDOR_COLUMNS: ColumnDef[] = [
  { key: "vendor", label: "Vendor", sort: "vendor_name" },
  { key: "moq", label: "MOQ", sort: "moq", align: "right" },
  { key: "price", label: "Price", sort: "price", align: "right" },
];
// A cell's padding by its place in the row: the first and last get the wider outer padding.
const edgePad = (n: number, count: number) => (n === 0 ? "pl-5 pr-3" : n === count - 1 ? "pl-3 pr-5" : "px-3");

// Side panel of one part from Top parts: what is open (value, orders, quantity), its MOQ and Deere's price, every
// open order, and the vendors that supply it with their price and MOQ.
function PartPanel({ part, total, onClose, onOpenOrder }: {
  part: DashboardOverview["top_parts"][number]; total: number; onClose: () => void; onOpenOrder: (order: DashboardOrder) => void;
}) {
  const usd = useMoney();
  const vendors = useApi<{ data: ProductVendor[] }>(part.product_id ? `/api/products/${part.product_id}/vendors` : null);
  const overdue = part.open_orders.filter((o) => o.overdue);
  const [orderSort, setOrderSort] = useState<string>("ship_date");
  const [orderDir, setOrderDir] = useState<SortDirection>("asc");
  const [vendorSort, setVendorSort] = useState<string>("vendor_name");
  const [vendorDir, setVendorDir] = useState<SortDirection>("asc");
  const orderColumns = useTableColumns("dashboard_part_orders", PART_ORDER_COLUMNS);
  const vendorColumns = useTableColumns("dashboard_part_vendors", PART_VENDOR_COLUMNS);

  const toggleOrderSort = (key: string) => {
    if (orderSort === key) setOrderDir((d) => (d === "asc" ? "desc" : "asc"));
    else {
      setOrderSort(key);
      setOrderDir(key === "qty" || key === "value" ? "desc" : "asc");
    }
  };

  const toggleVendorSort = (key: string) => {
    if (vendorSort === key) setVendorDir((d) => (d === "asc" ? "desc" : "asc"));
    else {
      setVendorSort(key);
      setVendorDir(key === "moq" || key === "price" ? "desc" : "asc");
    }
  };

  const sortedOrders = [...part.open_orders].sort((a, b) => {
    let cmp = 0;
    if (orderSort === "ship_date") cmp = a.ship_date.localeCompare(b.ship_date);
    else if (orderSort === "po_number") cmp = `${a.po_number}/${a.po_line_number}`.localeCompare(`${b.po_number}/${b.po_line_number}`);
    else if (orderSort === "qty") cmp = Number(a.qty) - Number(b.qty);
    else if (orderSort === "value") cmp = Number(a.value) - Number(b.value);
    else if (orderSort === "status") cmp = (a.status || "").localeCompare(b.status || "");
    else if (orderSort === "vendor_po") {
      const va = a.order_placed ? 2 : a.po ? 1 : 0;
      const vb = b.order_placed ? 2 : b.po ? 1 : 0;
      cmp = va - vb;
    }
    return orderDir === "desc" ? -cmp : cmp;
  });

  const sortedVendors = [...(vendors.data?.data ?? [])].sort((a, b) => {
    let cmp = 0;
    if (vendorSort === "vendor_name") cmp = a.vendor_name.localeCompare(b.vendor_name);
    else if (vendorSort === "moq") cmp = (Number(a.moq) || 0) - (Number(b.moq) || 0);
    else if (vendorSort === "price") cmp = (Number(a.price_amount) || 0) - (Number(b.price_amount) || 0);
    return vendorDir === "desc" ? -cmp : cmp;
  });

  const stats: [string, ReactNode][] = [
    ["Open value", <>{usd(part.value)}<span className="ml-1 text-xs font-normal text-ink-muted">{total ? Math.round((Number(part.value) / total) * 100) : 0}% of all open</span></>],
    ["Open orders", <>{formatCount(part.orders)}{overdue.length > 0 && <span className="ml-1 text-xs font-medium text-age-red-ink">{formatCount(overdue.length)} overdue</span>}</>],
    ["Open quantity", `${formatQty(part.qty)} pcs`],
    ["MOQ", part.moq ? formatQty(part.moq) : "—"],
    ["Deere price", part.customer_price ? <>{usd(Number(part.customer_price))}<span className="ml-1 text-xs font-normal text-ink-muted">/ 100 pcs</span></> : "—"],
  ];
  return (
    <Sheet open wide onClose={onClose} title={part.part_number} description={part.description ?? "Part details"}
           icon={<PartThumbnail imageUrl={part.image_url} images={part.images} alt={part.part_number} size="md" fallbackIcon={<BoxIcon size={18} />} />}>
      <div className="space-y-4">
        <dl className="grid grid-cols-2 gap-px overflow-hidden rounded-lg border border-line bg-line shadow-card sm:grid-cols-3 lg:grid-cols-5">
          {stats.map(([label, value]) => (
            <div key={label} className="bg-white px-4 py-3">
              <dt className="text-xs text-ink-muted">{label}</dt>
              <dd className="tabular mt-0.5 font-semibold text-ink">{value}</dd>
            </div>
          ))}
        </dl>

        <section className="overflow-hidden rounded-lg border border-line bg-white shadow-card">
          <header className="flex items-center justify-between border-b border-neutral-100 px-5 py-3">
            <h3 className="text-xs font-semibold uppercase tracking-wider text-ink-muted">Open orders</h3>
            <span className="flex items-center gap-1 text-xs text-ink-muted">
              {plural(part.open_orders.length, "order")}
              {sortedOrders.length > 0 && <ColumnsMenu {...orderColumns.menu} />}
            </span>
          </header>
          {sortedOrders.length === 0 ? (
            <p className="px-5 py-6 text-center text-sm text-ink-muted">No open orders.</p>
          ) : (
            <div className="overflow-x-auto">
              <table className="w-full text-left text-sm">
                <thead>
                  <tr className="border-b border-line bg-neutral-50/75 text-2xs font-semibold uppercase tracking-wider text-ink-muted">
                    {orderColumns.shown.map((c, n) => orderColumns.head(c, (
                      <SortTh key={c.key} label={c.label} sortKey={c.sort!} align={c.align} sort={orderSort} direction={orderDir} onSort={toggleOrderSort}
                              className={`py-2.5 ${edgePad(n, orderColumns.shown.length)}`} />
                    )))}
                  </tr>
                </thead>
                <tbody className="divide-y divide-neutral-100">
                  {sortedOrders.map((o) => {
                    const overdue = o.overdue;
                    const count = orderColumns.shown.length;
                    return (
                      <tr key={`${o.manual ? "m" : "r"}${o.id}`} onClick={() => onOpenOrder(o)} className="cursor-pointer transition-colors hover:bg-neutral-50/80">
                        {orderColumns.shown.map((c, n) => {
                          const cls = `whitespace-nowrap py-2.5 ${edgePad(n, count)}`;
                          switch (c.key) {
                            case "po": return (
                              <td key={c.key} className={cls}>
                                <span className="font-medium text-ink">PO {o.po_number}/{o.po_line_number}</span>
                                <span className="block text-2xs text-ink-muted">{o.order_type}{o.manual && " · Manual"}</span>
                              </td>
                            );
                            case "ship_date": return (
                              <td key={c.key} className={cls}>
                                <span className={`tabular block font-medium ${overdue ? "text-age-red-ink font-semibold" : "text-ink"}`}>{formatDate(o.ship_date)}</span>
                                {overdue && <span className="block text-2xs font-semibold uppercase text-age-red-ink">Overdue</span>}
                              </td>
                            );
                            case "qty": return <td key={c.key} className={`tabular text-right font-medium text-ink ${cls}`}>{formatQty(o.qty)} pcs</td>;
                            case "value": return <td key={c.key} className={`tabular text-right font-medium text-ink ${cls}`}>{usd(o.value, true)}</td>;
                            case "status": return <td key={c.key} className={cls}><StatusPill kind={o.status} /></td>;
                            default: return (
                              <td key={c.key} className={cls}>
                                {o.order_placed ? <Badge tone="dark">Order placed</Badge> : o.po ? <Badge tone="up">PO generated</Badge> : <Badge tone="warn">No vendor PO</Badge>}
                              </td>
                            );
                          }
                        })}
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )}
        </section>

        <section className="overflow-hidden rounded-lg border border-line bg-white shadow-card">
          <header className="flex items-center justify-between border-b border-neutral-100 px-5 py-3">
            <h3 className="text-xs font-semibold uppercase tracking-wider text-ink-muted">Vendors</h3>
            {vendors.data && (
              <span className="flex items-center gap-1 text-xs text-ink-muted">
                {plural(vendors.data.data.length, "vendor")}
                {vendors.data.data.length > 0 && <ColumnsMenu {...vendorColumns.menu} />}
              </span>
            )}
          </header>
          {vendors.error ? (
            <p className="px-5 py-4 text-sm text-dec">{vendors.error.message}</p>
          ) : !part.product_id ? (
            <p className="px-5 py-6 text-center text-sm text-ink-muted">This part is not in Products.</p>
          ) : !vendors.data ? (
            <p className="px-5 py-6 text-center text-sm text-ink-muted">Loading…</p>
          ) : vendors.data.data.length === 0 ? (
            <p className="px-5 py-6 text-center text-sm text-ink-muted">No vendor is linked to this part yet.</p>
          ) : (
            <div className="overflow-x-auto">
              <table className="w-full text-left text-sm">
                <thead>
                  <tr className="border-b border-line bg-neutral-50/75 text-2xs font-semibold uppercase tracking-wider text-ink-muted">
                    {vendorColumns.shown.map((c, n) => vendorColumns.head(c, (
                      <SortTh key={c.key} label={c.label} sortKey={c.sort!} align={c.align} sort={vendorSort} direction={vendorDir} onSort={toggleVendorSort}
                              className={`py-2.5 ${edgePad(n, vendorColumns.shown.length)}`} />
                    )))}
                  </tr>
                </thead>
                <tbody className="divide-y divide-neutral-100">
                  {sortedVendors.map((v) => (
                    <tr key={v.id} className="hover:bg-neutral-50/80">
                      {vendorColumns.shown.map((c, n) => {
                        const pad = `py-2.5 ${edgePad(n, vendorColumns.shown.length)}`;
                        switch (c.key) {
                          case "vendor": return <td key={c.key} className={`${pad} font-medium text-ink`}><RelatedLink kind="vendor" value={v.vendor_name} id={v.vendor_id} /></td>;
                          case "moq": return <td key={c.key} className={`tabular ${pad} text-right text-ink-muted`}>{formatMoq(v) ?? "—"}</td>;
                          default: return <td key={c.key} className={`tabular ${pad} text-right font-semibold text-ink`}>{formatPrice(v) ?? "No price"}</td>;
                        }
                      })}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </section>
      </div>
    </Sheet>
  );
}

function Upcoming({ items, onOpenOrder }: { items: DashboardOverview["upcoming"]; onOpenOrder: (order: DashboardOrder) => void }) {
  if (items.length === 0) return <Empty>Nothing ships in the next 30 days.</Empty>;
  return <div className="-mx-4 border-t border-line sm:-mx-6"><OrderList items={items} onOpen={onOpenOrder} /></div>;
}

// Open orders, one line each: ship date (overdue in red), part and PO, status and PO tags, value and quantity. A line
// opens the order's details (`onOpen`).
function OrderList({ items, showPart = true, onOpen }: { items: DashboardOrder[]; showPart?: boolean; onOpen: (order: DashboardOrder) => void }) {
  const usd = useMoney();
  return (
    <ul className="divide-y divide-neutral-100">
      {items.map((o) => {
        const [day, month, year] = formatDate(o.ship_date).split(" ");
        return (
          <li key={`${o.manual ? "m" : "r"}${o.id}`}>
            <button type="button" onClick={() => onOpen(o)} aria-haspopup="dialog"
                    className="flex w-full items-center gap-4 px-4 py-3 text-left transition-colors hover:bg-neutral-50 sm:px-6">
            <span className={`tabular w-16 shrink-0 text-sm font-semibold leading-tight ${o.overdue ? "text-age-red-ink" : "text-ink"}`}>
              {day} {month}
              <span className="block text-2xs font-medium uppercase tracking-wider">{o.overdue ? "Overdue" : year}</span>
            </span>
            <span className="min-w-0 flex-1">
              <span className="block truncate font-medium text-ink">
                {showPart ? <>{o.part_number} <span className="font-normal text-ink-muted">· PO {o.po_number}/{o.po_line_number}</span></> : <>PO {o.po_number}/{o.po_line_number}</>}
              </span>
              <span className="mt-0.5 flex flex-wrap items-center gap-1.5 text-xs">
                <span className="rounded bg-neutral-100 px-1.5 py-0.5 font-medium text-ink-muted">{STATUS[o.status].label}</span>
                {o.order_placed
                  ? <span className="rounded bg-neutral-900 px-1.5 py-0.5 font-medium text-white">Order placed</span>
                  : o.po
                  ? <span className="rounded bg-age-green px-1.5 py-0.5 font-medium text-age-green-ink">PO generated</span>
                  : <span className="rounded bg-age-yellow px-1.5 py-0.5 font-medium text-age-yellow-ink">No vendor PO</span>}
                <span className="text-ink-faint">{o.order_type}</span>
              </span>
            </span>
            <span className="shrink-0 text-right">
              <span className="tabular block font-semibold text-ink">{usd(o.value, true)}</span>
              <span className="tabular block text-xs text-ink-muted">{formatQty(o.qty)} pcs</span>
            </span>
            </button>
          </li>
        );
      })}
    </ul>
  );
}

function DashboardSkeleton() {
  return (
    <div role="status" aria-label="Loading" className="space-y-5">
      <div className="grid gap-4 md:grid-cols-3">
        {Array.from({ length: 3 }, (_, i) => (
          <div key={i} className="rounded-lg border border-line bg-white px-6 py-5 shadow-card">
            <Skeleton className="h-3 w-32" /><Skeleton className="mt-3 h-8 w-40" /><Skeleton className="mt-2 h-3.5 w-48" />
          </div>
        ))}
      </div>
      <div className="grid grid-cols-2 gap-4 lg:grid-cols-4">
        {Array.from({ length: 4 }, (_, i) => <Skeleton key={i} className="h-28 rounded-lg" />)}
      </div>
      <div className="grid gap-5 xl:grid-cols-3">
        <Skeleton className="h-80 rounded-lg xl:col-span-2" />
        <Skeleton className="h-80 rounded-lg" />
      </div>
    </div>
  );
}

// The figure columns of Fulfilment's By business and top parts tables (Columns chooses and orders them per user); the
// headers show each figure's own label ("Pending as per DTP" …).
const FIGURE_COLUMNS: ColumnDef[] = [
  { key: "ordered", label: "Total ordered", align: "right" },
  { key: "delivered", label: "Delivered to Deere", align: "right" },
  { key: "in_transit", label: "In transit", align: "right" },
  { key: "dispatched", label: "Dispatched", align: "right" },
  { key: "pending_dtp", label: "Pending as per Deere's file", align: "right" },
  { key: "pending", label: "Pending to dispatch", align: "right" },
];
const BUSINESS_FIGURE_COLUMNS: ColumnDef[] = [{ key: "business", label: "Business" }, ...FIGURE_COLUMNS];
const PART_FIGURE_COLUMNS: ColumnDef[] = [{ key: "part", label: "Part" }, ...FIGURE_COLUMNS];

// Fulfilment: the Product summary's figures over every Firm / Order order of the current order data, Qty and Deere value
// (Qty × Unit Price ÷ 100), in total and per business in All.
function FulfilmentSection({ onSelectFigure }: { onSelectFigure?: (config: FigureSliderConfig) => void }) {
  const { data, error } = useApi<{ data: Fulfilment }>("/api/orders/fulfilment");
  const [showTop, setShowTop] = useState(false);
  const [topSort, setTopSort] = useState<string>("ordered");
  const [topDir, setTopDir] = useState<SortDirection>("desc");
  const businessColumns = useTableColumns("dashboard_fulfilment_business", BUSINESS_FIGURE_COLUMNS);
  const partColumns = useTableColumns("dashboard_fulfilment_parts", PART_FIGURE_COLUMNS);

  const topParts = data?.data.top_parts;
  const sortedTopParts = useMemo(() => {
    if (!topParts) return [];
    return [...topParts].sort((a, b) => {
      let cmp = 0;
      if (topSort === "part_number") {
        cmp = a.part_number.localeCompare(b.part_number);
      } else {
        const valA = Number((a as unknown as Record<string, string | undefined>)[`revenue_${topSort}`] ?? 0);
        const valB = Number((b as unknown as Record<string, string | undefined>)[`revenue_${topSort}`] ?? 0);
        cmp = valA - valB;
        if (cmp === 0) {
          const qtyA = Number((a as unknown as Record<string, string>)[topSort] ?? 0);
          const qtyB = Number((b as unknown as Record<string, string>)[topSort] ?? 0);
          cmp = qtyA - qtyB;
        }
      }
      return topDir === "desc" ? -cmp : cmp;
    });
  }, [topParts, topSort, topDir]);

  const toggleTopSort = (key: string) => {
    if (topSort === key) setTopDir((d) => (d === "asc" ? "desc" : "asc"));
    else {
      setTopSort(key);
      setTopDir(key === "part_number" ? "asc" : "desc");
    }
  };

  const money = moneyIn(data?.data.currency ?? null);
  if (error) return <Alert title="Could not load the fulfilment figures">{error.message}</Alert>;
  if (!data) return <Skeleton className="h-44 w-full" />;
  const f = data.data;
  const t = f.totals;
  // The business of the view in the "Pending as per …" label: DTP or GMBH; Deere when both are shown.
  const source = f.by_business.length === 1 ? f.by_business[0].business.toUpperCase() : "Deere";

  // The slider of a figure: the order lines behind it, each with its Qty and value of that figure (they add up to the card).
  const FIGURE_SLIDER: Record<string, { title: string; qtyLabel: string; description: string; icon: ReactNode }> = {
    ordered: { title: "Total ordered", qtyLabel: "Ordered", description: "Delivered to John Deere + still open in its latest file, per order line", icon: <FileIcon size={18} /> },
    delivered: { title: "Delivered to John Deere", qtyLabel: "Delivered", description: "Quantity delivered to John Deere on each order line", icon: <CheckIcon size={18} /> },
    in_transit: { title: "In transit", qtyLabel: "In transit", description: "Dispatched from SASH Faridabad, not yet delivered to John Deere, per order line", icon: <TruckIcon size={18} /> },
    dispatched: { title: "Dispatched", qtyLabel: "Dispatched", description: "Quantity dispatched from SASH Faridabad on each order line", icon: <TruckIcon size={18} /> },
    pending_dtp: { title: `Pending as per ${source}`, qtyLabel: "Open Quantity", description: "Quantity still open in John Deere's latest file, per order line", icon: <CalendarIcon size={18} /> },
    pending: { title: "Pending to dispatch", qtyLabel: "To dispatch", description: "Quantity still to dispatch from SASH Faridabad, per order line", icon: <AlertIcon size={18} /> },
  };
  const getFilter = (key: string, business?: string, part?: string): FigureSliderConfig => {
    const f = FIGURE_SLIDER[key] ?? FIGURE_SLIDER.ordered;
    return { kind: "lines", figure: key, qtyLabel: f.qtyLabel, description: f.description, icon: f.icon, business, part_number: part,
             title: part ? `${f.title} · ${part}` : business ? `${f.title} (${business.toUpperCase()})` : f.title };
  };

  const figures: { key: string; label: string; qty: string; value?: string; tint: Tint; icon: ReactNode; info: ReactNode }[] = [
    { key: "ordered", label: "Total ordered", qty: t.ordered, value: t.revenue_ordered, tint: "neutral", icon: <FileIcon size={16} />,
      info: <>Delivered to Deere + Pending as per {source}: what Deere has received plus what it still lists as open in its latest file (Firm and Order).</> },
    { key: "delivered", label: "Delivered to Deere", qty: t.delivered, value: t.revenue_delivered, tint: "inc", icon: <CheckIcon size={16} />,
      info: <>Quantity on SASH Inc invoices to Deere (or an Outbound mark), or what Deere&apos;s file says it has received (Cumulative Receipt Quantity) when that is more, up to what was dispatched. Valued at Deere&apos;s order price (the price setting), not the invoice price.</> },
    { key: "in_transit", label: "In transit", qty: t.in_transit, value: t.revenue_in_transit, tint: "violet", icon: <TruckIcon size={16} />,
      info: <>Dispatched − Delivered: sent from SASH Faridabad, not yet delivered to Deere.</> },
    { key: "dispatched", label: "Dispatched", qty: t.dispatched, value: t.revenue_dispatched, tint: "violet", icon: <TruckIcon size={16} />,
      info: <>Quantity dispatched from SASH Faridabad: SASH India invoices and the dispatched orders list.</> },
    { key: "pending_dtp", label: `Pending as per ${source}`, qty: t.pending_dtp, value: t.revenue_pending_dtp, tint: "amber", icon: <CalendarIcon size={16} />,
      info: <>Firm and Order Quantity still open in Deere&apos;s latest file (the Order summary&apos;s Firm).</> },
    { key: "pending", label: "Pending to dispatch", qty: t.pending, value: t.revenue_pending, tint: "dec", icon: <AlertIcon size={16} />,
      info: <>Pending as per SASH: Total ordered − Dispatched, per PO line (a line dispatched beyond Deere&apos;s Quantity covers the next open lines of that PO line).</> },
  ];
  const several = f.by_business.length > 1;

  // A figure's value (big) and pieces (small) from summary figures (Product summary keys).
  const pick = (row: PartSummaryFigures, key: string) => ({
    qty: (row as unknown as Record<string, string>)[key] ?? "0",
    value: (row as unknown as Record<string, string | undefined>)[`revenue_${key}`],
  });
  const label = (key: string) => figures.find((fig) => fig.key === key)?.label ?? key;
  // One figure's cell: its value and pieces, a click opens its order lines (of business `b` or part `partNumber`).
  const cell = (key: string, row: PartSummaryFigures, m: ReturnType<typeof moneyIn>, b?: string, partNumber?: string) => {
    const c = pick(row, key);
    return (
      <td key={key} className="tabular whitespace-nowrap px-4 py-2.5 text-right">
        <button
          type="button"
          onClick={() => onSelectFigure?.(getFilter(key, b, partNumber))}
          className="text-right hover:underline cursor-pointer group"
        >
          <span className="block font-semibold text-ink group-hover:text-accent">{c.value !== undefined ? m(c.value) : "—"}</span>
          <span className="block text-xs text-ink-muted">{formatQty(c.qty)} pcs</span>
        </button>
      </td>
    );
  };
  return (
    <Card title="Fulfilment" info={<>Totals of every Firm and Order order in the current order data, as the Product and PO summaries count them. Value = Quantity × Deere&apos;s Unit Price ÷ 100, by the price setting in Admin Settings → Businesses: the price each order came with, or (Latest price for every order on) Deere&apos;s latest price for every order. Freight is counted only in Pending as per DTP.</>}>
      <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
        {figures.map((fig) => {
          const config = getFilter(fig.key);
          return (
            <div
              key={fig.key}
              role="button"
              tabIndex={0}
              onClick={() => onSelectFigure?.(config)}
              onKeyDown={(e) => {
                if (e.target === e.currentTarget && (e.key === "Enter" || e.key === " ")) {
                  e.preventDefault();
                  onSelectFigure?.(config);
                }
              }}
              className={`block w-full text-left rounded-lg border border-line bg-gradient-to-b ${TINTS[fig.tint].wash} via-white to-white px-5 py-5 sm:px-6 shadow-card transition-all duration-200 hover:-translate-y-0.5 hover:border-neutral-300 cursor-pointer focus:outline-none focus-visible:ring-2 focus-visible:ring-accent/40`}
            >
              <div className="flex items-center gap-2 text-sm font-medium text-ink-muted">
                <span aria-hidden className={`flex h-7 w-7 items-center justify-center rounded-md ${TINTS[fig.tint].chip}`}>{fig.icon}</span>
                <span className="min-w-0 flex-1 leading-tight">{fig.label}</span>
                <InfoTip label={`About ${fig.label}`}>{fig.info}</InfoTip>
              </div>
              <p className="tabular mt-4 text-3xl font-bold tracking-tight text-neutral-900">{fig.value !== undefined ? money(fig.value) : "—"}</p>
              <p className="tabular mt-1 text-sm text-ink-muted">{formatQty(fig.qty)} pcs</p>
            </div>
          );
        })}
      </div>
      {t.unpriced > 0 && <p className="mt-3 text-xs text-amber-700">{plural(t.unpriced, "order")} without a Deere price, left out of the values.</p>}
      {several && (
        <div className="mt-6">
          <div className="mb-2 flex items-center justify-between gap-2">
            <h3 className="text-sm font-semibold text-ink">By business</h3>
            <span className="flex items-center gap-1"><ColumnsMenu {...businessColumns.menu} /></span>
          </div>
          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <thead>
                <tr className="border-b border-line text-left text-2xs font-semibold uppercase tracking-wider text-ink-faint">
                  {businessColumns.shown.map((c) => businessColumns.head(c, c.key === "business"
                    ? <th key={c.key} className="py-2.5 pr-4 font-semibold">Business</th>
                    : <th key={c.key} className="whitespace-nowrap px-4 py-2.5 text-right font-semibold">{label(c.key)}</th>))}
                </tr>
              </thead>
              <tbody className="divide-y divide-neutral-100">
                {f.by_business.map((b) => (
                  <tr key={b.business}>
                    {businessColumns.shown.map((c) => c.key === "business"
                      ? <td key={c.key} className="py-2.5 pr-4 font-semibold uppercase text-ink">{b.business}</td>
                      : cell(c.key, b, moneyIn(b.currency), b.business))}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}
      {f.top_parts.length > 0 && (
        <div className="mt-6">
          <div className="flex items-center gap-1.5">
            <button type="button" onClick={() => setShowTop((v) => !v)} aria-expanded={showTop}
                    className="inline-flex items-center gap-1.5 rounded-md border border-neutral-300 bg-white px-3 py-1.5 text-sm font-semibold text-ink transition-colors hover:border-neutral-400 hover:bg-subtle">
              <ChevronDownIcon size={15} className={`text-ink-muted transition-transform ${showTop ? "rotate-180" : ""}`} />
              {showTop ? "Hide" : "Show"} top {f.top_parts.length} parts by value ordered
            </button>
            <InfoTip label="About the top parts">The parts with the most Total ordered value, with the same figures as above for each.</InfoTip>
            {showTop && <span className="ml-auto flex items-center gap-1"><ColumnsMenu {...partColumns.menu} /></span>}
          </div>
          {showTop && <div className="mt-3 animate-fade-in overflow-x-auto">
            <table className="w-full text-sm">
              <thead>
                <tr className="border-b border-line bg-neutral-50/75 text-2xs font-semibold uppercase tracking-wider text-ink-muted">
                  {partColumns.shown.map((c) => partColumns.head(c, c.key === "part"
                    ? <SortTh key={c.key} label="Part" sortKey="part_number" sort={topSort} direction={topDir} onSort={toggleTopSort} className="py-2.5 pl-4 pr-3" />
                    : <SortTh key={c.key} label={label(c.key)} sortKey={c.key} align="right" sort={topSort} direction={topDir} onSort={toggleTopSort}
                              className="whitespace-nowrap px-4 py-2.5" />))}
                </tr>
              </thead>
              <tbody className="divide-y divide-neutral-100">
                {sortedTopParts.map((p, i) => (
                  <tr key={p.part_number} className="hover:bg-neutral-50">
                    {partColumns.shown.map((c) => c.key === "part" ? (
                      <td key={c.key} className="py-2.5 pr-4 pl-4">
                        <span className="flex items-center gap-2.5">
                          <span className="tabular w-5 shrink-0 text-xs text-ink-faint">{i + 1}</span>
                          <PartThumbnail imageUrl={p.image_url} images={p.images} alt={p.part_number} size="sm" showFallback />
                          <span className="min-w-0">
                            <RelatedLink kind="part" value={p.part_number}>
                              <span className="block font-semibold text-ink hover:text-accent">{p.part_number}</span>
                            </RelatedLink>
                            {p.description && <span className="block max-w-56 truncate text-xs text-ink-muted" title={p.description}>{p.description}</span>}
                          </span>
                        </span>
                      </td>
                    ) : cell(c.key, p, money, undefined, p.part_number))}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>}
        </div>
      )}
    </Card>
  );
}
