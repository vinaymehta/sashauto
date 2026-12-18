"use client";

import { can } from "@/lib/permissions";
import { useState } from "react";
import { api, ApiError } from "@/lib/api";
import type { EmailDraft, OrderUnit, ProductVendor, VendorOrderInfo, VendorOrderPlacementInfo, VendorOrderState } from "@/lib/types";
import { formatDate, formatDateOnly, formatDateTime, formatQty, todayIst } from "@/lib/format";
import { AlertIcon, DownloadIcon, FileIcon, MailIcon, PrintIcon, RefreshIcon } from "../icons";
import { useSession } from "../session";
import { useApi } from "../use-api";
import { useToast } from "../toast";
import { RelatedLink } from "./related-popover";
import { Button } from "../ui/button";
import { Alert, Spinner } from "../ui/feedback";
import { PdfViewer } from "../ui/pdf-viewer";
import { DatePicker } from "../ui/date-picker";
import { formatAmount, formatPrice } from "../vendors/price-format";
import { ConfirmDialog } from "../ui/confirm-dialog";
import { printPdf } from "@/lib/print";
import { EmailViewer } from "./email-viewer";

const QTY = /^\d+(\.\d{1,3})?$/;
// A vendor's Vendor Ship Due Date defaults to the day the PO is generated (today, IST) plus the vendor's lead time
// (no lead time: today). It can be changed per vendor.
function defaultVendorShipDate(leadDays: number | null) {
  const [y, m, d] = todayIst().split("-").map(Number);
  return new Date(y!, m! - 1, d! + (leadDays ?? 0)).toLocaleDateString("en-CA");
}
// Which draft PDF of a vendor: the purchase order or the Intimation Letter.
type DraftKind = "po" | "letter";

// Quantities are compared in thousandths so decimal totals add up exactly (Qty has 3 decimals).
const milli = (value: string) => Math.round(Number(value) * 1000);
const fromMilli = (value: number) => formatQty(String(value / 1000));

// Vendor orders of one order row: the buyer (admin) selects vendors linked to the part and splits Qty among them;
// a PO can order all or part of the Qty still to order (below-MOQ allocations are only warned about), and the rest
// stays open for later POs. Generated POs (numbers like 5500936312/ZSCTCL/30-04-26) are shown, locked, each with
// its PDF and an "Order placed" tick (POs are not emailed).
// `manual`: the order is a manual order (same flow; its id is a manual order id).
// `onPlaced`: called after the PO is generated (e.g. to show the "PO generated" tag in the Orders list).
export function VendorOrderSection({ orderId, manual = false, onPlaced }: { orderId: number; manual?: boolean; onPlaced?: () => void }) {
  const path = `/api/orders/${orderId}/vendor_order${manual ? "?manual=1" : ""}`;
  const { data, error, loading, reload } = useApi<{ data: VendorOrderState }>(path);
  const state = data?.data;

  return (
    <>
      <section className="mt-4 overflow-hidden rounded-lg border border-line bg-white shadow-card">
        <header className="flex flex-wrap items-center justify-between gap-2 border-b border-neutral-100 px-5 py-3">
          <h3 className="text-xs font-semibold uppercase tracking-wider text-ink-muted">Vendor order</h3>
          {state && (
            <span className="flex flex-wrap items-center justify-end gap-x-3 gap-y-1">
            <span className="text-xs text-ink-muted">
              Quantity <span className="tabular font-semibold text-ink">{state.order.qty !== null ? formatQty(state.order.qty) : "—"}</span>
              {state.order.combined ? <> (combined from {state.order.combined} orders)</> : null}
              {Number(state.order.dispatched) > 0 && <>{" · "}Dispatched <span className="tabular font-semibold text-ink">{formatQty(state.order.dispatched)}</span>
                {" · "}To order <span className="tabular font-semibold text-ink">{formatQty(state.order.to_order)}</span></>}
              {state.placements.length > 0 && <>{" · "}Ordered <span className="tabular font-semibold text-ink">{formatQty(state.order.ordered)}</span>
                {" · "}Open <span className={`tabular font-semibold ${Number(state.order.remaining) > 0 ? "text-dec" : "text-inc"}`}>{formatQty(state.order.remaining)}</span></>}
              {" · "}MOQ <span className="tabular font-semibold text-ink">{state.moq !== null ? formatQty(state.moq) : "—"}</span>
            </span>
            {state.placements.length > 0 && (
              <RegeneratePo orders={state.placements.flatMap((pl) => pl.vendor_orders).filter((vo) => vo.source !== "file")} onChanged={() => { reload(); onPlaced?.(); }} />
            )}
            </span>
          )}
        </header>
        {error ? (
          <div className="p-4"><Alert title="Could not load the vendor order">{error.message}</Alert></div>
        ) : loading && !state ? (
          <div className="flex justify-center py-8"><Spinner /></div>
        ) : !state ? null : (
          <>
            {state.placements.map((p) => <PlacedOrders key={p.id} state={state} placement={p} onChanged={onPlaced} />)}
            {state.can_place ? (
              <AllocationForm key={state.order.remaining} state={state} path={path} onPlaced={() => { reload(); onPlaced?.(); }} />
            ) : state.placements.length === 0 ? (
              <p className="px-5 py-6 text-sm text-ink-muted">
                {state.order.qty === null || Number(state.order.qty) <= 0
                  ? "This order has no Quantity to place with vendors."
                  : Number(state.order.to_order) <= 0
                    ? "SASH India has already dispatched this order, so there is nothing to place with vendors."
                    : state.vendors.length === 0 ? "No vendor is linked to this part." : "No PO generated yet."}
              </p>
            ) : Number(state.order.remaining) <= 0 ? (
              <p className="border-t border-neutral-100 px-5 py-3 text-sm font-medium text-inc">Fully ordered.</p>
            ) : null}
          </>
        )}
      </section>
      {state && state.placements.some((pl) => pl.vendor_orders.some((vo) => vo.source !== "file")) && <EmailDrafts placements={state.placements} />}
    </>
  );
}

// ship_date: YYYY-MM-DD for this vendor's order; starts as the order's Ship Date and can be changed.
type Allocation = { qty: string; unit: OrderUnit; ship_date: string };

// One vendor line: its price and MOQ in the unit the allocation is entered in.
function unitInfo(v: ProductVendor, unit: OrderUnit, fallbackMoq: { sets: string | null; pcs: string | null }) {
  const pack = Math.max(v.pack_size ?? 1, 1);
  const price = formatAmount(unit === "pcs" ? v.price_amount : v.set_price_amount, v.price_currency);
  const moq = unit === "pcs" ? v.moq ?? fallbackMoq.pcs : v.moq_sets ?? fallbackMoq.sets;
  return { pack, price, moq };
}

function AllocationForm({ state, path, onPlaced }: { state: VendorOrderState; path: string; onPlaced: () => void }) {
  const notify = useToast();
  const [alloc, setAlloc] = useState<Record<number, Allocation>>({});
  const [showPartNumber, setShowPartNumber] = useState(true);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  if (state.vendors.length === 0) {
    return <p className="px-5 py-6 text-sm text-ink-muted">No vendor is linked to this part. Link one on the Vendors page to generate its PO.</p>;
  }

  const fallbackMoq = { sets: state.moq, pcs: state.moq_pcs };
  const orderQty = milli(state.order.remaining); // still to order, in sets
  const selected = state.vendors.filter((v) => alloc[v.vendor_id] !== undefined);
  const valid = (a: Allocation) => QTY.test(a.qty.trim()) && milli(a.qty) > 0;
  const datesSet = selected.every((v) => alloc[v.vendor_id]!.ship_date !== "");
  const invalid = selected.filter((v) => !valid(alloc[v.vendor_id]!));
  // Order Qty counts sets: an allocation in pieces counts as pieces ÷ that vendor's pack size.
  const inSets = (v: ProductVendor, a: Allocation) => (a.unit === "pcs" ? Math.round(milli(a.qty) / Math.max(v.pack_size ?? 1, 1)) : milli(a.qty));
  const total = selected.reduce((sum, v) => sum + (valid(alloc[v.vendor_id]!) ? inSets(v, alloc[v.vendor_id]!) : 0), 0);
  const remaining = orderQty - total;
  const belowMoq = selected.filter((v) => {
    const a = alloc[v.vendor_id]!;
    const { moq } = unitInfo(v, a.unit, fallbackMoq);
    return valid(a) && moq !== null && milli(a.qty) < milli(moq);
  });
  // A PO can order part of the Qty; the rest stays open for a later PO.
  const ready = selected.length > 0 && invalid.length === 0 && total > 0 && remaining >= 0 && datesSet;

  // Selecting a vendor starts it with the sets not yet allocated (editable, in sets).
  function toggle(vendorId: number) {
    setAlloc((current) => {
      const next = { ...current };
      if (next[vendorId] !== undefined) delete next[vendorId];
      else next[vendorId] = { qty: remaining > 0 ? String(remaining / 1000) : "", unit: "sets", ship_date: defaultVendorShipDate(state.vendors.find((v) => v.vendor_id === vendorId)?.lead_days ?? null) };
      return next;
    });
  }

  // Switching the unit converts the quantity, so the same amount stays allocated.
  function setUnit(v: ProductVendor, unit: OrderUnit) {
    setAlloc((current) => {
      const a = current[v.vendor_id]!;
      if (a.unit === unit) return current;
      const pack = Math.max(v.pack_size ?? 1, 1);
      const n = Number(a.qty);
      const qty = QTY.test(a.qty.trim()) ? String(unit === "pcs" ? +(n * pack).toFixed(3) : +(n / pack).toFixed(3)) : a.qty;
      return { ...current, [v.vendor_id]: { ...a, qty, unit } };
    });
  }

  const allocationsBody = () => selected.map((v) => ({
    vendor_id: v.vendor_id, qty: alloc[v.vendor_id]!.qty.trim(), unit: alloc[v.vendor_id]!.unit, ship_date: alloc[v.vendor_id]!.ship_date,
  }));

  async function place() {
    setBusy(true);
    setError(null);
    try {
      const res = await api.post<{ warnings: { message: string }[] }>(path, { allocations: allocationsBody(), show_part_number: showPartNumber });
      notify(`${selected.length} PO${selected.length === 1 ? "" : "s"} generated. The PDF${selected.length === 1 ? " is" : "s are"} saved.`);
      if (res.warnings.length) notify(`Below MOQ: ${res.warnings.map((w) => w.message).join(" ")}`, "error");
      onPlaced();
    } catch (err) {
      setError(err instanceof ApiError ? err.message : "Could not generate the PO.");
    } finally {
      setBusy(false);
    }
  }

  return (
    <div>
      <ul className="divide-y divide-neutral-100">
        {state.vendors.map((v) => {
          const a = alloc[v.vendor_id];
          const checked = a !== undefined;
          const unit = a?.unit ?? "sets";
          const { pack, price, moq } = unitInfo(v, unit, fallbackMoq);
          const bad = checked && !valid(a);
          return (
            <li key={v.vendor_id} className="grid grid-cols-[auto_minmax(0,1fr)_auto] items-center gap-x-3 gap-y-2 px-5 py-2.5 text-sm">
              <input type="checkbox" checked={checked} onChange={() => toggle(v.vendor_id)} aria-label={`Select ${v.vendor_name}`}
                     className="h-4 w-4 accent-[var(--color-accent)]" />
              <span className="min-w-0">
                <span className="block break-words"><RelatedLink kind="vendor" value={v.vendor_name} id={v.vendor_id} /></span>
                <span className="block text-xs text-ink-muted">
                  {price ? `${price} / ${unit === "pcs" ? "pc" : pack > 1 ? `set of ${pack}` : "pc"}` : formatPrice(v) ?? "No price"}
                  {moq !== null && ` · MOQ ${formatQty(moq)} ${unit === "pcs" || pack <= 1 ? "pcs" : "sets"}`}
                </span>
              </span>
              <span className="flex items-center gap-1.5">
                <input type="text" inputMode="decimal" value={a?.qty ?? ""} disabled={!checked} placeholder="Quantity" aria-label={`Quantity for ${v.vendor_name}`}
                       aria-invalid={bad || undefined}
                       onChange={(e) => setAlloc((current) => ({ ...current, [v.vendor_id]: { ...current[v.vendor_id]!, qty: e.target.value } }))}
                       className={`tabular h-8 w-24 rounded-md border bg-white px-2.5 text-right text-sm text-ink transition-colors focus:outline-none disabled:bg-neutral-50 disabled:text-ink-faint ${
                         bad ? "border-dec" : "border-neutral-300 hover:border-neutral-400 focus:border-neutral-500"}`} />
                {pack > 1 ? (
                  <select value={unit} disabled={!checked} aria-label={`Unit for ${v.vendor_name}`} onChange={(e) => setUnit(v, e.target.value as OrderUnit)}
                          className="h-8 rounded-md border border-neutral-300 bg-white px-1.5 text-sm text-ink disabled:bg-neutral-50 disabled:text-ink-faint">
                    <option value="sets">Sets</option>
                    <option value="pcs">Pcs</option>
                  </select>
                ) : <span className="w-[3.25rem] text-xs text-ink-muted">pcs</span>}
              </span>
              {checked && (
                <span className="col-start-2 col-end-4 flex flex-wrap items-center justify-end gap-2">
                  <span className="text-xs font-medium text-ink-muted">
                    Vendor Ship Due Date{v.lead_days !== null && <span className="font-normal"> (today + {v.lead_days} days lead time)</span>}
                  </span>
                  <DatePicker value={a.ship_date} invalid={!a.ship_date} aria-label={`Vendor Ship Due Date for ${v.vendor_name}`} className="w-44"
                              onChange={(day) => setAlloc((current) => ({ ...current, [v.vendor_id]: { ...current[v.vendor_id]!, ship_date: day } }))} />
                </span>
              )}
            </li>
          );
        })}
      </ul>

      <div className="space-y-2 border-t border-neutral-100 bg-neutral-50 px-5 py-3 text-sm">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <span className="text-ink-muted">
            Allocated <span className="tabular font-semibold text-ink">{fromMilli(total)}</span> of{" "}
            <span className="tabular font-semibold text-ink">{fromMilli(orderQty)}</span>{state.pack_size > 1 ? " sets" : ""}
            {state.placements.length > 0 && " still to order"}
            {state.pack_size > 1 && <span className="ml-1 text-xs">({fromMilli(orderQty * state.pack_size)} pcs)</span>}
          </span>
          <span className={`tabular text-xs font-semibold ${remaining === 0 ? "text-inc" : remaining > 0 ? "text-age-yellow-ink" : "text-dec"}`}>
            {remaining === 0 ? "Fully allocated" : remaining > 0 ? `${fromMilli(remaining)} stays open for a later PO` : `${fromMilli(-remaining)} over the Quantity to order`}
          </span>
        </div>
        {belowMoq.length > 0 && (
          <p className="flex items-start gap-2 rounded-md bg-age-yellow px-3 py-2 text-xs text-age-yellow-ink">
            <AlertIcon size={14} className="mt-px shrink-0" />
            <span>
              Below the MOQ: {belowMoq.map((v) => {
                const { moq } = unitInfo(v, alloc[v.vendor_id]!.unit, fallbackMoq);
                const u = alloc[v.vendor_id]!.unit === "pcs" || (v.pack_size ?? 1) <= 1 ? "pcs" : "sets";
                return `${v.vendor_name} (${formatQty(alloc[v.vendor_id]!.qty)} of ${formatQty(moq!)} ${u})`;
              }).join(", ")}. This is only a warning: it does not stop the PO.
            </span>
          </p>
        )}
        {invalid.length > 0 && <p className="text-xs text-dec">Enter a quantity greater than 0 (up to 3 decimals) for each selected vendor.</p>}
        {!datesSet && <p className="text-xs text-dec">Choose a Vendor Ship Due Date for each selected vendor.</p>}
        {error && <Alert>{error}</Alert>}
        {/* Whether the JX / Deere Part No. is printed on the generated PO (default shown); saved so Regenerate keeps it. */}
        <label className="flex items-center gap-2 pt-1 text-xs font-medium text-ink-muted">
          <input type="checkbox" checked={showPartNumber} onChange={(e) => setShowPartNumber(e.target.checked)}
                 className="h-4 w-4 accent-[var(--color-accent)]" />
          Show JX Part Number on the PO
        </label>
        {/* The button stays on the right: beside the note when there is room, right-aligned under it otherwise. */}
        <div className="flex flex-col gap-3 pt-1 sm:flex-row sm:items-center">
          <span className="min-w-0 flex-1 text-xs text-ink-muted">
            Vendor Ship Due Date: today plus the vendor&apos;s lead time, unless changed; it is printed on the PO. Generating saves each vendor&apos;s
            PO (PDF), with an Intimation Letter for vendors at the 0.1% GST rate, and locks the allocation; the email draft is made from them when you open it.
          </span>
          <span className="shrink-0 self-end sm:self-center">
            <Button variant="primary" size="sm" disabled={!ready || busy} onClick={place}>
              {busy ? "Generating…" : "Generate PO"}
            </Button>
          </span>
        </div>
      </div>

    </div>
  );
}

// One generated PO (placement): its vendor orders, each with the PO and Intimation Letter PDFs and the "Order placed"
// tick.
function PlacedOrders({ state, placement, onChanged }: { state: VendorOrderState; placement: VendorOrderPlacementInfo; onChanged?: () => void }) {
  const warnings = state.warnings.filter((w) => placement.vendor_orders.some((vo) => vo.id === w.vendor_order_id));
  const [viewing, setViewing] = useState<{ id: number; number: string; kind: DraftKind } | null>(null);
  const fileButton = "inline-flex h-8 items-center gap-1.5 rounded-md border border-neutral-300 bg-white px-2.5 text-xs font-medium text-ink hover:border-neutral-400 hover:bg-subtle";

  return (
    <div>
      <ul className="divide-y divide-neutral-100">
        {placement.vendor_orders.map((vo) => (
          <li key={vo.id} className="grid grid-cols-[1fr_auto] items-center gap-x-3 gap-y-2 px-5 py-3 text-sm">
            <span className="min-w-0">
              <span className="block font-semibold text-ink">{vo.number}</span>
              <span className="block truncate text-xs text-ink-muted">
                {vo.vendor_name}{vo.ship_date ? ` · ship due ${formatDate(vo.ship_date)}` : ""}
              </span>
            </span>
            <span className="tabular font-semibold text-ink">{formatQty(vo.qty)} {vo.unit === "pcs" || state.pack_size <= 1 ? "pcs" : "sets"}</span>
            {/* The saved PO and (a vendor at the 0.1% GST rate) Intimation Letter, each in its own card, and the admin's "Order placed" tick once they
                were sent to the vendor (the emails are in the Email draft section below). */}
            {vo.source === "file" ? (
              // Recorded from an uploaded vendor PO list: the vendor's own PO, no PDF here.
              <span className="col-span-2 text-xs text-ink-muted">From an uploaded vendor PO list (Purchase orders); no PDF in the app.</span>
            ) : <span className="col-span-2 grid gap-3 sm:grid-cols-2">
              <DocCard title="Purchase Order">
                <button type="button" onClick={() => setViewing({ id: vo.id, number: vo.number, kind: "po" })} className={fileButton}>
                  <FileIcon size={13} className="text-ink-muted" />View
                </button>
                <a href={`/api/vendor_orders/${vo.id}/pdf?download=1`} className={fileButton}>
                  <DownloadIcon size={13} className="text-ink-muted" />Download
                </a>
                <button type="button" onClick={() => printPdf(`/api/vendor_orders/${vo.id}/pdf`)} className={fileButton} title="Print the purchase order">
                  <PrintIcon size={13} className="text-ink-muted" />Print
                </button>
              </DocCard>
              {vo.intimation_letter && <DocCard title="Intimation Letter">
                <button type="button" onClick={() => setViewing({ id: vo.id, number: vo.number, kind: "letter" })} className={fileButton}>
                  <FileIcon size={13} className="text-ink-muted" />View
                </button>
                <a href={`/api/vendor_orders/${vo.id}/letter?download=1`} className={fileButton}>
                  <DownloadIcon size={13} className="text-ink-muted" />Download
                </a>
                <button type="button" onClick={() => printPdf(`/api/vendor_orders/${vo.id}/letter`)} className={fileButton} title="Print the Intimation Letter">
                  <PrintIcon size={13} className="text-ink-muted" />Print
                </button>
              </DocCard>}
            </span>}
            <span className="col-span-2 flex justify-end"><OrderPlacedTick order={vo} onChanged={onChanged} /></span>
          </li>
        ))}
      </ul>
      {warnings.length > 0 && (
        <p className="mx-5 mb-3 flex items-start gap-2 rounded-md bg-age-yellow px-3 py-2 text-xs text-age-yellow-ink">
          <AlertIcon size={14} className="mt-px shrink-0" />
          <span>Below the MOQ: {warnings.map((w) => w.message).join(" ")}</span>
        </p>
      )}
      {viewing && (
        <PdfViewer url={`/api/vendor_orders/${viewing.id}/${viewing.kind === "letter" ? "letter" : "pdf"}`}
                   downloadUrl={`/api/vendor_orders/${viewing.id}/${viewing.kind === "letter" ? "letter" : "pdf"}?download=1`}
                   title={`${viewing.kind === "letter" ? "Intimation Letter" : "Purchase order"} ${viewing.number}`} onClose={() => setViewing(null)} />
      )}
      <div className="flex flex-wrap items-center justify-between gap-2 border-b border-neutral-100 bg-neutral-50 px-5 py-2.5">
        <p className="text-xs text-ink-muted">
          PO generated{placement.placed_by ? ` by ${placement.placed_by}` : ""} on {formatDateTime(placement.placed_at)} · ordered{" "}
          <span className="tabular font-semibold text-ink">{formatQty(placement.ordered_qty)}</span> of {formatQty(placement.order_qty)} · locked, cannot be edited
        </p>
        <DeletePo placement={placement} onChanged={onChanged} />
      </div>
    </div>
  );
}

// Delete PO (Orders edit permission), in the placement footer: removes the placement, its vendor orders and their saved PDFs, and
// frees the quantity to re-order. Hidden once any goods have been received against the PO (the backend refuses it too).
function DeletePo({ placement, onChanged }: { placement: VendorOrderPlacementInfo; onChanged?: () => void }) {
  const user = useSession().user;
  const admin = can(user, "orders", "edit"); // Orders edit permission (as for generating POs); the backend enforces it too
  const notify = useToast();
  const [confirming, setConfirming] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const received = placement.vendor_orders.some((vo) => vo.goods_received_at != null || Number(vo.received_qty ?? 0) > 0);
  if (!admin || received) return null;
  const number = placement.vendor_orders[0]?.number ?? placement.po_number;

  async function remove() {
    setBusy(true);
    setError(null);
    try {
      await api.delete(`/api/vendor_order_placements/${placement.id}`);
      notify(`PO ${number} deleted. The quantity is free to re-order.`);
      setConfirming(false);
      onChanged?.();
    } catch (err) {
      setError(err instanceof ApiError ? err.message : "Could not delete the PO.");
    } finally {
      setBusy(false);
    }
  }

  return (
    <>
      <button type="button" onClick={() => { setError(null); setConfirming(true); }}
              className="text-xs font-medium text-dec hover:underline">
        Delete PO
      </button>
      {confirming && (
        <ConfirmDialog title={`Delete PO ${number}?`} confirmLabel="Delete PO" busyLabel="Deleting…" busy={busy} error={error}
                       onConfirm={remove} onCancel={() => setConfirming(false)}>
          This removes the PO PDF{placement.vendor_orders.length > 1 ? "s" : ""} and frees the quantity to re-order. This cannot be undone.
        </ConfirmDialog>
      )}
    </>
  );
}

// Below the Vendor order section: the email to send each vendor with its generated PO (the app never sends it). One
// row per vendor PO; Preview opens the email in a window (EmailViewer) with Copy.
function EmailDrafts({ placements }: { placements: VendorOrderPlacementInfo[] }) {
  const [open, setOpen] = useState<VendorOrderInfo | null>(null);
  const { data, error } = useApi<{ data: EmailDraft }>(open ? `/api/vendor_orders/${open.id}/email` : null);
  const fileButton = "inline-flex h-8 shrink-0 items-center gap-1.5 rounded-md border border-neutral-300 bg-white px-2.5 text-xs font-medium text-ink hover:border-neutral-400 hover:bg-subtle";

  return (
    <section className="mt-4 overflow-hidden rounded-lg border border-line bg-white shadow-card">
      <header className="border-b border-neutral-100 px-5 py-3">
        <h3 className="text-xs font-semibold uppercase tracking-wider text-ink-muted">Email draft</h3>
      </header>
      <ul className="divide-y divide-neutral-100">
        {placements.flatMap((p) => p.vendor_orders).filter((vo) => vo.source !== "file").map((vo) => (
          <li key={vo.id} className="flex items-center gap-3 px-5 py-3 text-sm">
            <MailIcon size={15} className="shrink-0 text-tint-violet-ink" />
            <span className="min-w-0 flex-1">
              <span className="block truncate"><RelatedLink kind="vendor" value={vo.vendor_name} id={vo.vendor_id ?? undefined} /></span>
              <span className="block truncate text-xs text-ink-muted">PO {vo.number}</span>
            </span>
            <button type="button" onClick={() => setOpen(vo)} className={fileButton}>
              <MailIcon size={13} className="text-ink-muted" />Preview
            </button>
          </li>
        ))}
      </ul>
      {open && (
        <EmailViewer title={`Email to ${open.vendor_name} · PO ${open.number}`} onClose={() => setOpen(null)}
                     draft={data?.data ?? null} error={error?.message} />
      )}
    </section>
  );
}

// Regenerate PO (Orders edit permission), in the Vendor order header: rebuilds the saved PO of every vendor order of this
// order, and the Intimation Letter for a vendor at the 0.1% GST rate, from the current vendor, part and company details
// (e.g. after correcting a vendor's address or GST rate). PO numbers, dates, quantities, prices and Vendor Ship Due
// Dates stay as placed.
function RegeneratePo({ orders, onChanged }: { orders: VendorOrderInfo[]; onChanged?: () => void }) {
  const admin = can(useSession().user, "orders", "edit");
  const notify = useToast();
  const [confirming, setConfirming] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  if (!admin || orders.length === 0) return null;
  const many = orders.length > 1;

  async function regenerate() {
    setBusy(true);
    setError(null);
    try {
      for (const order of orders) await api.post(`/api/vendor_orders/${order.id}/regenerate`, {});
      notify(many ? `${orders.length} POs regenerated.` : `PO ${orders[0]!.number} regenerated.`);
      setConfirming(false);
      onChanged?.();
    } catch (err) {
      setError(err instanceof ApiError ? err.message : "Could not regenerate the PO.");
    } finally {
      setBusy(false);
    }
  }

  return (
    <>
      <button type="button" onClick={() => { setError(null); setConfirming(true); }} aria-label="Regenerate PO" title="Regenerate PO"
              className="inline-flex h-7 w-7 items-center justify-center rounded-md text-ink-muted transition-colors hover:bg-neutral-100 hover:text-ink">
        <RefreshIcon size={15} />
      </button>
      {confirming && (
        <ConfirmDialog title={many ? `Regenerate the ${orders.length} POs of this order?` : `Regenerate PO ${orders[0]!.number}?`}
                       confirmLabel="Regenerate" busyLabel="Regenerating…" tone="primary" busy={busy} error={error}
                       onConfirm={regenerate} onCancel={() => setConfirming(false)}>
          The PO PDF{many ? "s are" : " is"} made again from the current vendor, part and company details, with the Intimation Letter only
          for a vendor at the 0.1% GST rate. PO number{many ? "s" : ""}, date, quantity, price and Vendor Ship Due Date stay the same.
        </ConfirmDialog>
      )}
    </>
  );
}

// "Order placed" tick of one generated PO: an admin ticks it once the PO was sent to the vendor (and can untick it).
// Removing the tick asks first. `onChanged`: after a change (the Orders list shows "Order placed" once every PO is ticked).
function OrderPlacedTick({ order, onChanged }: { order: VendorOrderInfo; onChanged?: () => void }) {
  const notify = useToast();
  const admin = can(useSession().user, "orders", "edit"); // Orders edit permission
  const [current, setCurrent] = useState(order);
  const [saving, setSaving] = useState(false);
  const [confirming, setConfirming] = useState(false);
  const placed = current.order_placed_at !== null;

  async function save(value: boolean) {
    setSaving(true);
    try {
      const res = await api.patch<{ data: VendorOrderInfo }>(`/api/vendor_orders/${order.id}`, { order_placed: value });
      setCurrent(res.data);
      notify(value ? `${order.number} marked as order placed.` : `${order.number}: "Order placed" removed.`);
      setConfirming(false);
      onChanged?.();
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not save.", "error");
    } finally {
      setSaving(false);
    }
  }
  const toggle = () => (placed ? setConfirming(true) : save(true));

  // The confirmation sits outside the label, so clicks in it never toggle the checkbox.
  return (
    <>
      <label className={`ml-auto inline-flex h-8 items-center gap-2 rounded-md px-2.5 text-xs font-medium ${
        placed ? "bg-age-green text-age-green-ink" : "text-ink-muted"} ${admin ? "cursor-pointer" : ""}`}
             title={placed ? `Ticked${current.order_placed_by ? ` by ${current.order_placed_by}` : ""} on ${formatDateTime(current.order_placed_at!)}` : undefined}>
        <input type="checkbox" checked={placed} disabled={!admin || saving} onChange={toggle}
               className="h-4 w-4 accent-[var(--color-accent)]" />
        Order placed
        {placed && <span className="font-normal">· {formatDateOnly(current.order_placed_at)}</span>}
      </label>
      {confirming && (
        <ConfirmDialog title={`Remove "Order placed" from ${order.number}?`} confirmLabel="Remove" busyLabel="Removing…" busy={saving}
                       onConfirm={() => save(false)} onCancel={() => setConfirming(false)}>
          Are you sure you want to remove it? The PO will show as not yet sent to {order.vendor_name}, and the order goes back to
          &quot;PO generated&quot;.
        </ConfirmDialog>
      )}
    </>
  );
}

// One document of a vendor order (the purchase order or the Intimation Letter) with its buttons.
function DocCard({ title, children }: { title: string; children: React.ReactNode }) {
  return (
    <span className="flex flex-col gap-5 rounded-lg border border-line bg-white px-3 py-2.5 shadow-card">
      <span className="flex items-center gap-1.5 border-b border-neutral-100 pb-3 text-sm font-semibold text-ink"><FileIcon size={14} className="text-tint-violet-ink" />{title}</span>
      <span className="flex flex-wrap items-center gap-2">{children}</span>
    </span>
  );
}
