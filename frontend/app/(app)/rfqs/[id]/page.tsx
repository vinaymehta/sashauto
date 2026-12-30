"use client";

import Link from "next/link";
import { useParams, useRouter, useSearchParams } from "next/navigation";
import { useEffect, useRef, useState, type ReactNode } from "react";
import { api, ApiError } from "@/lib/api";
import { formatCount, formatDate, formatDateTime, formatQty } from "@/lib/format";
import type { RfqDetail, RfqLine } from "@/lib/types";
import { AlertIcon, ChevronLeftIcon, DownloadIcon, HistoryIcon, ImageOffIcon, PencilIcon, RefreshIcon, TableIcon } from "@/components/icons";
import { ImageViewer } from "@/components/products/product-images";
import { useToast } from "@/components/toast";
import { useApi } from "@/components/use-api";
import { useTableColumns, type ColumnDef } from "@/components/use-table-columns";
import { InvoiceNumberLink } from "@/components/invoices/invoice-number-link";
import { RelatedLink } from "@/components/orders/related-popover";
import { Dropdown } from "@/components/orders/orders-menu";
import { useSupplierPack } from "@/components/rfqs/supplier-pack-button";
import { SupplierSender } from "@/components/rfqs/supplier-sender";
import { PartSupplierNotes } from "@/components/rfqs/part-supplier-info";
import { OutdatedDrawingNote, SashPnWarnings } from "@/components/rfqs/sash-pn-warnings";
import { OtherRfqs } from "@/components/rfqs/other-rfqs";
import { InvoiceRate, QuoteSheet, WeightSheet, WeightSource, type QuoteField } from "@/components/rfqs/sheet-fields";
import { OeDrawing } from "@/components/rfqs/oe-drawing";
import { PartDecision } from "@/components/rfqs/part-decision";
import { RfqLog } from "@/components/rfqs/rfq-log";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { ColumnsMenu } from "@/components/ui/columns-menu";
import { Alert } from "@/components/ui/feedback";
import { PageHeader, Panel } from "@/components/ui/panel";
import { Sheet } from "@/components/ui/sheet";
import { TableSkeleton } from "@/components/ui/skeleton";
import { Table, Td, Th } from "@/components/ui/table";
import { Tabs } from "@/components/ui/tabs";

type SheetData = { data: RfqDetail; commodities: { letter: string; name: string }[] };
const CURRENCIES = ["USD", "EUR", "CAD", "GBP", "AUD", "BRL", "INR", "MXN", "ZAR"];
const dash = <span className="text-ink-faint">—</span>;
// The columns of the working sheet (Columns chooses and orders them per user), with their widths (px); Description takes
// what is left. Each header stays on one line, so every column is at least as wide as its header.
const SHEET_COLUMNS: (ColumnDef & { px?: number })[] = [
  { key: "image", label: "Image", px: 76 },
  { key: "deere_pn", label: "Deere PN", px: 128 },
  // The same Deere part on other RFQs, with its EAU there (feedback 24 Dec point 6, 25 Dec point 10): its own column
  // (28 Dec 2026), no longer under the Deere PN.
  { key: "other_rfqs", label: "Other RFQs", px: 160 },
  { key: "sash_pn", label: "SASH PN", px: 136 },
  { key: "description", label: "Description" },
  { key: "eau", label: "EAU", align: "right", px: 76 },
  // Client feedback 25 Dec 2026, point 1: the weight with its source (the Deere shop, or typed with the website).
  { key: "weight", label: "Weight", px: 104 },
  { key: "online_price", label: "Online price", px: 122 },
  { key: "value", label: "Value", align: "right", px: 96 },
  { key: "moq", label: "MOQ", align: "right", px: 86 },
  { key: "price", label: "Price", align: "right", px: 110 },
  // Points 5 and 2a: our latest invoice rate (with customer and date) beside the Price typed, then the supplier's price.
  { key: "invoice_rate", label: "Invoice rate", align: "right", px: 118 },
  { key: "supplier_price", label: "Supplier price", align: "right", px: 130 },
  { key: "tooling", label: "Tooling cost", align: "right", px: 126 },
  // Quote / NQ per part on the sheet (client feedback 25 Dec 2026, point 2f): the two buttons stacked, so it stays narrow.
  { key: "decision", label: "Quote / NQ", px: 104 },
  // Point 2e: a free-text internal comment per part (clicked open to edit).
  { key: "comments", label: "Comments", px: 112 },
];
// Every column but Description has a fixed width; Description takes what is left, never less than DESCRIPTION_MIN. The
// table's least width is the sum of the columns shown (+ the tick column), so when they don't fit the screen the table
// scrolls sideways inside its card instead of squeezing Description.
const TICK_WIDTH = 40;
const EDIT_WIDTH = 86; // the Action column (see the OE drawing, Edit), always last
const DESCRIPTION_MIN = 150;
function sheetMinWidth(shown: { key: string; px?: number }[]): number {
  return shown.reduce((sum, c) => sum + (c.px ?? (c.key === "description" ? DESCRIPTION_MIN : 0)), TICK_WIDTH + EDIT_WIDTH);
}
// 12px each side of every cell (24px between columns), so no column runs into the next; when the columns don't fit
// the screen the table scrolls sideways inside its card (nothing pinned).
// Number columns (right-aligned) get more room on their right, so they never run into the next column's text.
const SHEET_CELLS = "[&_td]:px-3! [&_th]:px-3! [&_th]:tracking-normal! [&_td.text-right]:pr-4! [&_th.text-right]:pr-4! [&_td:last-child]:pr-3! [&_th:last-child]:pr-3!";
const money = new Intl.NumberFormat("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
// "23 Dec, 10:33" (IST): the price lookup time in the narrow Online price column (the full date is in its tooltip).
const shortDateTime = (iso: string) => new Date(iso).toLocaleString("en-GB", { day: "2-digit", month: "short", hour: "2-digit", minute: "2-digit", hour12: false, timeZone: "Asia/Kolkata" });
const menuItem = "flex w-full items-start gap-2 px-4 py-2.5 text-left text-sm text-ink transition-colors hover:bg-canvas disabled:opacity-40";

// One figure at the top of the sheet: a label, the figure, and a line under it (red when it asks for action).
function Stat({ label, value, note, alert = false }: { label: string; value: ReactNode; note: string; alert?: boolean }) {
  return (
    <div className={`rounded-lg border bg-white px-4 py-3 shadow-card ${alert ? "border-dec/40" : "border-line"}`}>
      <span className="block text-xs font-medium uppercase tracking-wider text-ink-muted">{label}</span>
      <span className="tabular mt-1 block text-xl font-semibold text-ink">{value}</span>
      <span className={`mt-0.5 block text-xs ${alert ? "font-medium text-dec" : "text-ink-muted"}`}>{note}</span>
    </div>
  );
}

// The RFQ's total Value (EAU × online price) per currency: a price in another currency is never added to USD.
function valueTotals(lines: RfqLine[]): { currency: string; total: number }[] {
  const cents = new Map<string, number>();
  for (const l of lines) {
    if (!l.value) continue;
    const currency = l.price_currency ?? "USD";
    cents.set(currency, (cents.get(currency) ?? 0) + Math.round(Number(l.value) * 100));
  }
  return [...cents].map(([currency, c]) => ({ currency, total: c / 100 }))
    .sort((a, b) => (a.currency === "USD" ? -1 : b.currency === "USD" ? 1 : a.currency.localeCompare(b.currency)));
}

// The latest Deere shop price lookup over the RFQ's parts (null: never looked up).
function lastLookup(lines: RfqLine[]): string | null {
  return lines.reduce<string | null>((latest, l) =>
    l.price_looked_up_at && (!latest || Date.parse(l.price_looked_up_at) > Date.parse(latest)) ? l.price_looked_up_at : latest, null);
}
// A Deere shop / RDO price found by a lookup before 23 Dec 2026, when the lookup time was not recorded yet: it has a
// price the portal fetched (not typed by a person) but no price_looked_up_at.
function untimedLookup(lines: RfqLine[]): boolean {
  return lines.some((l) => l.online_price && !l.price_looked_up_at && !l.price_entered_by &&
    (l.price_source === "deere_shop" || l.price_source === "rdo"));
}
const SOURCE_SHORT: Record<NonNullable<RfqLine["price_source"]>, string> = {
  deere_shop: "shop.deere.com", rdo: "RDO Equipment", aftermarket: "US aftermarket", other_country: "Other country",
};

// Working sheet of one RFQ (SOP Part D): one row per part with Deere PN, SASH PN (Part E), description, the Deere shop
// photo and link, EAU, Value (EAU × online price) and SASH's MOQ / Price / Tooling Cost. The SASH PN comes from Products
// or the rule (letters reversed + commodity letter + digits reversed); a part no letter fits waits for one to be chosen.
// The online price is entered with where it came from, in the SOP's order; Download gives "RFQ <n> Working Sheet.xlsx".
// Internal only: Deere PN and SASH PN side by side. The Deere PN opens its Product summary, an invoice the Price came
// from opens in a window; Columns chooses and orders the columns.
// A Deere PN's letters and digits only (as SashPartNumber.bare on the server): "JXA 75275" = "JXA75275".
const bare = (pn: string | null | undefined) => (pn ?? "").toUpperCase().replace(/[^A-Z0-9]/g, "");

export default function RfqWorkingSheetPage() {
  const { id } = useParams<{ id: string }>();
  const notify = useToast();
  const { data, error, loading, reload } = useApi<SheetData>(`/api/rfqs/${encodeURIComponent(id)}/sheet`);
  const rfq = data?.data;
  const [pricing, setPricing] = useState<RfqLine | null>(null);
  const [weighing, setWeighing] = useState<RfqLine | null>(null); // the part whose weight is being typed (point 1)
  // The part whose quote fields (MOQ, Price, supplier, supplier price, tooling, comment) are open in the side panel, and
  // the field that was clicked.
  const [quoting, setQuoting] = useState<{ line: RfqLine; focus: QuoteField; all?: boolean } | null>(null);
  const [numbering, setNumbering] = useState<RfqLine | null>(null);
  const [looking, setLooking] = useState(false);
  const [pricingUp, setPricingUp] = useState(false);
  const [viewing, setViewing] = useState<number | null>(null); // the photo shown large (index in `photos`)
  // The sheet, or its Log (point 1: part-wise what changed, when and by whom).
  const [view, setView] = useState<"sheet" | "log">("sheet");
  const columns = useTableColumns("rfq_working_sheet", SHEET_COLUMNS);
  // Other RFQs only when some part of this RFQ is also on another RFQ: an empty column is left out.
  const shown = rfq?.lines.some((l) => l.other_rfqs?.length) ? columns.shown : columns.shown.filter((c) => c.key !== "other_rfqs");
  // The parts ticked on the sheet (point 2c): Send to suppliers then works on these only (none ticked = every part).
  const [selected, setSelected] = useState<Set<number>>(() => new Set());
  // Opened from another RFQ's Other RFQs (?part=JXA75275): the same Deere part here is highlighted and scrolled to.
  const router = useRouter();
  const focusPart = useSearchParams().get("part");
  const focusMatches = (l: RfqLine) => !!focusPart && bare(l.part_number) === bare(focusPart);
  const focusCount = focusPart ? (rfq?.lines.filter(focusMatches).length ?? 0) : 0;
  const scrolledTo = useRef<string | null>(null); // scrolled once per part, not again on each reload
  useEffect(() => {
    if (!rfq || !focusPart || scrolledTo.current === focusPart) return;
    scrolledTo.current = focusPart;
    document.querySelector("[data-focus-part]")?.scrollIntoView({ block: "center" });
  }, [rfq, focusPart]);
  const clearFocus = () => router.replace(`/rfqs/${id}`, { scroll: false });
  const pack = useSupplierPack(Number(id));
  // The parts' Deere shop photos, for the large view (previous / next go through them in the sheet's order).
  const photos = (rfq?.lines ?? []).filter((l) => l.has_image).map((l) => ({
    id: l.id, url: `/api/rfqs/${id}/lines/${l.id}/image`, filename: [l.part_number, l.shop_description ?? l.description].filter(Boolean).join(" · "),
  }));

  async function save(line: RfqLine, body: object, done?: string) {
    try {
      await api.patch(`/api/rfqs/${id}/lines/${line.id}`, body);
      if (done) notify(done);
      reload();
      return true;
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not save.", "error");
      return false;
    }
  }

  async function lookUp() {
    setLooking(true);
    try {
      await api.post(`/api/rfqs/${id}/shop_lookup`, { all: true });
      notify("Looking the parts up on the Deere shop (link, photo). This takes a few seconds per part: refresh in a moment.");
      setTimeout(reload, 15000);
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not start the lookup.", "error");
    } finally {
      setLooking(false);
    }
  }

  async function lookUpPrices() {
    setPricingUp(true);
    try {
      await api.post(`/api/rfqs/${id}/shop_price`, { all: true });
      notify("Looking up prices on the Deere shop (zip 60191, first dealer). This uses a browser and takes a few seconds per part: refresh in a moment.");
      setTimeout(reload, 15000);
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not start the price lookup.", "error");
    } finally {
      setPricingUp(false);
    }
  }

  if (error) {
    return (<>
      <BackLink />
      <PageHeader title="Working sheet" />
      <Alert title={error.status === 404 ? "RFQ not found" : "Could not load the working sheet"}>{error.message}</Alert>
    </>);
  }
  const waiting = rfq?.lines.filter((l) => !l.sash_pn).length ?? 0;
  const noPrice = rfq?.lines.filter((l) => !l.online_price).length ?? 0;
  const totals = rfq ? valueTotals(rfq.lines) : [];
  const noValue = rfq?.lines.filter((l) => !l.value).length ?? 0;
  const lookedUp = rfq ? lastLookup(rfq.lines) : null;
  const lookedUpUntimed = !lookedUp && !!rfq && untimedLookup(rfq.lines);
  // Only ticks of parts still on the sheet count (a reload may drop a part).
  const selectedIds = rfq?.lines.filter((l) => selected.has(l.id)).map((l) => l.id) ?? [];
  const allSelected = !!rfq && rfq.lines.length > 0 && selectedIds.length === rfq.lines.length;
  const toggle = (lineId: number) => setSelected((s) => { const next = new Set(s); if (!next.delete(lineId)) next.add(lineId); return next; });
  return (
    <>
      <BackLink />
      <PageHeader title={rfq ? `Working sheet · RFQ ${rfq.rfq_number}` : "Working sheet"}
                  description={rfq ? (
                    <span className="flex flex-wrap items-center gap-x-2 gap-y-1">
                      <span>{rfq.description} · {rfq.entity_label} · due {formatDate(rfq.due_date)}</span>
                      <span className="inline-flex items-center gap-1 rounded-full border border-tint-amber bg-tint-amber/40 px-2 py-0.5 text-xs font-medium text-tint-amber-ink"
                            title="The one sheet where the Deere PN and the SASH PN sit side by side: it never goes to a supplier.">
                        <AlertIcon size={12} />Internal only: never goes to a supplier
                      </span>
                    </span>
                  ) : undefined}
                  actions={rfq && <>
                    <Dropdown alignLeft width="w-80" label={<><RefreshIcon size={15} className="text-ink-muted" />{looking || pricingUp ? "Looking up…" : "Look up"}</>}>
                      {(close) => (
                        <div className="py-1">
                          <button role="menuitem" type="button" disabled={looking || rfq.lines.length === 0} onClick={() => { close(); void lookUp(); }} className={menuItem}>
                            <span><span className="block font-medium">Images and links</span><span className="block text-xs text-ink-muted">Deere shop link, description and photo of every part</span></span>
                          </button>
                          <button role="menuitem" type="button" disabled={pricingUp || rfq.lines.length === 0} onClick={() => { close(); void lookUpPrices(); }} className={menuItem}>
                            <span><span className="block font-medium">Online prices</span><span className="block text-xs text-ink-muted">Deere shop, zip 60191, first dealer (slower: uses a browser)</span></span>
                          </button>
                        </div>
                      )}
                    </Dropdown>
                    <Dropdown alignLeft width="w-80" label={<><DownloadIcon size={15} className="text-ink-muted" />{pack.checking ? "Checking…" : "Download"}</>}>
                      {(close) => (
                        <div className="py-1">
                          <a role="menuitem" href={`/api/rfqs/${id}/working_sheet`} onClick={close} className={menuItem}>
                            <DownloadIcon size={16} className="mt-0.5 shrink-0 text-ink-muted" />
                            <span><span className="block font-medium">Working sheet (.xlsx)</span><span className="block text-xs text-dec">Internal only: Deere PN and SASH PN side by side</span></span>
                          </a>
                          <button role="menuitem" type="button" onClick={() => { close(); void pack.start(); }} className={menuItem}>
                            <DownloadIcon size={16} className="mt-0.5 shrink-0 text-ink-muted" />
                            <span><span className="block font-medium">Supplier pack (.zip)</span><span className="block text-xs text-inc">May go to a supplier: only the sanitised drawings</span></span>
                          </button>
                          <a role="menuitem" href={`/api/rfqs/${id}/pack`} download onClick={close} className={menuItem}>
                            <DownloadIcon size={16} className="mt-0.5 shrink-0 text-ink-muted" />
                            <span><span className="block font-medium">RFQ pack (.zip)</span><span className="block text-xs text-dec">Internal only, never to a supplier: Deere originals inside</span></span>
                          </a>
                        </div>
                      )}
                    </Dropdown>
                    {pack.dialogs}
                    <SupplierSender rfqId={rfq.id} lineIds={selectedIds} onSent={() => { setSelected(new Set()); reload(); }} primary />
                  </>} />
      {rfq && (
        <div className="mb-4 border-b border-line">
          <Tabs active={view} onChange={setView} tabs={[
            { key: "sheet", label: "Working sheet", icon: <TableIcon size={15} />, count: rfq.lines.length },
            { key: "log", label: "Log", icon: <HistoryIcon size={15} /> },
          ]} />
        </div>
      )}
      {rfq && view === "log" && <Panel flush><RfqLog rfqId={rfq.id} /></Panel>}
      {view === "sheet" && <>
      {rfq && <div className="mb-4 empty:hidden"><SashPnWarnings rfqId={rfq.id} lines={rfq.lines} onChanged={reload} onChoose={setNumbering} /></div>}
      {rfq && rfq.lines.length > 0 && (
        <div className="mb-4 grid grid-cols-1 gap-3 sm:grid-cols-2 xl:grid-cols-4">
          <Stat label="RFQ total (sum of Value)"
                value={totals.length > 0 ? totals.map((t, i) => <span key={t.currency}>{i > 0 && <span className="text-ink-faint"> + </span>}{money.format(t.total)} {t.currency}</span>) : dash}
                note={noValue > 0 ? `${formatCount(noValue)} part${noValue === 1 ? "" : "s"} without Value (no EAU or online price) not in it` : "Every part has a Value"} />
          <Stat label="SASH PN" value={<>{formatCount(rfq.lines.length - waiting)} <span className="text-base font-normal text-ink-muted">of {formatCount(rfq.lines.length)} parts</span></>}
                note={waiting > 0 ? `${formatCount(waiting)} without SASH PN: choose the letter` : "Every part has one"} alert={waiting > 0} />
          <Stat label="Online price" value={<>{formatCount(rfq.lines.length - noPrice)} <span className="text-base font-normal text-ink-muted">of {formatCount(rfq.lines.length)} parts</span></>}
                note={noPrice > 0 ? `${formatCount(noPrice)} without online price` : "Every part has one"} />
          <Stat label="Last price lookup" value={lookedUp ? formatDateTime(lookedUp) : lookedUpUntimed ? "Before 23 Dec 2026" : "Not looked up yet"}
                note={lookedUpUntimed ? "On the Deere shop; the time was not recorded then" : "On the Deere shop (IST)"} />
        </div>
      )}
      <Panel flush>
        {rfq && focusPart && (
          <div className="flex flex-wrap items-center gap-x-2 gap-y-1 border-b border-tint-amber-ink/20 bg-tint-amber/40 px-4 py-2 text-sm text-ink sm:px-6">
            {focusCount > 0
              ? <span>Showing part <span className="font-semibold tabular">{focusPart}</span>, opened from another RFQ: its row is highlighted below.</span>
              : <span>Part <span className="font-semibold tabular">{focusPart}</span> is not on this RFQ any more.</span>}
            <button type="button" onClick={clearFocus} className="font-medium text-accent hover:underline">Clear</button>
          </div>
        )}
        {rfq && rfq.lines.length > 0 && (
          <div className="flex items-center justify-end gap-1 border-b border-line px-4 py-2 sm:px-6">
            {selectedIds.length > 0 && (
              <span className="mr-auto text-sm text-ink-muted">
                {formatCount(selectedIds.length)} of {formatCount(rfq.lines.length)} parts selected for Send to suppliers ·{" "}
                <button type="button" onClick={() => setSelected(new Set())} className="font-medium text-accent hover:underline">Clear</button>
              </span>
            )}
            <ColumnsMenu {...columns.menu} />
          </div>
        )}
        {loading && !rfq ? <TableSkeleton rows={6} columns={10} />
          : rfq && rfq.lines.length === 0 ? (
            <div className="p-6 text-sm text-ink-muted">
              No parts read from JDSN yet. On the RFQs page, open RFQ {rfq.rfq_number} and use Get details from JDSN.
            </div>
          ) : rfq ? (
            // Description takes what is left; narrower screens scroll the table inside its card.
            <div className={SHEET_CELLS}>
            <Table fixed dense minWidthPx={sheetMinWidth(shown)}>
              <colgroup>
                <col style={{ width: TICK_WIDTH }} />
                {shown.map((c) => <col key={c.key} style={c.px ? { width: c.px } : undefined} />)}
                <col style={{ width: EDIT_WIDTH }} />
              </colgroup>
              <thead>
                <tr>
                  <Th>
                    <input type="checkbox" checked={allSelected} aria-label="Select all parts"
                           title={allSelected ? "Clear the selection" : "Select every part (Send to suppliers then sends only the selected parts)"}
                           ref={(el) => { if (el) el.indeterminate = selectedIds.length > 0 && !allSelected; }}
                           onChange={() => setSelected(allSelected ? new Set() : new Set(rfq.lines.map((l) => l.id)))}
                           className="h-4 w-4 cursor-pointer align-middle accent-[var(--color-accent)]" />
                  </Th>
                  {shown.map((c) => columns.head(c, <Th key={c.key} align={c.align}>{c.label}</Th>))}
                  <Th align="center">Action</Th>
                </tr>
              </thead>
              <tbody>
                {rfq.lines.map((l) => {
                  const cells: Record<string, ReactNode> = {
                    image: (
                      <Td key="image" className="py-2 align-top">
                        {l.has_image
                          ? (
                            <button type="button" onClick={() => setViewing(photos.findIndex((p) => p.id === l.id))} title="View the photo large"
                                    aria-label={`View the photo of ${l.part_number} large`} className="block cursor-zoom-in rounded hover:ring-2 hover:ring-accent focus:outline-none focus-visible:ring-2 focus-visible:ring-accent">
                              {/* eslint-disable-next-line @next/next/no-img-element -- served by the API (RFQ users only), not a static asset */}
                              <img src={`/api/rfqs/${id}/lines/${l.id}/image`} alt={`${l.part_number} from the Deere shop`} className="h-12 w-12 rounded border border-line bg-white object-contain" />
                            </button>
                          )
                          : <span className="flex h-12 w-12 items-center justify-center rounded border border-dashed border-line text-ink-faint" title={l.shop_checked_at ? (l.shop_url ? "The Deere shop has no photo" : "Not on the Deere shop") : "Not looked up on the Deere shop yet (Look up → Images and links)"}><ImageOffIcon size={18} /></span>}
                        {/* The part's page on the Deere shop (it was its own column). */}
                        {l.shop_url
                          ? <a href={l.shop_url} target="_blank" rel="noopener noreferrer" title="Open the part page on the Deere shop" className="mt-1 block text-xs font-medium text-accent hover:underline">Shop ↗</a>
                          : null}
                      </Td>
                    ),
                    deere_pn: (
                      <Td key="deere_pn" className="py-3 align-top">
                        <span className="block truncate font-semibold text-ink" title={l.part_number ?? undefined}>{l.part_number ? <RelatedLink kind="part" value={l.part_number} /> : dash}</span>
                        <span className="block truncate text-xs text-ink-faint" title={`Quote # ${l.quote_number}`}>Quote # {l.quote_number}</span>
                      </Td>
                    ),
                    other_rfqs: (
                      <Td key="other_rfqs" className="whitespace-normal! py-3 align-top">
                        {l.other_rfqs?.length ? <OtherRfqs line={l} column /> : dash}
                      </Td>
                    ),
                    sash_pn: (
                      <Td key="sash_pn" className="whitespace-normal! py-3 align-top">
                        <button type="button" onClick={() => setNumbering(l)} className="group block w-full text-left" title="Commodity letter / type the SASH PN">
                          {l.sash_pn ? (
                            <span className="flex items-center gap-1.5">
                              <span className="font-semibold text-ink">{l.sash_pn}</span>
                              <PencilIcon size={12} className="text-ink-faint opacity-0 group-hover:opacity-100" />
                            </span>
                          ) : <span className="font-semibold text-dec">Choose letter…</span>}
                          <span className="mt-0.5 block">
                            {l.sash_pn_source === "product" && <Badge tone="up">From Products</Badge>}
                            {l.sash_pn_source === "rule" && (
                              <span title={`Made by the rule with commodity letter ${l.commodity_letter}${l.commodity_manual ? ", chosen by hand" : ", picked from the description"}`}>
                                <Badge>Rule · {l.commodity_letter}{l.commodity_manual ? " ✓" : ""}</Badge>
                              </span>
                            )}
                            {l.sash_pn_source === "manual" && <Badge tone="warn">Typed by hand</Badge>}
                          </span>
                          {l.sash_pn_note && <span title={l.sash_pn_note} className={`mt-1 line-clamp-2 text-xs ${l.sash_pn ? "text-ink-muted" : "text-dec"}`}>{l.sash_pn_note}</span>}
                        </button>
                        <OutdatedDrawingNote rfqId={rfq.id} line={l} onChanged={reload} />
                      </Td>
                    ),
                    description: (
                      <Td key="description" className="whitespace-normal! py-3 align-top">
                        <span className="block break-words text-ink">{l.description ?? dash}</span>
                        {l.shop_description && l.shop_description.toUpperCase() !== (l.description ?? "").toUpperCase() && (
                          <span className="block text-xs text-ink-muted">Deere shop: {l.shop_description}</span>
                        )}
                        <PartSupplierNotes line={l} />
                      </Td>
                    ),
                    eau: <Td key="eau" align="right" className="tabular py-3 align-top">{l.eau ? formatQty(l.eau) : dash}</Td>,
                    weight: (
                      <Td key="weight" className="whitespace-normal! py-3 align-top">
                        <button type="button" onClick={() => setWeighing(l)} className="block w-full min-w-0 text-left"
                                title={l.weight ? "Change the weight (typed: website and link)" : "Type the weight, the website and the link"}>
                          {l.weight
                            ? <span className="tabular block font-medium text-ink">{formatQty(l.weight)} {l.weight_unit}</span>
                            : <span className="font-medium text-accent hover:underline">Add weight</span>}
                        </button>
                        <WeightSource line={l} />
                      </Td>
                    ),
                    online_price: (
                      <Td key="online_price" className="whitespace-normal! py-3 align-top">
                        <button type="button" onClick={() => setPricing(l)} className="block w-full min-w-0 text-left">
                          {l.online_price ? (<>
                            <span className="tabular block font-medium text-ink">{money.format(Number(l.online_price))} {l.price_currency}</span>
                            <span className="block text-xs text-ink-muted">{l.price_source ? SOURCE_SHORT[l.price_source] : "—"}</span>
                            {l.price_note && <span className="block truncate text-xs text-ink-muted" title={l.price_note}>{l.price_note}</span>}
                          </>) : <span className="font-medium text-accent hover:underline">Add price</span>}
                        </button>
                        {/* Point 4 (25 Dec): a price a person typed says who and when; "Looked up" only for one the portal fetched. */}
                        {l.price_origin === "entered" && l.price_entered_at ? (
                          <span className="mt-0.5 block text-2xs text-ink-faint"
                                title={`Typed in by ${l.price_entered_by ?? "—"}, ${formatDateTime(l.price_entered_at)} (IST)${l.price_looked_up_at ? `. Last Deere shop lookup: ${formatDateTime(l.price_looked_up_at)}` : ""}`}>
                            Entered by {l.price_entered_by ?? "—"}, {shortDateTime(l.price_entered_at)}
                          </span>
                        ) : l.price_looked_up_at && (
                          <span className="mt-0.5 block text-2xs text-ink-faint" title={`Last price lookup on the Deere shop: ${formatDateTime(l.price_looked_up_at)} (IST)`}>
                            {!l.online_price ? "No price" : l.price_origin === "looked_up" ? "Looked up" : "Shop checked"} {shortDateTime(l.price_looked_up_at)}
                          </span>
                        )}
                      </Td>
                    ),
                    value: (
                      <Td key="value" align="right" className="py-3 align-top">
                        {l.value ? (
                          <span className="tabular inline-flex items-center gap-1 font-medium" title={l.price_source !== "deere_shop" ? `Price from ${l.price_source ? rfq.price_sources[l.price_source] : "—"}${l.price_note ? `: ${l.price_note}` : ""}` : undefined}>
                            {l.price_source && l.price_source !== "deere_shop" && <AlertIcon size={12} className="text-tint-amber-ink" />}
                            {money.format(Number(l.value))}{l.price_currency && l.price_currency !== "USD" ? ` ${l.price_currency}` : ""}
                          </span>
                        ) : dash}
                      </Td>
                    ),
                    moq: (
                      <Td key="moq" className="py-3 align-top">
                        <CellButton align="right" add="Add MOQ" title={entered(l)} onClick={() => setQuoting({ line: l, focus: "moq" })}
                                    value={l.sash_moq ? formatQty(l.sash_moq) : null} />
                      </Td>
                    ),
                    price: (
                      <Td key="price" className="whitespace-normal! py-3 align-top">
                        <CellButton align="right" add="Add price" title={entered(l)} onClick={() => setQuoting({ line: l, focus: "price" })}
                                    value={l.sash_price ? money.format(Number(l.sash_price)) : null} />
                        {l.sash_price_source && <span className="block text-right text-xs text-ink-muted">{priceSource(l.sash_price_source, l.part_number, l.sash_entered_by)}</span>}
                        <button type="button" onClick={() => setQuoting({ line: l, focus: "supplier" })} title={l.quoted_vendor_name ? `Supplier: ${l.quoted_vendor_name} (click to change)` : "The supplier this Price is based on"}
                                className={`mt-0.5 line-clamp-2 w-full wrap-break-word text-right text-xs leading-snug ${l.quoted_vendor_id ? "text-ink-muted hover:text-accent" : "text-ink-faint hover:text-accent"}`}>
                          {l.quoted_vendor_id ? `Supplier: ${l.quoted_vendor_name ?? "—"}` : "No supplier"}
                        </button>
                      </Td>
                    ),
                    invoice_rate: (
                      <Td key="invoice_rate" align="right" className="whitespace-normal! py-3 align-top">
                        <InvoiceRate rate={l.invoice_rate} part={l.part_number} />
                      </Td>
                    ),
                    supplier_price: (
                      <Td key="supplier_price" className="py-3 align-top">
                        <CellButton align="right" add="Add price" onClick={() => setQuoting({ line: l, focus: "supplier_price" })}
                                    title={l.supplier_price_at ? `Last saved ${formatDateTime(l.supplier_price_at)} by ${l.supplier_price_by ?? "—"}` : "The price the supplier quoted (1 piece)"}
                                    value={l.supplier_price ? `${money.format(Number(l.supplier_price))} ${l.supplier_price_currency ?? "USD"}` : null} />
                      </Td>
                    ),
                    comments: (
                      <Td key="comments" className="whitespace-normal! py-3 align-top">
                        <button type="button" onClick={() => setQuoting({ line: l, focus: "comment" })} className="group block w-full min-w-0 text-left"
                                title={l.internal_comment ? `${l.internal_comment}\n\nClick to edit` : "Add an internal comment (never goes to a supplier)"}>
                          {l.internal_comment ? (<>
                            <span className="line-clamp-3 whitespace-pre-line wrap-break-word text-sm text-ink group-hover:text-accent">{l.internal_comment}</span>
                            {l.internal_comment_at && <span className="mt-0.5 block text-2xs text-ink-faint">{l.internal_comment_by ?? "—"}, {shortDateTime(l.internal_comment_at)}</span>}
                          </>) : <span className="font-medium text-accent group-hover:underline">Add comment</span>}
                        </button>
                      </Td>
                    ),
                    tooling: (
                      <Td key="tooling" className="py-3 align-top">
                        <CellButton align="right" add="Add cost" title={entered(l)} onClick={() => setQuoting({ line: l, focus: "tooling" })}
                                    value={l.sash_tooling_cost ? money.format(Number(l.sash_tooling_cost)) : null} />
                      </Td>
                    ),
                    decision: (
                      <Td key="decision" data-keep className="whitespace-normal! py-2.5 align-top">
                        <PartDecision compact rfqId={rfq.id} line={l} onSaved={reload} />
                      </Td>
                    ),
                  };
                  // An NQ part is faded (its cells' contents); its tick, Quote / NQ and Action stay clear.
                  const nq = l.decision === "nq";
                  return (
                    <tr key={l.id} data-focus-part={focusMatches(l) || undefined}
                        className={`text-sm ${focusMatches(l) ? "bg-tint-amber/50 shadow-[inset_4px_0_0_var(--color-tint-amber-ink)]" : "hover:bg-neutral-50"} ${nq ? "[&>td:not([data-keep])>*]:opacity-50" : ""}`}>
                      <Td data-keep className="py-3 align-top">
                        <input type="checkbox" checked={selected.has(l.id)} onChange={() => toggle(l.id)} aria-label={`Select ${l.part_number ?? `quote # ${l.quote_number}`}`}
                               className="h-4 w-4 cursor-pointer accent-[var(--color-accent)]" />
                      </Td>
                      {shown.map((c) => cells[c.key])}
                      <Td data-keep align="center" className="py-2.5 align-top">
                        <span className="inline-flex items-center gap-1">
                        <OeDrawing rfqId={rfq.id} line={l} icon />
                        <button type="button" onClick={() => setQuoting({ line: l, focus: "price", all: true })} aria-label={`Edit the quote of ${l.part_number}`}
                                title="Edit MOQ, Price, supplier, supplier price, tooling cost and comment"
                                className="inline-flex h-7 w-7 items-center justify-center rounded-md border border-line bg-white text-ink-muted hover:border-accent hover:text-accent">
                          <PencilIcon size={14} />
                        </button>
                        </span>
                      </Td>
                    </tr>
                  );
                })}
              </tbody>
            </Table>
            </div>
          ) : null}
      </Panel>
      </>}
      {quoting && rfq && <QuoteSheet key={`${quoting.line.id}-${quoting.focus}-${quoting.all ? "all" : ""}`} rfqId={rfq.id} line={quoting.line} focus={quoting.focus} all={quoting.all} onClose={() => setQuoting(null)}
                                     onSave={async (body, done) => { const ok = await save(quoting.line, body, done); if (ok) setQuoting(null); return ok; }} />}
      {weighing && <WeightSheet line={weighing} onClose={() => setWeighing(null)}
                                onSave={async (body, done) => { if (await save(weighing, body, done)) setWeighing(null); }} />}
      {pricing && rfq && <PriceSheet line={pricing} sources={rfq.price_sources} onClose={() => setPricing(null)}
                                     onSave={async (body, done) => { if (await save(pricing, body, done)) setPricing(null); }} />}
      {viewing !== null && photos[viewing] && <ImageViewer images={photos} index={viewing} onIndex={setViewing} onClose={() => setViewing(null)} />}
      {numbering && data && <NumberSheet line={numbering} commodities={data.commodities} onClose={() => setNumbering(null)}
                                         onSave={async (body, done) => { if (await save(numbering, body, done)) setNumbering(null); }} />}
    </>
  );
}

function BackLink() {
  return (
    <Link href="/rfqs" className="mb-3 inline-flex items-center gap-1 text-sm font-medium text-ink-muted hover:text-ink">
      <ChevronLeftIcon size={14} />RFQs
    </Link>
  );
}

// Under SASH's Price: where it came from; the SASH invoice opens in a window (at the part's rows of a dispatched list).
function priceSource(s: NonNullable<RfqLine["sash_price_source"]>, part: string | null, by: string | null): ReactNode {
  if (s.source === "entered") return by ? `Typed by ${by}` : "Typed in";
  if (s.source === "product") return "From Product table";
  if (!s.invoice) return "From invoice";
  return <>From invoice <InvoiceNumberLink number={s.invoice} kind={s.kind} part={part ?? undefined} />{s.invoice_date ? ` (${formatDate(s.invoice_date)})` : ""}</>;
}

// Who last typed SASH's MOQ / Price / Tooling Cost of a part, and when (the boxes' tooltip).
function entered(l: RfqLine): string | undefined {
  return l.sash_entered_at ? `Last saved ${formatDateTime(l.sash_entered_at)} by ${l.sash_entered_by ?? "—"}` : undefined;
}

// A value on the sheet that opens its side panel: the value, or "Add …" when there is none.
function CellButton({ value, add, align = "left", title, onClick }: {
  value: ReactNode | null; add: string; align?: "left" | "right"; title?: string; onClick: () => void;
}) {
  return (
    <button type="button" onClick={onClick} title={title} className={`group block w-full min-w-0 ${align === "right" ? "text-right" : "text-left"}`}>
      {value != null
        ? <span className="tabular font-medium text-ink group-hover:text-accent">{value}</span>
        : <span className="font-medium text-accent group-hover:underline">{add}</span>}
    </button>
  );
}

// The online price of a part (SOP Part D): the first source that gives one, in this order; a price not from the Deere
// shop gets a note on Value (in the .xlsx a cell comment).
function PriceSheet({ line, sources, onClose, onSave }: {
  line: RfqLine; sources: RfqDetail["price_sources"]; onClose: () => void; onSave: (body: object, done: string) => void;
}) {
  const [price, setPrice] = useState(line.online_price ?? "");
  const [currency, setCurrency] = useState(line.price_currency ?? "USD");
  const [source, setSource] = useState<string>(line.price_source ?? "deere_shop");
  const [note, setNote] = useState(line.price_note ?? "");
  const shop = line.shop_url ?? `https://shop.deere.com/us/p/${(line.part_number ?? "").replace(/^JX/i, "")}`;
  const input = "h-9 w-full rounded-md border border-neutral-300 bg-white px-2.5 text-sm";
  return (
    <Sheet open onClose={onClose} title={`Online price · ${line.part_number}`} icon={<PencilIcon size={18} />}
           description="Use the first source that gives a price. Value on the working sheet = EAU × this price."
           footer={<>
             {line.online_price && <Button variant="ghost" className="mr-auto" onClick={() => onSave({ online_price: "" }, `${line.part_number}: price removed.`)}>Remove price</Button>}
             <Button variant="ghost" onClick={onClose}>Cancel</Button>
             <Button variant="primary" disabled={!price.trim()} onClick={() => onSave({ online_price: price, price_currency: currency, price_source: source, price_note: note },
                                                                                   `${line.part_number}: online price ${price} ${currency} saved.`)}>Save price</Button>
           </>}>
      <div className="space-y-4 text-sm">
        <a href={shop} target="_blank" rel="noopener noreferrer" className="inline-flex font-medium text-accent hover:underline">
          Open {line.part_number?.replace(/^JX/i, "")} on shop.deere.com
        </a>
        <p className="text-xs text-ink-muted">On the shop: zip code 60191, the first dealer shown, its online price.</p>
        <fieldset className="space-y-2">
          <legend className="mb-1 font-medium text-ink">Where the price came from</legend>
          {(Object.keys(sources) as (keyof typeof sources)[]).map((key, i) => (
            <label key={key} className={`flex cursor-pointer items-center gap-3 rounded-lg border px-3 py-2 ${source === key ? "border-accent bg-accent/5" : "border-line"}`}>
              <input type="radio" name="source" checked={source === key} onChange={() => setSource(key)} className="accent-[var(--color-accent)]" />
              <span><span className="font-medium text-ink">{i + 1}. {sources[key]}</span>
                {key !== "deere_shop" && <span className="block text-xs text-ink-muted">Only when the sources above have no price</span>}</span>
            </label>
          ))}
        </fieldset>
        <div className="grid grid-cols-[1fr_8rem] gap-3">
          <label className="space-y-1"><span className="block font-medium">Price (1 piece)</span>
            <input value={price} onChange={(e) => setPrice(e.target.value)} inputMode="decimal" className={`${input} tabular`} placeholder="e.g. 6.01" /></label>
          <label className="space-y-1"><span className="block font-medium">Currency</span>
            <select value={currency} onChange={(e) => setCurrency(e.target.value)} className={input}>
              {CURRENCIES.map((c) => <option key={c}>{c}</option>)}
            </select></label>
        </div>
        <label className="block space-y-1"><span className="block font-medium">Where exactly <span className="font-normal text-ink-muted">(optional: site, dealer, link)</span></span>
          <input value={note} onChange={(e) => setNote(e.target.value)} maxLength={500} className={input} placeholder="e.g. rdoequipment.com, or shop.deere.com/de" /></label>
        {line.price_entered_at && <p className="text-xs text-ink-muted">Last saved {formatDateTime(line.price_entered_at)} by {line.price_entered_by ?? "—"}.</p>}
      </div>
    </Sheet>
  );
}

// The SASH PN of a part: choose the commodity letter (the number is then worked out by the rule), or type a number by
// hand (when the rule's number clashes). A part already in Products keeps its SASH PN there.
function NumberSheet({ line, commodities, onClose, onSave }: {
  line: RfqLine; commodities: { letter: string; name: string }[]; onClose: () => void; onSave: (body: object, done: string) => void;
}) {
  const [letter, setLetter] = useState(line.commodity_manual ? line.commodity_letter ?? "" : "");
  const [typed, setTyped] = useState(line.sash_pn_source === "manual" ? line.sash_pn ?? "" : "");
  const product = line.sash_pn_source === "product";
  return (
    <Sheet open onClose={onClose} title={`SASH PN · ${line.part_number}`} icon={<PencilIcon size={18} />}
           description={<>{line.description}{line.shop_description ? ` · Deere shop: ${line.shop_description}` : ""}</>}
           footer={<>
             <Button variant="ghost" onClick={onClose}>Cancel</Button>
             {!product && (typed.trim()
               ? <Button variant="primary" onClick={() => onSave({ sash_pn: typed }, `${line.part_number}: SASH PN ${typed.toUpperCase()} saved.`)}>Save typed SASH PN</Button>
               : <Button variant="primary" onClick={() => onSave({ commodity_letter: letter, ...(line.sash_pn_source === "manual" ? { sash_pn: "" } : {}) },
                                                                 letter ? `${line.part_number}: commodity ${letter}.` : `${line.part_number}: letter from the description.`)}>Save letter</Button>)}
           </>}>
      <div className="space-y-4 text-sm">
        <p className="rounded-lg border border-line bg-subtle px-4 py-3">
          Now: <b>{line.sash_pn ?? "no SASH PN"}</b>{line.sash_pn_note ? <span className="block text-xs text-ink-muted">{line.sash_pn_note}</span> : null}
        </p>
        {product ? <p className="text-ink-muted">This part is in Products, so it keeps the SASH PN it has there (no new number).</p> : (<>
          <p className="text-xs text-ink-muted">
            The rule: drop JX, the letters in reverse order, the commodity letter, the digits in reverse order (JXN182059, a sweep → NS950281).
          </p>
          <label className="block space-y-1"><span className="block font-medium text-ink">Commodity letter</span>
            <select value={letter} onChange={(e) => setLetter(e.target.value)} className="h-9 w-full rounded-md border border-neutral-300 bg-white px-2.5 text-sm">
              <option value="">From the description (automatic)</option>
              {commodities.map((c) => <option key={c.letter} value={c.letter}>{c.letter} · {c.name}</option>)}
            </select></label>
          <p className="text-xs text-ink-muted">A commodity with no letter yet: add one under Commodity letters on the RFQs page (never I or O).</p>
          <label className="block space-y-1"><span className="block font-medium text-ink">Or type the SASH PN <span className="font-normal text-ink-muted">(only when the rule&apos;s number clashes)</span></span>
            <input value={typed} onChange={(e) => setTyped(e.target.value.toUpperCase())} maxLength={40} placeholder="e.g. NS950282"
                   className="h-9 w-full rounded-md border border-neutral-300 bg-white px-2.5 text-sm uppercase" /></label>
        </>)}
      </div>
    </Sheet>
  );
}
