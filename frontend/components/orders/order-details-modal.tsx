"use client";

import { can } from "@/lib/permissions";
import { createContext, Fragment, useContext, useState, type ReactNode } from "react";
import { api, ApiError } from "@/lib/api";
import type { InvoiceAllocationInfo, OrderHistory, OrderRow, ScheduleGroup } from "@/lib/types";
import { formatDate, formatDateTime, formatQty } from "@/lib/format";
import { AGE_TITLE, ageGroup } from "../age";
import { BoxIcon, CheckIcon, ChevronDownIcon, ChevronRightIcon, CloseIcon, DownloadIcon, EyeIcon, MapPinIcon, PlusIcon, TrashIcon, TruckIcon } from "../icons";
import { useSession } from "../session";
import { useToast } from "../toast";
import { Button } from "../ui/button";
import { ConfirmDialog } from "../ui/confirm-dialog";
import { RelatedLink } from "./related-popover";
import { InvoiceNumberLink } from "../invoices/invoice-number-link";
import { ColumnsMenu } from "../ui/columns-menu";
import { useTableColumns, type ColumnDef } from "../use-table-columns";
import { PartThumbnail } from "../products/part-thumbnail";

type Source = OrderRow["source_data"];

// One Excel cell of a row, trimmed; null when blank.
function src(data: Source, key: string) {
  const value = data?.[key];
  if (value === null || value === undefined) return null;
  const text = String(value).trim();
  return text === "" ? null : text;
}

const price = (value: string | null) => (value === null || Number.isNaN(Number(value)) ? value : Number(value).toFixed(2));

// The part's MOQ (sets) for the Schedule's ✓ / ✗ next to each Quantity.
const MoqContext = createContext<string | null>(null);

// Opens the order details panel for a row (provided by the Orders page).
export const OpenOrderContext = createContext<(row: OrderRow) => void>(() => undefined);

// PO Number in the Orders table. Clicking it opens the order details panel (supplier-portal layout).
export function OrderDetailsLink({ row }: { row: OrderRow }) {
  const open = useContext(OpenOrderContext);
  return (
    <button type="button" onClick={(e) => { e.stopPropagation(); open(row); }}
            className="font-medium text-ink underline decoration-neutral-300 underline-offset-2 transition-colors hover:text-accent hover:decoration-accent">
      {row.po_number}
    </button>
  );
}

const AGE_DOT = { green: "bg-age-green-ink", yellow: "bg-age-yellow-ink", red: "bg-age-red-ink" } as const;
const AGE_DOT_TITLE = AGE_TITLE;

// A column of the Schedule: its key (Columns saves the user's choice by it), label and value.
type ScheduleColumn = ColumnDef & { value: (r: OrderRow, description: string | null) => ReactNode };

// Labels of the columns from Deere's file are its own headers (Part Number, Type, Qty, Unit Price, EC Level, …).
// Part Number (Product summary), Invoice No. (the invoices) and MOQ are drawn by scheduleCell.
const COLUMNS: ScheduleColumn[] = [
  { key: "part_number", label: "Part Number", value: (r) => r.part_number },
  { key: "type", label: "Type", value: (r) => r.order_type },
  { key: "due_date", label: "Due Date", value: (r) => (r.due_date ? formatDate(r.due_date) : null) },
  { key: "firm_date", label: "Firm Date", value: (r) => (r.came_firm_date ? formatDate(r.came_firm_date) : null) },
  { key: "effective_firm_date", label: "Effective Firm Date", value: (r) => (r.firm_date ? formatDate(r.firm_date) : null) },
  { key: "ship_date", label: "Ship Date", value: (r) => formatDate(r.ship_date) },
  { key: "qty", label: "Quantity", value: (r) => (r.qty === null ? null : formatQty(r.qty)), align: "right" },
  // Dispatch on uploaded SASH India invoices: their numbers, the Order Qty, Qty shipped and Balance (Order less Shipped).
  { key: "invoice_no", label: "Invoice No.", value: (r) => indiaInvoices(r).map((i) => i.number).join(", ") || null },
  { key: "shipped_qty", label: "Shipped Quantity", value: (r) => (r.shipped_qty ? formatQty(r.shipped_qty) : null), align: "right" },
  { key: "balance_qty", label: "Balance Quantity", value: (r) => (r.shipped_qty && r.balance_qty ? formatQty(r.balance_qty) : null), align: "right" },
  // ✓ / ✗: the row's Qty (a combined row's total) reaches the part's MOQ or not (MoqMark).
  { key: "moq", label: "MOQ", value: () => null, align: "center" },
  { key: "uom", label: "UOM", value: () => null },
  { key: "unit_price", label: "Unit Price", value: (r) => price(src(r.source_data, "Unit Price")), align: "right" },
  { key: "unit_of_price", label: "Unit of Price", value: () => null },
  { key: "currency", label: "Currency", value: () => null },
  { key: "description", label: "Description", value: (_, description) => description },
  { key: "supplier_part_number", label: "Supplier Part Number", value: (r) => r.supplier_part_number },
  { key: "last_receipt_date", label: "Last Receipt Date", value: (r) => (r.last_receipt_date ? formatDate(r.last_receipt_date) : null) },
  { key: "last_receipt_qty", label: "Last Receipt Quantity", value: (r) => (r.last_receipt_qty === null ? null : formatQty(r.last_receipt_qty)), align: "right" },
  { key: "shipment_id", label: "Shipment ID", value: () => null },
  { key: "last_packing_list_number", label: "Last Packing List Number", value: (r) => r.last_packing_list_number },
  { key: "ec_level", label: "EC Level", value: (r) => src(r.source_data, "EC Level") },
  { key: "commodity_code", label: "International Harmonized Commodity Code", value: () => null },
  { key: "manufacturer", label: "Manufacturer", value: () => null },
  { key: "container_code", label: "Container Code", value: () => null },
  { key: "qty_per_container", label: "Quantity per Container", value: () => null },
  { key: "dock_number", label: "Dock Number", value: (r) => r.dock_number },
];

// The SASH India invoices of a Schedule row: the uploaded ones (with their id), else the numbers of its Dispatched mark
// or the dispatched orders list (looked up by number when clicked).
function indiaInvoices(r: OrderRow): { number: string; id?: number }[] {
  const uploaded = new Map((r.invoice_moves ?? []).filter((m) => m.kind === "india").map((m) => [m.invoice_number, m.invoice_id]));
  if (uploaded.size) return [...uploaded].map(([number, id]) => ({ number, id }));
  return [...new Set((r.dispatch_invoice ?? "").split(",").map((n) => n.trim()).filter(Boolean))].map((number) => ({ number }));
}

// A Schedule cell's content by its column: Part Number opens the Product summary, each Invoice No. opens the invoice
// in a window, MOQ is ✓ / ✗ (for `moqQty`: the row's Qty, a combined row's total); the rest their value or "—".
function scheduleCell(c: ScheduleColumn, r: OrderRow, description: string | null, moqQty: string | null): ReactNode {
  const none = <span className="text-neutral-300">—</span>;
  switch (c.key) {
    case "part_number": return <RelatedLink kind="part" value={r.part_number} />;
    case "moq": return <MoqMark qty={moqQty} />;
    case "invoice_no": {
      const invoices = indiaInvoices(r);
      if (invoices.length === 0) return none;
      return invoices.map((i, n) => (
        <Fragment key={i.number}>
          {n > 0 && ", "}
          <InvoiceNumberLink number={i.number} id={i.id} kind="india" part={r.part_number} />
        </Fragment>
      ));
    }
    default: return c.value(r, description) ?? none;
  }
}

// Order details content, in the app's card and table style: the order's facts (only fields the file has), its
// Ship To address, and every row of the same PO Number + Part Number + Type (`rows`, the clicked row highlighted).
// Combined orders (`combined`) show in the Schedule as one row that opens to list its orders; `onChanged` is called
// after an admin adds orders to one or takes them out. `group` gives the part's MOQ (header, and ✓ / ✗ per Quantity).
export function OrderDetailsBody({ row, rows, description, combined = [], onChanged, group }: {
  row: OrderRow; rows: OrderRow[]; description: string | null; combined?: ScheduleGroup[]; onChanged?: () => void;
  group?: OrderHistory["group"]; file?: OrderHistory["file"];
}) {
  const s = row.source_data;
  const cityLine = [src(s, "Ship to City"), [src(s, "Ship to Region"), src(s, "Ship to PostalCode")].filter(Boolean).join(" ")].filter(Boolean).join(", ");
  const address = [src(s, "Ship to Name"), src(s, "Ship To Address"), cityLine || null].filter(Boolean);
  const facts = ([
    ["PO Line", row.po_line_number],
    ["Supplier Part Number", row.supplier_part_number],
    ["Unit", row.unit?.trim() || null],
    ["MOQ", group?.moq ? `${formatQty(group.moq)}${group.pack_size > 1 ? ` sets (${formatQty(group.moq_pcs ?? String(Number(group.moq) * group.pack_size))} pcs)` : ""}` : null],
  ] as [string, string | null][]).filter(([, value]) => value);
  // Every column of the supplier-portal order view, also when the file has no value for it (Columns / Arrange choose
  // and order them per user).
  const columns = useTableColumns("order_schedule", COLUMNS);
  const today = new Date();

  return (
    <div className="space-y-4">
      {/* Order: part details, with Ship To below them in the same card */}
      <section className="overflow-hidden rounded-lg border border-line bg-gradient-to-br from-tint-violet/70 via-white to-white shadow-card">
        <div className="flex min-w-0 items-start gap-4 px-5 py-5">
          <PartThumbnail
            imageUrl={group?.image_url ?? row.image_url}
            images={group?.images ?? row.images}
            alt={row.part_number}
            size="lg"
            fallbackIcon={
              <span className="flex h-12 w-12 shrink-0 items-center justify-center rounded-xl bg-white text-tint-violet-ink shadow-card ring-1 ring-tint-violet-ink/15">
                <BoxIcon size={22} />
              </span>
            }
          />
          <div className="min-w-0 flex-1">
            <div className="flex flex-wrap items-center gap-2">
              <h3 className="text-xl font-semibold tracking-tight text-ink"><RelatedLink kind="part" value={row.part_number} /></h3>
              <span className="rounded-full bg-white px-2.5 py-0.5 text-xs font-semibold text-tint-violet-ink ring-1 ring-tint-violet-ink/20">{row.order_type}</span>
              {row.below_moq && (
                <span className="rounded-full bg-age-yellow px-2.5 py-0.5 text-xs font-semibold text-age-yellow-ink ring-1 ring-age-yellow-ink/25">
                  Below MOQ{row.moq ? ` · ${row.moq_balance ? `to order ${formatQty(row.moq_balance)} of ` : ""}MOQ ${formatQty(row.moq)}` : ""}
                </span>
              )}
            </div>
            {description && <p className="mt-1 text-sm text-ink-muted">{description}</p>}
            <div className="mt-3 flex flex-wrap gap-2 text-xs">
              <span className="rounded-md bg-white px-2 py-1 text-ink-muted ring-1 ring-line">PO <span className="tabular font-semibold text-ink"><RelatedLink kind="po" value={row.po_number} /></span></span>
              {facts.map(([label, v]) => (
                <span key={label} className="max-w-full truncate rounded-md bg-white px-2 py-1 text-ink-muted ring-1 ring-line" title={v ?? undefined}>
                  {label} <span className="font-semibold text-ink">{v}</span>
                </span>
              ))}
            </div>
          </div>
        </div>
        <div className="flex flex-wrap items-center gap-x-3 gap-y-1 border-t border-line/70 bg-white/60 px-5 py-3 text-sm">
          <span className="flex items-center gap-1.5 text-xs font-semibold uppercase tracking-wider text-ink-muted">
            <MapPinIcon size={13} className="text-tint-violet-ink" />
            Ship To
          </span>
          {address.length ? (
            <address className="min-w-0 not-italic text-ink">
              <span className="font-semibold">{address[0]}</span>
              {address.length > 1 && <span className="text-ink-muted">, {address.slice(1).join(", ")}</span>}
            </address>
          ) : (
            <span className="text-ink-faint">Not in the file</span>
          )}
        </div>
      </section>

      {/* Schedule, full width */}
      <section className="min-w-0 overflow-hidden rounded-lg border border-line bg-white shadow-card">
        <div className="flex items-center justify-between gap-2 border-b border-neutral-100 px-5 py-3">
          <h3 className="text-sm font-semibold text-ink">Schedule</h3>
          <span className="ml-auto text-xs text-ink-muted">{rows.length} row{rows.length === 1 ? "" : "s"}</span>
          <ColumnsMenu {...columns.menu} />
        </div>
        <div className="overflow-x-auto">
          <table className="min-w-full border-collapse text-sm">
            <thead>
              <tr>
                <th aria-label="Age" className="h-10 w-8 border-b border-neutral-200 bg-neutral-50 pl-5" />
                {columns.shown.map((c) => columns.head(c, (
                  <th key={c.key} className={`h-10 whitespace-nowrap border-b border-neutral-200 bg-neutral-50 px-3 text-xs font-bold uppercase tracking-wider text-neutral-800 last:pr-5 ${
                    c.align === "right" ? "text-right" : c.align === "center" ? "text-center" : "text-left"}`}>
                    {c.label}
                  </th>
                )))}
              </tr>
            </thead>
            <MoqContext.Provider value={group?.moq ?? null}>
              <ScheduleRows row={row} rows={rows} columns={columns.shown} description={description} groups={combined} today={today} onChanged={onChanged} />
            </MoqContext.Provider>
          </table>
        </div>
      </section>
    </div>
  );
}

// Schedule rows. The orders of a combined order are listed under one tinted row (combined Qty, first to last Ship
// Date) that opens and closes on click; all start closed. `columns`: the shown columns, in the user's order.
function ScheduleRows({ row, rows, columns, description, groups, today, onChanged }: {
  row: OrderRow; rows: OrderRow[]; columns: ScheduleColumn[]; description: string | null; groups: ScheduleGroup[]; today: Date; onChanged?: () => void;
}) {
  const [open, setOpen] = useState<Set<number>>(() => new Set());
  const groupOf = new Map(groups.flatMap((g) => g.member_ids.map((id) => [id, g] as const)));
  const takenOut = new Set(groups.flatMap((g) => g.removed_ids));
  const byId = new Map(rows.map((r) => [r.id, r]));

  const toggle = (anchorId: number) => setOpen((current) => {
    const next = new Set(current);
    if (next.has(anchorId)) next.delete(anchorId);
    else next.add(anchorId);
    return next;
  });

  return (
    <tbody>
      {rows.map((r) => {
        const g = groupOf.get(r.id);
        if (!g) return <ScheduleTr key={r.id} r={r} columns={columns} current={r.id === row.id} description={description} today={today} takenOut={takenOut.has(r.id)} />;
        if (r.id !== g.anchor_id) return null; // listed under its combined order
        const members = g.member_ids.map((id) => byId.get(id)).filter((m): m is OrderRow => m !== undefined);
        const expanded = open.has(g.anchor_id);
        return (
          <Fragment key={r.id}>
            <CombinedTr group={g} members={members} columns={columns} expanded={expanded} description={description} onToggle={() => toggle(g.anchor_id)} />
            {expanded && members.map((m) => (
              <ScheduleTr key={m.id} r={m} columns={columns} current={m.id === row.id} description={description} today={today} member
                          manual={g.manual_ids.includes(m.id)} removable={!g.placed && m.id !== g.anchor_id} anchorId={g.anchor_id}
                          onChanged={onChanged} />
            ))}
            {expanded && <CombinedActions group={g} rows={byId} span={columns.length + 1} onChanged={onChanged} />}
          </Fragment>
        );
      })}
    </tbody>
  );
}

// One order of the Schedule. `member`: listed under a combined order; `manual`: added to it by an admin. An admin
// can take any order but the first out of a combined order (`removable`, before the PO is generated); `takenOut`:
// an order taken out of one. Their tags and the take-out button follow the first shown column.
function ScheduleTr({ r, columns, current, description, today, member = false, manual = false, removable = false, takenOut = false, anchorId, onChanged }: {
  r: OrderRow; columns: ScheduleColumn[]; current: boolean; description: string | null; today: Date; member?: boolean; manual?: boolean;
  removable?: boolean; takenOut?: boolean; anchorId?: number; onChanged?: () => void;
}) {
  const notify = useToast();
  const admin = can(useSession().user, "orders", "edit"); // Orders edit permission
  const [busy, setBusy] = useState(false);
  const age = r.qty === null ? null : ageGroup(r.firm_date, today); // as the Firm Date column

  async function remove() {
    setBusy(true);
    try {
      await api.delete(`/api/orders/${anchorId}/merges/${r.id}`);
      notify(`PO Line ${r.po_line_number} (ship ${formatDate(r.ship_date)}) taken out of the combined order.`);
      onChanged?.();
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not take the order out.", "error");
    } finally {
      setBusy(false);
    }
  }

  return (
    <tr className={current ? "bg-accent/5" : member ? "bg-tint-violet/25" : "hover:bg-neutral-50/60"} aria-current={current || undefined}>
      <td className={`h-11 border-b border-neutral-100 pl-5 ${member ? "shadow-[inset_3px_0_0_var(--color-tint-violet-ink)]" : ""}`}>
        <span title={age ? AGE_DOT_TITLE[age] : "Under 30 days since Effective Firm Date, or no Effective Firm Date"}
              className={`block h-2.5 w-2.5 rounded-full ${age ? AGE_DOT[age] : "bg-neutral-200"}`} />
      </td>
      {columns.map((c, i) => {
        // Every order with a Qty shows its own Effective Firm Date, inside a combined order too (another line with the
        // same PO Line and Ship Date but no Qty would otherwise show theirs).
        const value = c.key === "effective_firm_date" && r.qty === null ? <span className="text-neutral-300">—</span> : scheduleCell(c, r, description, r.qty);
        return (
        <td key={c.key} className={`h-11 whitespace-nowrap border-b border-neutral-100 px-3 text-ink last:pr-5 ${
          c.align === "right" ? "tabular text-right" : c.align === "center" ? "text-center" : ""} ${current ? "font-semibold" : ""}`}>
          {i === 0 ? (
            <span className="inline-flex items-center gap-1.5">
              {value}
              {manual && <span className="rounded border border-tint-violet-ink/25 bg-white px-1.5 py-px text-xs font-medium text-tint-violet-ink">Added manually</span>}
              {takenOut && <span className="rounded border border-line bg-white px-1.5 py-px text-xs font-medium text-ink-muted">Taken out</span>}
              {removable && admin && (
                <button type="button" onClick={remove} disabled={busy} title="Take out of the combined order"
                        aria-label={`Take PO Line ${r.po_line_number} out of the combined order`}
                        className="rounded p-0.5 text-ink-muted hover:bg-subtle hover:text-ink disabled:opacity-50">
                  <CloseIcon size={13} />
                </button>
              )}
            </span>
          ) : value}
        </td>
        );
      })}
    </tr>
  );
}

// The tinted row of a combined order: the first order's values with the combined Qty and the Ship Date range; its tags
// follow the first shown column. Links in it (part, invoices) do not open or close it.
function CombinedTr({ group, members, columns, expanded, description, onToggle }: {
  group: ScheduleGroup; members: OrderRow[]; columns: ScheduleColumn[]; expanded: boolean; description: string | null; onToggle: () => void;
}) {
  const anchor = members.find((m) => m.id === group.anchor_id) ?? members[0]!;
  // The combined order's own Firm Date (the day it reached the MOQ), not its first order's.
  const merged: OrderRow = { ...anchor, qty: group.total, firm_date: group.firm_date ?? null };
  const first = members[0]?.ship_date;
  const last = members[members.length - 1]?.ship_date;
  return (
    <tr onClick={onToggle} aria-expanded={expanded} className="cursor-pointer bg-tint-violet/70 font-semibold hover:bg-tint-violet">
      <td className="h-11 border-b border-tint-violet-ink/15 pl-5 text-tint-violet-ink">
        {expanded ? <ChevronDownIcon size={14} /> : <ChevronRightIcon size={14} />}
      </td>
      {columns.map((c, i) => {
        const value = c.key === "ship_date" && first && last ? (first === last ? formatDate(first) : `${formatDate(first)} – ${formatDate(last)}`)
          // The invoice window is on <body>, but React clicks in it still reach this row.
          : c.key === "invoice_no" ? <span onClick={(e) => e.stopPropagation()}>{scheduleCell(c, merged, description, group.total)}</span>
          : scheduleCell(c, merged, description, group.total);
        return (
        <td key={c.key} className={`h-11 whitespace-nowrap border-b border-tint-violet-ink/15 px-3 text-ink last:pr-5 ${
          c.align === "right" ? "tabular text-right" : c.align === "center" ? "text-center" : ""}`}>
          {i === 0 ? (
            <span className="inline-flex items-center gap-1.5">
              {value}
              <span className="rounded border border-tint-violet-ink/25 bg-white px-1.5 py-px text-xs font-medium text-tint-violet-ink">Combined · {members.length}</span>
              {group.below_moq && <span className="rounded bg-age-yellow px-1.5 py-px text-xs font-medium text-age-yellow-ink">Below MOQ {formatQty(group.moq)}</span>}
            </span>
          ) : value}
        </td>
        );
      })}
    </tr>
  );
}

// Under an open combined order: its total against the MOQ and, for an admin once it reached the MOQ, adding later
// orders of the same PO + Part + Type by hand (not after its PO is generated). `span`: the Schedule's column count.
function CombinedActions({ group, rows, span, onChanged }: { group: ScheduleGroup; rows: Map<number, OrderRow>; span: number; onChanged?: () => void }) {
  const notify = useToast();
  const admin = can(useSession().user, "orders", "edit"); // Orders edit permission
  const [adding, setAdding] = useState(false);
  const [chosen, setChosen] = useState<number[]>([]);
  const [busy, setBusy] = useState(false);
  const candidates = group.candidate_ids.map((id) => rows.get(id)).filter((r): r is OrderRow => r !== undefined);

  async function add() {
    setBusy(true);
    try {
      await api.post(`/api/orders/${group.anchor_id}/merges`, { member_ids: chosen });
      notify(`${chosen.length} order${chosen.length === 1 ? "" : "s"} added to the combined order.`);
      setAdding(false);
      setChosen([]);
      onChanged?.();
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not add the orders.", "error");
    } finally {
      setBusy(false);
    }
  }

  return (
    <tr className="bg-tint-violet/25">
      <td colSpan={span} className="border-b border-tint-violet-ink/15 px-5 py-2.5 text-xs text-ink-muted shadow-[inset_3px_0_0_var(--color-tint-violet-ink)]">
        <div className="flex flex-wrap items-center gap-x-4 gap-y-2">
          <span>
            Total <span className="tabular font-semibold text-ink">{formatQty(group.total)}</span> · MOQ{" "}
            <span className="tabular font-semibold text-ink">{formatQty(group.moq)}</span>
            {group.placed && " · PO generated, the combined order can no longer change"}
          </span>
          {admin && candidates.length > 0 && !adding && (
            <Button size="sm" onClick={() => setAdding(true)}><PlusIcon size={14} className="text-ink-muted" />Add orders</Button>
          )}
        </div>
        {adding && (
          <div className="mt-2 max-w-xl rounded-md border border-line bg-white p-3">
            <p className="mb-2 font-semibold text-ink">Add later orders of this PO and part</p>
            <ul className="space-y-1.5">
              {candidates.map((c) => (
                <li key={c.id}>
                  <label className="flex cursor-pointer items-center gap-2 text-sm text-ink">
                    <input type="checkbox" checked={chosen.includes(c.id)} className="h-4 w-4 accent-[var(--color-accent)]"
                           onChange={() => setChosen((ids) => (ids.includes(c.id) ? ids.filter((id) => id !== c.id) : [...ids, c.id]))} />
                    PO Line {c.po_line_number} · ship {formatDate(c.ship_date)} · Quantity <span className="tabular font-semibold">{c.qty === null ? "—" : formatQty(c.qty)}</span>
                  </label>
                </li>
              ))}
            </ul>
            <div className="mt-3 flex justify-end gap-2">
              <Button size="sm" variant="ghost" onClick={() => { setAdding(false); setChosen([]); }} disabled={busy}>Cancel</Button>
              <Button size="sm" variant="primary" onClick={add} disabled={busy || chosen.length === 0}>{busy ? "Adding…" : `Add ${chosen.length || ""}`.trim()}</Button>
            </div>
          </div>
        )}
      </td>
    </tr>
  );
}

// MOQ column: ✓ when the Qty reaches the part's MOQ, ✗ when it is below ("—" without a Qty or an MOQ).
function MoqMark({ qty }: { qty: string | null }) {
  const moq = useContext(MoqContext);
  if (qty === null || moq === null) return <span className="text-neutral-300">—</span>;
  const reached = Number(qty) >= Number(moq);
  return (
    <span title={`${reached ? "Reached" : "Below"} the MOQ of ${formatQty(moq)}`} aria-label={reached ? "Reached MOQ" : "Below MOQ"}
          className={`text-base font-bold ${reached ? "text-inc" : "text-dec"}`}>
      {reached ? "✓" : "✗"}
    </span>
  );
}

// The columns of the Dispatches and deliveries tables (Columns chooses and orders them per user; the actions stay last).
const MOVE_COLUMNS: ColumnDef[] = [
  { key: "invoice_no", label: "Invoice No." },
  { key: "order_row", label: "Order row" },
  { key: "order_qty", label: "Order Quantity", align: "right" },
  { key: "qty", label: "Shipped / Delivered Quantity", align: "right" },
  { key: "balance_qty", label: "Balance Quantity", align: "right" },
  { key: "uploaded", label: "Uploaded" },
];

// Every dispatch (SASH India invoice) and outbound (SASH Inc invoice) of the order's rows, oldest first: "13 dispatched
// on EX/26-27/235 (29 Oct 2026)", the row it went to, its Order Qty, the file and who uploaded it when. The opened row's
// own moves are marked, with its Order / Shipped / Balance / Outbound Qty on top (from the Orders list). An admin can
// remove an invoice (from every order it went to; a SASH India invoice after the SASH Inc invoices that delivered it).
// The invoice number and Preview open the invoice in a window (PDF or Excel viewer); Columns / Arrange choose its columns.
export function InvoiceMoves({ row, moves, onChanged }: { row: OrderRow; moves: InvoiceAllocationInfo[]; onChanged?: () => void }) {
  const notify = useToast();
  const admin = useSession().user?.role === "admin";
  const [removing, setRemoving] = useState<InvoiceAllocationInfo | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const columns = useTableColumns("order_invoice_moves", MOVE_COLUMNS);
  if (moves.length === 0 && !row.shipped_qty) return null;

  const own = (m: InvoiceAllocationInfo) => (row.manual ? m.manual_order_id === row.id
    : m.manual_order_id === null && m.po_line_number === row.po_line_number && m.ship_date === row.ship_date && m.order_type === row.order_type);

  async function remove() {
    if (!removing) return;
    setBusy(true);
    setError(null);
    try {
      await api.delete(`/api/invoices/${removing.invoice_id}`);
      notify(`${removing.label} ${removing.invoice_number} removed.`);
      setRemoving(null);
      onChanged?.();
    } catch (err) {
      setError(err instanceof ApiError ? err.message : "Could not remove the invoice.");
    } finally {
      setBusy(false);
    }
  }

  // This row's journey: Order Qty → dispatched from India → delivered to Deere (the bar: delivered, then the rest dispatched).
  const order = Number(row.order_qty ?? row.qty ?? 0);
  const shipped = Number(row.shipped_qty ?? 0);
  const delivered = Number(row.outbound_qty ?? 0);
  const inTransit = Math.max(shipped - delivered, 0);
  const balance = Math.max(order - shipped, 0);
  const pct = (n: number) => (order > 0 ? Math.min((n / order) * 100, 100) : 0);
  const tiles: { label: string; value: number; tone: string; dot: string }[] = [
    { label: "Order Quantity", value: order, tone: "text-ink", dot: "bg-neutral-400" },
    { label: "Pending to dispatch", value: balance, tone: balance > 0 ? "text-amber-700" : "text-ink-faint", dot: "bg-neutral-300" },
    { label: "Dispatched", value: shipped, tone: "text-violet-700", dot: "bg-violet-500" },
    { label: "Delivered to Deere", value: delivered, tone: "text-green-700", dot: "bg-green-600" },
  ];
  const groups: { kind: "india" | "inc"; title: string; hint: string; Icon: typeof TruckIcon; tint: string }[] = [
    { kind: "india", title: "Dispatched from India", hint: "SASH India invoices", Icon: TruckIcon, tint: "bg-violet-50 text-violet-700 ring-violet-200" },
    { kind: "inc", title: "Delivered to Deere", hint: "SASH Inc invoices (outbound)", Icon: CheckIcon, tint: "bg-green-50 text-green-700 ring-green-200" },
  ];

  return (
    <section className="mt-4 overflow-hidden rounded-lg border border-line bg-white shadow-card">
      <div className="flex flex-wrap items-center justify-between gap-2 border-b border-neutral-100 px-5 py-3">
        <div>
          <h3 className="text-sm font-semibold text-ink">Dispatches and deliveries</h3>
          <p className="text-xs text-ink-muted">PO Line {row.po_line_number} · Ship {formatDate(row.ship_date)}</p>
        </div>
        <div className="flex flex-wrap items-center gap-2">
        {order > 0 && shipped > 0 && (
          <span className={`rounded-full px-2.5 py-1 text-xs font-semibold ring-1 ${delivered >= order ? "bg-green-50 text-green-700 ring-green-200"
            : shipped >= order ? "bg-violet-50 text-violet-700 ring-violet-200" : "bg-amber-50 text-amber-800 ring-amber-200"}`}>
            {delivered >= order ? "Delivered in full" : delivered > 0 ? `${Math.round(pct(delivered))}% delivered to Deere`
              : shipped >= order ? "Dispatched in full" : `${Math.round(pct(shipped))}% dispatched`}
          </span>
        )}
        {moves.length > 0 && <ColumnsMenu {...columns.menu} />}
        </div>
      </div>

      {/* This row at a glance: the four figures and one bar (delivered | dispatched, not delivered yet | still to dispatch). */}
      {(shipped > 0 || delivered > 0) && (
        <div className="space-y-3 border-b border-neutral-100 bg-neutral-50/60 px-5 py-4">
          <div className="grid grid-cols-2 gap-2 sm:grid-cols-4">
            {tiles.map((t) => (
              <div key={t.label} className="rounded-md bg-white px-3 py-2 ring-1 ring-line">
                <span className="flex items-center gap-1.5 text-xs text-ink-muted"><span className={`h-2 w-2 rounded-full ${t.dot}`} />{t.label}</span>
                <span className={`block text-lg font-semibold tabular ${t.tone}`}>{formatQty(String(t.value))}</span>
              </div>
            ))}
          </div>
          <div className="flex h-2.5 overflow-hidden rounded-full bg-neutral-200" role="img"
               aria-label={`${shipped} dispatched (${delivered} delivered to Deere), ${balance} still to dispatch of ${order}`}>
            <span className="bg-green-600" style={{ width: `${pct(delivered)}%` }} />
            <span className="bg-violet-500" style={{ width: `${pct(inTransit)}%` }} />
          </div>
        </div>
      )}

      {moves.length === 0 ? (
        <p className="px-5 py-4 text-sm text-ink-muted">No invoice of these orders is uploaded yet.</p>
      ) : groups.map((g) => {
        const list = moves.filter((m) => m.kind === g.kind);
        if (list.length === 0) return null;
        const total = list.filter(own).reduce((sum, m) => sum + Number(m.qty), 0);
        // Balance after each invoice line: the order row's Order Qty less all its Qty on this kind of invoice so far
        // (oldest first), so it counts down invoice by invoice.
        const sent = new Map<string, number>();
        const balanceAfter = new Map(list.map((m) => {
          const rowKey = `${m.manual_order_id ?? ""}|${m.po_line_number}|${m.ship_date}|${m.order_type}`;
          const upTo = (sent.get(rowKey) ?? 0) + Number(m.qty);
          sent.set(rowKey, upTo);
          return [m.id, m.order_qty ? Math.max(Number(m.order_qty) - upTo, 0) : null];
        }));
        return (
          <div key={g.kind} className="border-b border-neutral-100 last:border-b-0">
            <div className="flex items-center gap-2 px-5 pb-1.5 pt-3">
              <span className={`flex h-6 w-6 items-center justify-center rounded-full ring-1 ${g.tint}`}><g.Icon size={13} /></span>
              <span className="text-sm font-semibold text-ink">{g.title}</span>
              <span className="text-xs text-ink-muted">· {g.hint}</span>
              {total > 0 && <span className="ml-auto text-xs text-ink-muted">Current <span className="tabular font-semibold text-ink">{formatQty(String(total))}</span></span>}
            </div>
            <table className="w-full text-sm">
              <thead>
                <tr className="text-left text-2xs font-semibold uppercase tracking-wider text-ink-faint">
                  {columns.shown.map((c, i) => columns.head(c, (
                    <th key={c.key} className={`${i === 0 ? "px-5" : "px-3"} py-1.5 font-semibold ${c.align === "right" ? "text-right" : ""}`}>
                      {c.key === "qty" ? (g.kind === "india" ? "Shipped Quantity" : "Delivered Quantity") : c.label}
                    </th>
                  )))}
                  <th className="w-40 px-5 py-1.5" aria-label="Actions" />
                </tr>
              </thead>
              <tbody className="divide-y divide-neutral-100">
                {list.map((m) => {
                  const mine = own(m);
                  return (
                    <tr key={m.id} className={mine ? "bg-accent/5" : ""}>
                      {columns.shown.map((c, i) => {
                        const pad = i === 0 ? "px-5" : "px-3";
                        const balance = balanceAfter.get(m.id);
                        switch (c.key) {
                          case "invoice_no": return (
                            <td key={c.key} className={`${pad} py-2 align-top`}>
                              <span className="block font-semibold"><InvoiceNumberLink number={m.invoice_number} id={m.invoice_id} kind={m.kind} /></span>
                              <span className="block text-xs text-ink-muted">{formatDate(m.invoice_date)}</span>
                            </td>
                          );
                          case "order_row": return (
                            <td key={c.key} className={`${pad} py-2 align-top`}>
                              <span className="flex flex-wrap items-center gap-1.5 text-ink">
                                Line {m.po_line_number} · Ship {formatDate(m.ship_date)}
                                {mine && <span className="rounded border border-accent/30 bg-white px-1.5 py-px text-2xs font-semibold text-accent" title="The order you opened">Current</span>}
                              </span>
                            </td>
                          );
                          case "order_qty": return <td key={c.key} className={`${pad} py-2 text-right align-top tabular text-ink`}>{m.order_qty ? formatQty(m.order_qty) : "—"}</td>;
                          case "qty": return <td key={c.key} className={`${pad} py-2 text-right align-top tabular font-semibold text-ink`}>{formatQty(m.qty)}</td>;
                          case "balance_qty": return (
                            <td key={c.key} className={`${pad} py-2 text-right align-top tabular font-semibold ${(balance ?? 0) > 0 ? "text-amber-700" : "text-ink-faint"}`}>
                              {balance === null || balance === undefined ? "—" : formatQty(String(balance))}
                            </td>
                          );
                          default: return (
                            <td key={c.key} className={`${pad} py-2 align-top`}>
                              <span className="block text-ink">{m.uploaded_by ?? "—"}</span>
                              <span className="block text-xs text-ink-muted">{formatDateTime(m.uploaded_at)}</span>
                            </td>
                          );
                        }
                      })}
                      <td className="px-5 py-2 text-right align-top">
                        <span className="inline-flex items-center gap-1">
                          {/* Preview: the original invoice as uploaded, in the same window as its number (PDF or Excel viewer). */}
                          {m.has_file && (
                            <InvoiceNumberLink number={m.invoice_number} id={m.invoice_id} kind={m.kind}
                                               className="inline-flex items-center gap-1 rounded-md px-2 py-1 text-xs font-medium text-ink-muted ring-1 ring-line hover:bg-subtle hover:text-ink disabled:opacity-60">
                              <EyeIcon size={13} />Preview
                            </InvoiceNumberLink>
                          )}
                          {m.has_file && (
                            <a href={`/api/invoices/${m.invoice_id}/download`} download title={`Download ${m.filename}`}
                               className="inline-flex items-center rounded-md p-1.5 text-ink-muted hover:bg-subtle hover:text-ink">
                              <DownloadIcon size={14} />
                            </a>
                          )}
                          {admin && (
                            <button type="button" onClick={() => { setError(null); setRemoving(m); }} title="Remove this invoice"
                                    className="inline-flex items-center rounded-md p-1.5 text-ink-muted hover:bg-subtle hover:text-dec">
                              <TrashIcon size={14} />
                            </button>
                          )}
                        </span>
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        );
      })}
      {removing && (
        <ConfirmDialog title={`Remove ${removing.label} ${removing.invoice_number}?`} confirmLabel="Remove" busyLabel="Removing…" busy={busy} error={error}
                       onConfirm={remove} onCancel={() => setRemoving(null)}>
          Its Quantity is taken back from every order it went to ({removing.kind === "india" ? "no longer dispatched" : "no longer outbound"}). The invoice
          stays in the records as removed; upload it again if needed.
        </ConfirmDialog>
      )}
    </section>
  );
}

