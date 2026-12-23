"use client";

import { useState } from "react";
import { api, ApiError } from "@/lib/api";
import { can } from "@/lib/permissions";
import { formatCount, formatDate, formatQty } from "@/lib/format";
import type { PurchaseOrderRow, PurchaseOrdersPage, VendorPoImportInfo } from "@/lib/types";
import { PurchaseIssuesPanel } from "@/components/purchases/purchase-issues";
import { RelatedLink } from "@/components/orders/related-popover";
import { Dropdown } from "@/components/orders/orders-menu";
import { Sheet } from "@/components/ui/sheet";
import { BusinessPicker, useBusiness } from "@/components/business-switch";
import { CheckIcon, ChevronDownIcon, DownloadIcon, FileIcon, TruckIcon, UploadIcon } from "@/components/icons";
import { Kpi } from "@/components/upload-summary";
import { useSession } from "@/components/session";
import { useToast } from "@/components/toast";
import { useApi, useDebounced } from "@/components/use-api";
import { useListQuery } from "@/components/use-list-query";
import { Button } from "@/components/ui/button";
import { Alert, EmptyState } from "@/components/ui/feedback";
import { FilterChips, FilterMenu, type FilterGroup } from "@/components/ui/filter-menu";
import { ListToolbar } from "@/components/ui/list-toolbar";
import { PageHeader, Panel } from "@/components/ui/panel";
import { SearchInput } from "@/components/ui/search-input";
import { TableSkeleton } from "@/components/ui/skeleton";
import { Pagination, Table, Td, Th } from "@/components/ui/table";
import { ColumnsMenu } from "@/components/ui/columns-menu";
import { useTableColumns, type ColumnDef } from "@/components/use-table-columns";
import { downloadCsv, fetchAllRows } from "@/components/ui/export-button";
import { ListUploadSheet } from "@/components/orders/list-upload-sheet";
import { Tabs } from "@/components/ui/tabs";

// The columns of the vendor POs table (Columns chooses and orders them per user).
const PO_COLUMNS: ColumnDef[] = [
  { key: "number", label: "Vendor PO" },
  { key: "vendor", label: "Vendor" },
  { key: "order", label: "Order" },
  { key: "order_date", label: "Order date" },
  { key: "qty", label: "Quantity", align: "right" },
  { key: "received", label: "Received" },
];

// The columns of a vendor PO's receipts (Columns chooses and orders them per user); Remove (admins) is last. The vendor
// invoice is the vendor's own, not a SASH invoice: plain text.
const RECEIPT_COLUMNS: ColumnDef[] = [
  { key: "received_on", label: "Date received" },
  { key: "invoice_number", label: "Vendor invoice" },
  { key: "qty", label: "Quantity", align: "right" },
];

// The columns of an upload's skipped rows (Columns chooses and orders them per user).
const SKIPPED_COLUMNS: ColumnDef[] = [
  { key: "row", label: "Row" },
  { key: "po_number", label: "Deere PO" },
  { key: "part_number", label: "Part" },
  { key: "vendor", label: "Vendor" },
  { key: "vendor_po", label: "Vendor PO" },
  { key: "reason", label: "Reason" },
];

// The columns of the rows uploaded again with other values (Columns chooses and orders them per user); the tick is first.
const CONFLICT_COLUMNS: ColumnDef[] = [
  { key: "row", label: "Row" },
  { key: "order", label: "Order / invoice · part" },
  { key: "vendor", label: "Vendor" },
  { key: "current", label: "Current" },
  { key: "new", label: "In this file" },
];

const dash = <span className="text-neutral-300">—</span>;

// The Filter panel, by section (as on Orders, Products and Vendors); Vendor and Order type list those of the business
// shown (from the server). Several choices of a group: any of them.
function poFilters(facets: PurchaseOrdersPage["facets"] | undefined): FilterGroup[] {
  return [
    { section: "Vendor PO", key: "vendor", label: "Vendor", options: (facets?.vendors ?? []).map((v) => ({ value: String(v.id), label: v.name })) },
    { section: "Vendor PO", key: "source", label: "Source", options: [{ value: "app", label: "Generated here" }, { value: "file", label: "From uploaded list" }] },
    { section: "Vendor PO", key: "placed", label: "Order placed", options: [{ value: "yes", label: "Order placed" }, { value: "no", label: "Not placed yet" }] },
    { section: "Vendor PO", key: "order_date", label: "Order date", type: "date-range", options: [] },
    { section: "Goods", key: "received", label: "Goods received", options: [
      { value: "none", label: "Nothing received" }, { value: "partial", label: "Partly received" },
      { value: "full", label: "Received in full" }, { value: "over", label: "More received than ordered" },
    ] },
    { section: "Goods", key: "received_on", label: "Date received", type: "date-range", options: [] },
    { section: "Deere order", key: "order_type", label: "Order type", options: (facets?.order_types ?? []).map((t) => ({ value: t, label: t })) },
    { section: "Deere order", key: "ship_date", label: "Ship date", type: "date-range", options: [] },
  ];
}

// Purchase orders: every vendor PO (generated with Place order, or recorded from an uploaded vendor PO list) with its
// order, Qty, Order placed and Goods received. Upload vendor PO list (Orders edit, one business): the Deere dump with
// Vendor Name, PO Qty Issued and the vendor PO number; each listed order gets that vendor PO on the Orders page.
// Nothing already recorded is overwritten; the rows skipped are shown with the reason.
export default function PurchaseOrdersPage() {
  const me = useSession().user;
  const editor = can(me, "orders", "edit"); // the client's users upload these files too
  const admin = me?.role === "admin";
  const [receipts, setReceipts] = useState<PurchaseOrderRow | null>(null);
  const { view: business } = useBusiness();
  const columns = useTableColumns("vendor_pos", PO_COLUMNS);
  const list = useListQuery({}, 100);
  const [search, setSearch] = useState("");
  const q = useDebounced(search.trim());
  const { data, error, loading, reload } = useApi<PurchaseOrdersPage>("/api/purchase_orders", {
    q, ...list.filters, page: list.page, per_page: list.perPage,
  });
  const filters = poFilters(data?.facets);
  const filtered = !!q || Object.values(list.filters).some(Boolean);
  const [result, setResult] = useState<VendorPoImportInfo | null>(null);
  // Rows of an upload that came again with other values: the modal to override them or keep the earlier values.
  const [conflicts, setConflicts] = useState<VendorPoImportInfo | null>(null);
  const uploaded = (r: VendorPoImportInfo) => { setResult(r); if (r.conflicts.some((c) => c.status === "open")) setConflicts(r); reload(); };
  // Tabs, as on Products and Vendors: the vendor POs, and the rows of uploaded files that were not recorded.
  const [view, setView] = useState<"list" | "issues">("list");

  return (
    <>
      <PageHeader title="Purchase orders" description="Vendor POs placed for Deere orders (generated here, or uploaded as a vendor PO list) and what the vendors delivered."
                  actions={<div className="flex flex-wrap items-center gap-2"><BusinessPicker />{editor && <UploadMenu business={business} onDone={uploaded} />}</div>} />
      <div className="mb-5 flex items-center border-b border-line">
        <Tabs active={view} onChange={setView} tabs={[
          { key: "list" as const, label: "Vendor POs", count: data?.counts.total ?? null },
          { key: "issues" as const, label: "Import issues", count: data?.counts.issues ?? null },
        ]} />
      </div>
      {data && view === "list" && (
        <dl className="mb-5 grid grid-cols-2 gap-4 lg:grid-cols-4">
          <Kpi label="Vendor POs" value={formatCount(data.counts.total)} hint="Generated here and from uploaded lists" icon={<FileIcon size={16} />}
               tint="violet" onClick={() => { list.clearFilters(); setSearch(""); }} />
          <Kpi label="From uploaded lists" value={formatCount(data.counts.file)} hint="Recorded from vendor PO lists" icon={<UploadIcon size={16} />}
               tint="aqua" onClick={() => list.setFilter("source", "file")} />
          <Kpi label="Generated here" value={formatCount(data.counts.app)} hint="With Place order on the Orders page" icon={<TruckIcon size={16} />}
               tint="amber" onClick={() => list.setFilter("source", "app")} />
          <Kpi label="Goods not received in full" value={formatCount(data.counts.awaiting)} hint="Vendor material still to come to SASH Faridabad" icon={<CheckIcon size={16} />}
               tint="dec" onClick={() => list.setFilter("received", "none,partial")} />
        </dl>
      )}
      {result && <ImportResult result={result} onClose={() => setResult(null)} onReview={() => setConflicts(result)} />}
      {conflicts && <ConflictsModal upload={conflicts} onClose={() => setConflicts(null)} onDone={(r) => { setResult(r); setConflicts(null); reload(); }} />}
      {view === "issues" ? <PurchaseIssuesPanel canEdit={editor} onChanged={reload} /> : <Panel flush>
        <ListToolbar summary={data ? `${formatCount(data.meta.total)} vendor PO${data.meta.total === 1 ? "" : "s"}` : ""}>
          <SearchInput label="Search purchase orders" placeholder="Search PO, vendor, Deere PO or part" value={search}
                       onSearch={(v) => { setSearch(v); list.resetPage(); }} className="w-full sm:w-72" />
          <FilterMenu groups={filters} values={list.filters} onChange={list.setFilter} onClear={list.clearFilters} />
          <ColumnsMenu {...columns.menu} />
          <ExportMenu columns={columns.shown}
            load={() => fetchAllRows<PurchaseOrderRow>("/api/purchase_orders", { q, ...list.filters })} />
        </ListToolbar>
        <FilterChips groups={filters} values={list.filters} onChange={list.setFilter} onClear={list.clearFilters} />
        {error ? (
          <div className="p-4"><Alert title="Could not load the purchase orders">{error.message}</Alert></div>
        ) : loading && !data ? (
          <TableSkeleton rows={8} columns={9} />
        ) : data && data.data.length === 0 ? (
          <EmptyState title={filtered ? "No purchase orders match" : "No purchase orders yet"}
                      description={filtered ? "Try a different search or clear the filters." : "Generate POs with Place order on the Orders page, or upload a vendor PO list."}
                      action={filtered ? <Button size="sm" onClick={() => { list.clearFilters(); setSearch(""); }}>Clear search and filters</Button> : undefined} />
        ) : data && (<>
          <Table minWidth="min-w-[960px]" stickyHeader>
            <thead>
              <tr>
                {columns.shown.map((c) => columns.head(c, <Th key={c.key} align={c.align} title={c.key === "order_date" ? "The day SASH received the Deere order (Firm Date)" : undefined}>{c.label}</Th>))}
              </tr>
            </thead>
            <tbody>
              {data.data.map((row) => <Row key={row.id} row={row} columns={columns.shown} editor={editor} onReceipts={() => setReceipts(row)} />)}
            </tbody>
          </Table>
          <Pagination meta={data.meta} onPage={list.setPage} onPerPage={list.setPerPage} noun="vendor POs" />
        </>)}
      </Panel>}
      {receipts && <Receipts row={receipts} editor={editor} admin={admin} onClose={() => setReceipts(null)} onChanged={reload} />}
    </>
  );
}

// The quantities of a vendor PO for the exports: its Qty, the pieces received (its receipts) and what is still to come
// (Qty less received, never below 0: as the Receipts sheet's Add receipt suggests it).
const round = (n: number) => Math.round(n * 1000) / 1000;
function poQty(r: PurchaseOrderRow) {
  const ordered = Number(r.qty) || 0;
  const received = Number(r.received_qty) || 0;
  return { ordered, received, pending: Math.max(ordered - received, 0) };
}

// The three quantity columns both exports end with.
const QTY_COLUMNS = [
  { key: "total_order_qty", label: "Total order qty" },
  { key: "received_qty", label: "Received qty" },
  { key: "pending_qty", label: "Pending qty" },
];

// One part of the part-wise export: the vendor POs of the list for that part, totalled.
type PartTotal = { part_number: string; units: Set<string>; vendors: Set<string>; pos: number; ordered: number; received: number; pending: number };

const PART_COLUMNS = [
  { key: "part_number", label: "Part" },
  { key: "unit", label: "Unit" },
  { key: "vendors", label: "Vendors" },
  { key: "pos", label: "Vendor POs" },
  ...QTY_COLUMNS,
];

// Export menu beside Columns: "Export" downloads the vendor POs as listed (the columns shown, in their order, then
// Total order qty, Received qty and Pending qty of each vendor PO); "Part-wise export" one line per part, the vendor POs
// of the list totalled. Both take every vendor PO of the search and filters, not only the page on screen.
function ExportMenu({ columns, load }: { columns: ColumnDef[]; load: () => Promise<PurchaseOrderRow[]> }) {
  const notify = useToast();
  const [busy, setBusy] = useState(false);

  async function run(kind: "list" | "parts") {
    setBusy(true);
    try {
      const rows = await load();
      if (kind === "list") {
        downloadCsv<PurchaseOrderRow>("vendor-pos", [...columns, ...QTY_COLUMNS], rows, (r, key) => {
          const last = r.receipts[r.receipts.length - 1];
          const qty = poQty(r);
          switch (key) {
            case "number": return r.number;
            case "vendor": return r.vendor_name;
            case "order": return `${r.part_number} · PO ${r.po_number} · ${r.po_line_number} · ship ${formatDate(r.ship_date)}`;
            case "order_date": return r.order_date ? formatDate(r.order_date) : "";
            case "qty": return `${formatQty(r.qty)} ${r.unit ?? ""}`.trim();
            case "total_order_qty": return round(qty.ordered);
            case "received_qty": return round(qty.received);
            case "pending_qty": return round(qty.pending);
            default: return Number(r.received_qty) > 0 ? `${formatQty(r.received_qty)} of ${formatQty(r.qty)}${last ? ` · ${formatDate(last.received_on)} · inv ${last.invoice_number}` : ""}` : "Not received";
          }
        });
      } else {
        const parts = new Map<string, PartTotal>();
        for (const r of rows) {
          const p = parts.get(r.part_number) ?? { part_number: r.part_number, units: new Set(), vendors: new Set(), pos: 0, ordered: 0, received: 0, pending: 0 };
          const qty = poQty(r);
          if (r.unit) p.units.add(r.unit);
          p.vendors.add(r.vendor_name);
          p.pos += 1;
          p.ordered += qty.ordered;
          p.received += qty.received;
          p.pending += qty.pending; // each vendor PO's own pending: more received on one PO does not cover another
          parts.set(r.part_number, p);
        }
        const list = [...parts.values()].sort((a, b) => a.part_number.localeCompare(b.part_number));
        downloadCsv<PartTotal>("vendor-pos-part-wise", PART_COLUMNS, list, (p, key) => {
          switch (key) {
            case "part_number": return p.part_number;
            case "unit": return [...p.units].join(" / ");
            case "vendors": return [...p.vendors].join("; ");
            case "pos": return p.pos;
            case "total_order_qty": return round(p.ordered);
            case "received_qty": return round(p.received);
            default: return round(p.pending);
          }
        });
      }
    } catch {
      notify("The export failed. Try again.", "error");
    } finally {
      setBusy(false);
    }
  }

  const items: { kind: "list" | "parts"; label: string; hint: string }[] = [
    { kind: "list", label: "Export", hint: "Each vendor PO as listed, with Total order, Received and Pending qty" },
    { kind: "parts", label: "Part-wise export", hint: "One line per part: the vendor POs of this list totalled" },
  ];
  return (
    <Dropdown width="w-80" label={<span className="inline-flex items-center gap-1.5"><DownloadIcon size={15} className="text-ink-muted" />{busy ? "Exporting…" : "Export"}</span>}>
      {(close) => (
        <div className="py-1">
          {items.map((i) => (
            <button key={i.kind} type="button" role="menuitem" disabled={busy} onClick={() => { close(); void run(i.kind); }}
                    className="flex w-full flex-col px-4 py-2.5 text-left transition-colors hover:bg-canvas disabled:opacity-60">
              <span className="text-sm font-medium text-ink">{i.label}</span>
              <span className="text-xs text-ink-muted">{i.hint}</span>
            </button>
          ))}
        </div>
      )}
    </Dropdown>
  );
}

function Row({ row, columns, editor, onReceipts }: { row: PurchaseOrderRow; columns: ColumnDef[]; editor: boolean; onReceipts: () => void }) {
  const received = Number(row.received_qty);
  const full = received >= Number(row.qty) && received > 0;
  const last = row.receipts[row.receipts.length - 1];
  return (
    <tr className="hover:bg-subtle/60">
      {columns.map((c) => {
        switch (c.key) {
        case "number": return (
      <Td key={c.key} className="max-w-48 py-2">
        <span className="block truncate font-medium" title={row.number}>{row.number}</span>
        <span className="block truncate text-xs text-ink-muted" title={row.filename ?? undefined}>{row.source === "file" ? "Uploaded list" : "Generated here"}</span>
      </Td>
        );
        // Vendor and part open their panels (the vendor's parts and details; the Product summary).
        case "vendor": return (
      <Td key={c.key} className="max-w-44 truncate" title={row.vendor_name}><RelatedLink kind="vendor" value={row.vendor_name} id={row.vendor_id} /></Td>
        );
        case "order": return (
      <Td key={c.key} className="py-2">
        <span className="block"><RelatedLink kind="part" value={row.part_number} /></span>
        <span className="block text-xs text-ink-muted">PO {row.po_number} · {row.po_line_number} · ship {formatDate(row.ship_date)}</span>
      </Td>
        );
        // Order date: the day SASH received the Deere order (its first upload as Firm / Order).
        case "order_date": return (
      <Td key={c.key}>{row.order_date ? formatDate(row.order_date) : dash}</Td>
        );
        case "qty": return (
      <Td key={c.key} align="right">{formatQty(row.qty)} <span className="text-xs text-ink-muted">{row.unit}</span></Td>
        );
        // Received: Qty received of the PO's Qty, the last vendor invoice and its date; the button lists or adds receipts.
        default: return (
      <Td key={c.key} className="py-2">
        <button type="button" onClick={onReceipts} className="group text-left" title="Receipts: date received and vendor invoice">
          <span className={`block font-medium ${full ? "text-inc" : received > 0 ? "text-tint-amber-ink" : "text-ink-muted"}`}>
            {received > 0 ? `${full ? "✓ " : ""}${formatQty(row.received_qty)} of ${formatQty(row.qty)}` : "Not received"}
          </span>
          <span className="block text-xs text-ink-muted group-hover:text-accent">
            {last ? `${formatDate(last.received_on)} · inv ${last.invoice_number}${row.receipts.length > 1 ? ` +${row.receipts.length - 1}` : ""}` : editor ? "+ Add receipt" : ""}
          </span>
        </button>
      </Td>
        );
        }
      })}
    </tr>
  );
}

// Receipts of one vendor PO: each delivery with its date received, vendor invoice number and Qty; editors add one by
// hand (a Purchase Received file adds them in bulk), an admin removes a wrong one.
function Receipts({ row, editor, admin, onClose, onChanged }: { row: PurchaseOrderRow; editor: boolean; admin: boolean; onClose: () => void; onChanged: () => void }) {
  const notify = useToast();
  const open = Math.max(Number(row.qty) - Number(row.received_qty), 0);
  const [form, setForm] = useState({ received_on: new Date().toISOString().slice(0, 10), invoice_number: "", qty: open ? String(open) : "" });
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  async function add() {
    setBusy(true);
    setError(null);
    try {
      await api.post(`/api/vendor_orders/${row.id}/receipts`, form);
      notify(`Receipt of ${formatQty(form.qty)} pcs added to ${row.number}.`);
      onChanged();
      onClose();
    } catch (err) {
      setError(err instanceof ApiError ? err.message : "Could not add the receipt.");
    } finally {
      setBusy(false);
    }
  }
  async function remove(id: number) {
    try {
      await api.delete(`/api/vendor_orders/${row.id}/receipts/${id}`);
      notify("Receipt removed.");
      onChanged();
      onClose();
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not remove the receipt.", "error");
    }
  }
  const input = "h-9 w-full rounded-md border border-neutral-300 bg-white px-2.5 text-sm";
  const columns = useTableColumns("vendor_po_receipts", RECEIPT_COLUMNS);
  return (
    <Sheet open onClose={onClose} title={`Received · ${row.number}`} icon={<CheckIcon size={18} />}
           description={<>{row.vendor_name} · {row.part_number} · ordered {formatQty(row.qty)} pcs, received {formatQty(row.received_qty)}</>}>
      {row.receipts.length === 0 ? <p className="mb-4 text-sm text-ink-muted">Nothing received yet.</p> : (<>
        <div className="mb-2 flex justify-end gap-1"><ColumnsMenu {...columns.menu} /></div>
        <div className="mb-5 overflow-hidden rounded-lg border border-line">
          <Table dense minWidth="min-w-0">
            <thead><tr>{columns.shown.map((c) => columns.head(c, <Th key={c.key} align={c.align}>{c.label}</Th>))}{admin && <Th />}</tr></thead>
            <tbody>
              {row.receipts.map((r) => (
                <tr key={r.id}>
                  {columns.shown.map((c) => c.key === "received_on" ? <Td key={c.key}>{formatDate(r.received_on)}</Td>
                    : c.key === "invoice_number" ? <Td key={c.key}>{r.invoice_number}</Td>
                    : <Td key={c.key} align="right">{formatQty(r.qty)}</Td>)}
                  {admin && <Td align="right"><button type="button" onClick={() => remove(r.id)} className="text-xs font-medium text-dec hover:underline">Remove</button></Td>}
                </tr>
              ))}
            </tbody>
          </Table>
        </div>
      </>)}
      {editor && (
        <div className="space-y-3 rounded-lg border border-line p-4">
          <h3 className="text-sm font-semibold text-ink">Add receipt</h3>
          {error && <Alert>{error}</Alert>}
          <div className="grid gap-3 sm:grid-cols-3">
            <label className="space-y-1 text-sm"><span className="block font-medium">Date received</span>
              <input type="date" value={form.received_on} onChange={(e) => setForm({ ...form, received_on: e.target.value })} className={input} /></label>
            <label className="space-y-1 text-sm"><span className="block font-medium">Vendor invoice no.</span>
              <input value={form.invoice_number} onChange={(e) => setForm({ ...form, invoice_number: e.target.value })} className={input} placeholder="e.g. FE/26-27/00988" /></label>
            <label className="space-y-1 text-sm"><span className="block font-medium">Quantity (pcs)</span>
              <input type="number" min="0" step="any" value={form.qty} onChange={(e) => setForm({ ...form, qty: e.target.value })} className={`${input} tabular`} /></label>
          </div>
          <div className="flex justify-end"><Button variant="primary" onClick={add} disabled={busy}>{busy ? "Saving…" : "Add receipt"}</Button></div>
        </div>
      )}
    </Sheet>
  );
}

// One Upload button: its menu uploads a vendor PO list ("orders") or a Purchase Received file ("received"), one .xlsx
// of the chosen business.
function UploadMenu({ business, onDone }: { business: string; onDone: (result: VendorPoImportInfo) => void }) {
  const [sheet, setSheet] = useState<VendorPoImportInfo["kind"] | null>(null);
  const items: { kind: VendorPoImportInfo["kind"]; label: string; hint: string }[] = [
    { kind: "orders", label: "Vendor PO list", hint: "Deere dump with Vendor Name, PO Qty Issued and vendor PO number" },
    { kind: "received", label: "Purchase received", hint: "Vendor Invoice Date, Invoice No., Part, vendor, Quantity" },
  ];
  if (business === "all") {
    return <Button disabled title="Choose DTP or GMBH first: a file is for one business."><UploadIcon size={15} />Upload</Button>;
  }
  return (
    <>
      <Dropdown width="w-80" label={<span className="inline-flex items-center gap-1.5"><UploadIcon size={15} className="text-ink-muted" />Upload</span>}>
        {(close) => (
          <div className="py-1">
            {items.map((i) => (
              <button key={i.kind} type="button" role="menuitem" onClick={() => { close(); setSheet(i.kind); }}
                      className="flex w-full flex-col px-4 py-2.5 text-left transition-colors hover:bg-canvas">
                <span className="text-sm font-medium text-ink">{i.label}</span>
                <span className="text-xs text-ink-muted">{i.hint}</span>
              </button>
            ))}
          </div>
        )}
      </Dropdown>
      {sheet && <ListUploadSheet kind={sheet} onClose={() => setSheet(null)} onDone={onDone} />}
    </>
  );
}

// The result of an upload: how many vendor POs were recorded, the rows skipped by reason, and (on demand) every skipped
// row with its reason (Columns chooses and orders their columns; a part opens its Product summary).
function ImportResult({ result, onClose, onReview }: { result: VendorPoImportInfo; onClose: () => void; onReview: () => void }) {
  const open = result.conflicts.filter((c) => c.status === "open").length;
  const [shown, setShown] = useState(false);
  const columns = useTableColumns("vendor_po_skipped", SKIPPED_COLUMNS);
  const reasons = Object.entries(result.skipped.reduce<Record<string, number>>((acc, s) => {
    const r = s.reason;
    const kind = r.startsWith("vendor ") ? "Vendor not in Vendors" : r.startsWith("the order is already fully ordered") ? "Already fully ordered"
      : r.startsWith("already recorded") ? "Already recorded" : r.startsWith("a Forecast") ? "Forecast line"
      : r.startsWith("no vendor PO") ? "No vendor PO for part + vendor" : r.startsWith("everything ordered") ? "Already received in full"
      : r.includes("more than the vendor POs still had open") ? "More than ordered (rest recorded)"
      : r.startsWith("no ") && r.includes("in the order data") ? "Order not found" : "Other";
    acc[kind] = (acc[kind] ?? 0) + 1;
    return acc;
  }, {})).sort((a, b) => b[1] - a[1]);

  return (
    <section className="mb-5 overflow-hidden rounded-xl border border-line bg-white shadow-card">
      <div className="flex flex-wrap items-center gap-3 px-4 py-3 sm:px-5">
        <span className={`flex h-8 w-8 shrink-0 items-center justify-center rounded-md ${result.skipped.length ? "bg-tint-amber text-tint-amber-ink" : "bg-inc-bg text-inc"}`}>
          <UploadIcon size={16} />
        </span>
        <div className="min-w-0 flex-1">
          <p className="truncate text-sm font-semibold text-ink" title={result.filename}>{result.filename}</p>
          <p className="text-xs text-ink-muted">
            <span className="font-semibold text-inc">{formatCount(result.created)} {result.kind === "received" ? "receipt rows" : "vendor POs"} recorded</span>
            {" · "}<span className={result.skipped.length ? "font-semibold text-dec" : ""}>{formatCount(result.skipped.length)} skipped</span>
            {" · "}{formatCount(result.rows)} rows · nothing already recorded was overwritten · open problems are on the Import issues tab
          </p>
        </div>
        {open > 0 && <Button size="sm" variant="primary" onClick={onReview}>Review {formatCount(open)} changed row{open === 1 ? "" : "s"}</Button>}
        <Button size="sm" variant="ghost" onClick={onClose}>Close</Button>
      </div>
      {result.skipped.length > 0 && (<>
        <div className="flex flex-wrap items-center gap-2 border-t border-line bg-subtle/50 px-4 py-2.5 sm:px-5">
          {reasons.map(([kind, n]) => (
            <span key={kind} className="rounded-full border border-neutral-200 bg-white px-2.5 py-1 text-xs text-ink">
              {kind} <span className="font-semibold">{formatCount(n)}</span>
            </span>
          ))}
          <button type="button" onClick={() => setShown((o) => !o)} className="ml-auto inline-flex items-center gap-1 text-xs font-medium text-accent hover:underline">
            {shown ? "Hide skipped rows" : "Show skipped rows"}
            <ChevronDownIcon size={13} className={shown ? "rotate-180" : ""} />
          </button>
          {shown && <ColumnsMenu {...columns.menu} />}
        </div>
        {shown && (
          <div className="max-h-80 overflow-auto border-t border-line">
            <Table dense minWidth="min-w-[820px]" stickyHeader>
              <thead><tr>{columns.shown.map((c) => columns.head(c, <Th key={c.key}>{c.label}</Th>))}</tr></thead>
              <tbody>
                {result.skipped.map((s) => (
                  <tr key={`${s.row}-${s.vendor_po}`}>
                    {columns.shown.map((c) => {
                      switch (c.key) {
                        case "row": return <Td key={c.key} className="tabular text-ink-muted">{s.row}</Td>;
                        case "po_number": return <Td key={c.key}>{s.po_number || dash}</Td>;
                        case "part_number": return <Td key={c.key}>{s.part_number ? <RelatedLink kind="part" value={s.part_number} /> : dash}</Td>;
                        case "vendor": return <Td key={c.key} className="max-w-44 truncate" title={s.vendor}>{s.vendor || dash}</Td>;
                        case "vendor_po": return <Td key={c.key} className="max-w-44 truncate" title={s.vendor_po}>{s.vendor_po || dash}</Td>;
                        default: return <Td key={c.key} className="whitespace-normal! text-ink-muted">{s.reason}</Td>;
                      }
                    })}
                  </tr>
                ))}
              </tbody>
            </Table>
          </div>
        )}
      </>)}
    </section>
  );
}

// The rows of an upload that were uploaded before with other values (a vendor PO's number or Qty, an invoice's Qty
// received for a part): tick the ones to override with the file's values; Keep current leaves the rest as they were.
// Columns chooses and orders the columns; a part opens its Product summary.
function ConflictsModal({ upload, onClose, onDone }: { upload: VendorPoImportInfo; onClose: () => void; onDone: (r: VendorPoImportInfo) => void }) {
  const notify = useToast();
  const open = upload.conflicts.filter((c) => c.status === "open");
  const [picked, setPicked] = useState<number[]>([]);
  const [busy, setBusy] = useState(false);
  const received = upload.kind === "received";
  const columns = useTableColumns("vendor_po_conflicts", CONFLICT_COLUMNS);
  async function apply(override: boolean) {
    setBusy(true);
    try {
      const ids = override ? picked : [];
      const keep = open.map((c) => c.id).filter((id) => !ids.includes(id));
      const { data } = await api.post<{ data: VendorPoImportInfo }>("/api/purchase_orders/override", { import_id: upload.id, ids, keep });
      notify(ids.length ? `${formatCount(ids.length)} row${ids.length === 1 ? "" : "s"} overridden, ${formatCount(keep.length)} kept.` : "Earlier values kept.");
      onDone(data);
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not override.", "error");
    } finally {
      setBusy(false);
    }
  }
  const all = picked.length === open.length && open.length > 0;
  return (
    <Sheet open wide onClose={onClose} title="Rows already uploaded with other values" icon={<UploadIcon size={18} />}
           description={<>{upload.filename}: {formatCount(open.length)} row{open.length === 1 ? " was" : "s were"} uploaded before with different values. Tick the ones to override with this file; the rest keep their earlier values.</>}
           footer={<>
             <Button variant="ghost" onClick={() => apply(false)} disabled={busy}>Keep current values</Button>
             <Button variant="primary" onClick={() => apply(true)} disabled={busy || picked.length === 0}>{busy ? "Saving…" : `Override ${formatCount(picked.length)} selected`}</Button>
           </>}>
      <div className="mb-2 flex justify-end gap-1"><ColumnsMenu {...columns.menu} /></div>
      <div className="overflow-hidden rounded-lg border border-line">
        <Table dense minWidth="min-w-[760px]">
          <thead>
            <tr>
              <Th className="w-10"><input type="checkbox" checked={all} onChange={() => setPicked(all ? [] : open.map((c) => c.id))} aria-label="Select all" className="h-4 w-4 accent-accent" /></Th>
              {columns.shown.map((c) => columns.head(c, <Th key={c.key}>{c.key === "order" ? (received ? "Invoice · part" : "Order") : c.label}</Th>))}
            </tr>
          </thead>
          <tbody>
            {open.map((c) => {
              const changed = (a?: string | null, b?: string | null) => a !== b ? "font-semibold text-dec" : "";
              return (
                <tr key={c.id} className="cursor-pointer hover:bg-subtle/60" onClick={() => setPicked((p) => p.includes(c.id) ? p.filter((x) => x !== c.id) : [...p, c.id])}>
                  <Td><input type="checkbox" checked={picked.includes(c.id)} readOnly className="h-4 w-4 accent-accent" aria-label={`Override row ${c.row}`} /></Td>
                  {columns.shown.map((col) => {
                    switch (col.key) {
                      case "row": return <Td key={col.key} className="tabular text-ink-muted">{c.row}</Td>;
                      // The vendor invoice (Purchase received) is the vendor's own: text; the part opens its Product summary.
                      case "order": return (
                        <Td key={col.key} className="py-2">
                          <span className="block font-medium">{received ? `Invoice ${c.invoice_number}` : <RelatedLink kind="part" value={c.part_number} />}</span>
                          <span className="block text-xs text-ink-muted">{received ? <RelatedLink kind="part" value={c.part_number} /> : `PO ${c.po_number}${c.ship_date ? ` · ship ${formatDate(c.ship_date)}` : ""}`}</span>
                        </Td>
                      );
                      case "vendor": return <Td key={col.key} className="max-w-44 truncate" title={c.vendor}>{c.vendor}</Td>;
                      case "current": return (
                        <Td key={col.key} className="py-2">
                          {!received && <span className="block truncate" title={c.old.number}>{c.old.number}</span>}
                          <span className="block text-xs text-ink-muted">{formatQty(c.old.qty)} pcs{c.old.received_on ? ` · ${formatDate(c.old.received_on)}` : ""}</span>
                        </Td>
                      );
                      default: return (
                        <Td key={col.key} className="py-2">
                          {!received && <span className={`block truncate ${changed(c.old.number, c.new.number)}`} title={c.new.number}>{c.new.number}</span>}
                          <span className={`block text-xs ${changed(c.old.qty, c.new.qty) || "text-ink-muted"}`}>{formatQty(c.new.qty)} pcs{c.new.received_on ? ` · ${formatDate(c.new.received_on)}` : ""}</span>
                        </Td>
                      );
                    }
                  })}
                </tr>
              );
            })}
          </tbody>
        </Table>
      </div>
    </Sheet>
  );
}
