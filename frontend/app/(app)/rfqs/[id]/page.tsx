"use client";

import Link from "next/link";
import { useParams } from "next/navigation";
import { useState, type ReactNode } from "react";
import { api, ApiError } from "@/lib/api";
import { formatCount, formatDate, formatDateTime, formatQty } from "@/lib/format";
import type { RfqDetail, RfqLine } from "@/lib/types";
import { AlertIcon, CheckIcon, ChevronLeftIcon, DownloadIcon, HistoryIcon, ImageOffIcon, PencilIcon, RefreshIcon, TableIcon } from "@/components/icons";
import { ImageViewer } from "@/components/products/product-images";
import { useToast } from "@/components/toast";
import { useApi } from "@/components/use-api";
import { useTableColumns, type ColumnDef } from "@/components/use-table-columns";
import { InvoiceNumberLink } from "@/components/invoices/invoice-number-link";
import { RelatedLink } from "@/components/orders/related-popover";
import { Dropdown } from "@/components/orders/orders-menu";
import { useSupplierPack } from "@/components/rfqs/supplier-pack-button";
import { SupplierSender } from "@/components/rfqs/supplier-sender";
import { PartSupplierNotes, QuotedSupplier } from "@/components/rfqs/part-supplier-info";
import { OutdatedDrawingNote, SashPnWarnings } from "@/components/rfqs/sash-pn-warnings";
import { OtherRfqs } from "@/components/rfqs/other-rfqs";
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
// The columns of the working sheet (Columns chooses and orders them per user), with their widths; Description takes
// what is left. Headers wrap (two lines at most), so none is cut by its column; the widths fit a 1366px laptop screen
// with the menu open (client feedback 22 Dec 2026, point 9: all columns fit); from 1536px the number columns widen,
// so a wide screen gives the space to the fields instead of only to Description.
const SHEET_COLUMNS: (ColumnDef & { width?: string })[] = [
  { key: "image", label: "Image", width: "w-20" },
  { key: "deere_pn", label: "Deere PN", width: "w-28" },
  { key: "sash_pn", label: "SASH PN", width: "w-32 2xl:w-40" },
  { key: "description", label: "Description" },
  { key: "shop", label: "Deere shop", width: "w-16 2xl:w-20" },
  { key: "eau", label: "EAU", align: "right", width: "w-16" },
  { key: "online_price", label: "Online price", width: "w-28 2xl:w-44" },
  { key: "value", label: "Value", align: "right", width: "w-24 2xl:w-28" },
  { key: "moq", label: "MOQ", align: "right", width: "w-20 2xl:w-28" },
  { key: "price", label: "Price", align: "right", width: "w-28 2xl:w-40" },
  { key: "tooling", label: "Tooling cost", align: "right", width: "w-24 2xl:w-32" },
];
// The first column stays put while the table scrolls sideways (narrow screens).
const STICKY_FIRST = "[&_td:first-child]:sticky [&_td:first-child]:left-0 [&_td:first-child]:z-[1] [&_td:first-child]:bg-white [&_tr:hover_td:first-child]:bg-neutral-50 "
  + "[&_th:first-child]:sticky [&_th:first-child]:left-0 [&_th:first-child]:z-[2]";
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
const SOURCE_SHORT: Record<NonNullable<RfqLine["price_source"]>, string> = {
  deere_shop: "shop.deere.com", rdo: "RDO Equipment", aftermarket: "US aftermarket", other_country: "Other country",
};

// Working sheet of one RFQ (SOP Part D): one row per part with Deere PN, SASH PN (Part E), description, the Deere shop
// photo and link, EAU, Value (EAU × online price) and SASH's MOQ / Price / Tooling Cost. The SASH PN comes from Products
// or the rule (letters reversed + commodity letter + digits reversed); a part no letter fits waits for one to be chosen.
// The online price is entered with where it came from, in the SOP's order; Download gives "RFQ <n> Working Sheet.xlsx".
// Internal only: Deere PN and SASH PN side by side. The Deere PN opens its Product summary, an invoice the Price came
// from opens in a window; Columns chooses and orders the columns.
export default function RfqWorkingSheetPage() {
  const { id } = useParams<{ id: string }>();
  const notify = useToast();
  const { data, error, loading, reload } = useApi<SheetData>(`/api/rfqs/${encodeURIComponent(id)}/sheet`);
  const rfq = data?.data;
  const [pricing, setPricing] = useState<RfqLine | null>(null);
  const [numbering, setNumbering] = useState<RfqLine | null>(null);
  const [looking, setLooking] = useState(false);
  const [pricingUp, setPricingUp] = useState(false);
  const [viewing, setViewing] = useState<number | null>(null); // the photo shown large (index in `photos`)
  // The sheet, or its Log (point 1: part-wise what changed, when and by whom).
  const [view, setView] = useState<"sheet" | "log">("sheet");
  const columns = useTableColumns("rfq_working_sheet", SHEET_COLUMNS);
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
                    <SupplierSender rfqId={rfq.id} onSent={reload} primary />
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
          <Stat label="Last price lookup" value={lookedUp ? formatDateTime(lookedUp) : "Not looked up yet"} note="On the Deere shop (IST)" />
        </div>
      )}
      <Panel flush>
        {rfq && rfq.lines.length > 0 && (
          <div className="flex justify-end gap-1 border-b border-line px-4 py-2 sm:px-6"><ColumnsMenu {...columns.menu} /></div>
        )}
        {loading && !rfq ? <TableSkeleton rows={6} columns={10} />
          : rfq && rfq.lines.length === 0 ? (
            <div className="p-6 text-sm text-ink-muted">
              No parts read from JDSN yet. On the RFQs page, open RFQ {rfq.rfq_number} and use Get details from JDSN.
            </div>
          ) : rfq ? (
            // Description takes what is left (at least ~12rem); narrower screens scroll the table inside its card, with the
            // first column kept in view.
            <div className={STICKY_FIRST}>
            <Table fixed dense minWidth="min-w-[1070px]">
              <colgroup>
                {columns.shown.map((c) => <col key={c.key} className={c.width} />)}
              </colgroup>
              <thead>
                <tr>
                  {columns.shown.map((c) => columns.head(c, <Th key={c.key} align={c.align} className="whitespace-normal! leading-tight">{c.label}</Th>))}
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
                              <img src={`/api/rfqs/${id}/lines/${l.id}/image`} alt={`${l.part_number} from the Deere shop`} className="h-14 w-14 rounded border border-line bg-white object-contain" />
                            </button>
                          )
                          : <span className="flex h-14 w-14 items-center justify-center rounded border border-dashed border-line text-ink-faint" title={l.shop_checked_at ? "The Deere shop has no photo" : "Not looked up yet"}><ImageOffIcon size={18} /></span>}
                      </Td>
                    ),
                    deere_pn: (
                      <Td key="deere_pn" className="py-3 align-top">
                        <span className="block font-semibold text-ink">{l.part_number ? <RelatedLink kind="part" value={l.part_number} /> : dash}</span>
                        <span className="block text-xs text-ink-faint">Quote # {l.quote_number}</span>
                        <OtherRfqs line={l} />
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
                            {l.sash_pn_source === "rule" && <Badge>Rule · {l.commodity_letter}{l.commodity_manual ? " (chosen)" : ""}</Badge>}
                            {l.sash_pn_source === "manual" && <Badge tone="warn">Typed by hand</Badge>}
                          </span>
                          {l.sash_pn_note && <span className={`mt-1 block text-xs ${l.sash_pn ? "text-ink-muted" : "text-dec"}`}>{l.sash_pn_note}</span>}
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
                    shop: (
                      <Td key="shop" className="whitespace-normal! py-3 align-top">
                        {l.shop_url
                          ? <a href={l.shop_url} target="_blank" rel="noopener noreferrer" title="Open the part page on the Deere shop" className="whitespace-nowrap font-medium text-accent hover:underline">Open ↗</a>
                          : <span className="text-xs text-ink-faint">{l.shop_checked_at ? "Not on the Deere shop" : "Not looked up yet"}</span>}
                      </Td>
                    ),
                    eau: <Td key="eau" align="right" className="tabular py-3 align-top">{l.eau ? formatQty(l.eau) : dash}</Td>,
                    online_price: (
                      <Td key="online_price" className="whitespace-normal! py-3 align-top">
                        <button type="button" onClick={() => setPricing(l)} className="block w-full min-w-0 text-left">
                          {l.online_price ? (<>
                            <span className="tabular block font-medium text-ink">{formatQty(l.online_price)} {l.price_currency}</span>
                            <span className="block text-xs text-ink-muted">{l.price_source ? SOURCE_SHORT[l.price_source] : "—"}</span>
                            {l.price_note && <span className="block truncate text-xs text-ink-muted" title={l.price_note}>{l.price_note}</span>}
                          </>) : <span className="font-medium text-accent hover:underline">Add price</span>}
                        </button>
                        {l.price_looked_up_at && (
                          <span className="mt-0.5 block whitespace-nowrap text-2xs text-ink-faint" title={`Last price lookup on the Deere shop: ${formatDateTime(l.price_looked_up_at)} (IST)`}>
                            {l.online_price ? "Looked up" : "No price"} {shortDateTime(l.price_looked_up_at)}
                          </span>
                        )}
                      </Td>
                    ),
                    value: (
                      <Td key="value" align="right" className="py-3 align-top">
                        {l.value ? (
                          <span className="tabular inline-flex items-center gap-1 font-medium" title={l.price_source !== "deere_shop" ? `Price from ${l.price_source ? rfq.price_sources[l.price_source] : "—"}${l.price_note ? `: ${l.price_note}` : ""}` : undefined}>
                            {l.price_source && l.price_source !== "deere_shop" && <AlertIcon size={12} className="text-tint-amber-ink" />}
                            {formatQty(l.value)}{l.price_currency && l.price_currency !== "USD" ? ` ${l.price_currency}` : ""}
                          </span>
                        ) : dash}
                      </Td>
                    ),
                    moq: (
                      <Td key="moq" className="py-2 align-top">
                        <NumberInput key={`m${l.sash_moq}`} label={`MOQ of ${l.part_number}`} placeholder="MOQ" value={l.sash_moq} entered={entered(l)}
                                     onSave={(v) => save(l, { sash_moq: v }, `${l.part_number}: MOQ ${v ? "saved" : "cleared"}.`)} />
                      </Td>
                    ),
                    price: (
                      <Td key="price" className="whitespace-normal! py-2 align-top">
                        <NumberInput key={`p${l.sash_price}`} label={`Price of ${l.part_number}`} placeholder="Price" value={l.sash_price} entered={entered(l)}
                                     onSave={(v) => save(l, { sash_price: v }, `${l.part_number}: Price ${v ? "saved" : "cleared"}.`)} />
                        {l.sash_price_source && <span className="block px-2 text-right text-xs text-ink-muted">{priceSource(l.sash_price_source, l.part_number)}</span>}
                        <QuotedSupplier rfqId={rfq.id} line={l}
                                        onSave={(v) => save(l, { quoted_vendor_id: v }, `${l.part_number}: supplier ${v ? "saved" : "cleared"}.`)} />
                      </Td>
                    ),
                    tooling: (
                      <Td key="tooling" className="py-2 align-top">
                        <NumberInput key={`t${l.sash_tooling_cost}`} label={`Tooling cost of ${l.part_number}`} placeholder="Cost" value={l.sash_tooling_cost} entered={entered(l)}
                                     onSave={(v) => save(l, { sash_tooling_cost: v }, `${l.part_number}: Tooling cost ${v ? "saved" : "cleared"}.`)} />
                      </Td>
                    ),
                  };
                  return <tr key={l.id} className="text-sm hover:bg-neutral-50">{columns.shown.map((c) => cells[c.key])}</tr>;
                })}
              </tbody>
            </Table>
            </div>
          ) : null}
      </Panel>
      </>}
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
function priceSource(s: NonNullable<RfqLine["sash_price_source"]>, part: string | null): ReactNode {
  if (s.source === "entered") return "Typed in";
  if (s.source === "product") return "From Product table";
  if (!s.invoice) return "From invoice";
  return <>From invoice <InvoiceNumberLink number={s.invoice} kind={s.kind} part={part ?? undefined} />{s.invoice_date ? ` (${formatDate(s.invoice_date)})` : ""}</>;
}

// Who last typed SASH's MOQ / Price / Tooling Cost of a part, and when (the boxes' tooltip).
function entered(l: RfqLine): string | undefined {
  return l.sash_entered_at ? `Last saved ${formatDateTime(l.sash_entered_at)} by ${l.sash_entered_by ?? "—"}` : undefined;
}

// A number SASH fills in (MOQ, Price, Tooling Cost): a box, saved when it is left or on Enter (Escape puts the saved
// value back); blank clears it. Only numbers of 0 or more (commas allowed): anything else stays in the box in red and is
// not sent. Shows Saving…, a tick once saved, red when the save failed (the toast says why). Rendered with key = the
// saved value, so a reload with a new value starts it afresh.
function NumberInput({ label, placeholder, value, entered, onSave }: {
  label: string; placeholder: string; value: string | null; entered?: string; onSave: (value: string) => Promise<boolean>;
}) {
  const [text, setText] = useState(value ?? "");
  const [state, setState] = useState<"idle" | "saving" | "saved" | "invalid" | "failed">("idle");
  async function commit() {
    const typed = text.trim();
    if (state === "saving") return;
    if (typed === (value ?? "")) { setState((s) => (s === "saved" ? s : "idle")); return; }
    const n = Number(typed.replace(/,/g, ""));
    if (typed && (!Number.isFinite(n) || n < 0)) { setState("invalid"); return; }
    setState("saving");
    setState((await onSave(typed)) ? "saved" : "failed");
  }
  const bad = state === "invalid" || state === "failed";
  return (
    <span className="relative block">
      {state === "saved" && <CheckIcon size={13} className="pointer-events-none absolute left-1.5 top-2.5 text-inc" aria-hidden />}
      <input value={text} onChange={(e) => { setText(e.target.value); if (state !== "saving") setState("idle"); }} onBlur={commit}
             onKeyDown={(e) => {
               if (e.key === "Enter") e.currentTarget.blur();
               if (e.key === "Escape") { setText(value ?? ""); setState("idle"); }
             }}
             inputMode="decimal" aria-label={label} aria-invalid={bad || undefined} placeholder={placeholder} disabled={state === "saving"}
             title={state === "invalid" ? "A number of 0 or more (blank clears it)" : entered}
             className={`tabular h-8 w-full rounded-md border bg-white px-2 text-right text-sm placeholder:text-ink-faint focus:outline-none focus:ring-2 disabled:opacity-60 ${
               bad ? "border-dec focus:ring-dec/20" : "border-neutral-300 hover:border-neutral-400 focus:border-accent focus:ring-accent/20"}`} />
      {state !== "idle" && state !== "saved" && (
        <span className={`block px-1 text-right text-xs ${bad ? "text-dec" : "text-ink-muted"}`}>
          {state === "saving" ? "Saving…" : state === "invalid" ? "0 or more" : "Not saved"}
        </span>
      )}
    </span>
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
