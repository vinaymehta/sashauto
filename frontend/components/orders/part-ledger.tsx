"use client";

import { useState } from "react";
import type { PartLedger, PartLedgerRow } from "@/lib/types";
import { formatDate, formatQty } from "@/lib/format";
import { useApi } from "../use-api";
import { ChevronDownIcon } from "../icons";
import { Alert } from "../ui/feedback";
import { Skeleton } from "../ui/skeleton";

const dash = <span className="text-ink-faint">—</span>;
const signed = (v: string) => (Number(v) > 0 ? `+${formatQty(v)}` : formatQty(v));
const rowsText = (rows: number[]) => (rows.length ? rows.join(", ") : "not listed");

// Product summary → Info (closed by default): how the part's Total ordered was built. Each Qty Deere added to or
// removed from a PO line, file by file, what was dispatched against it (first in, first out) and the balance, with a
// Total checked against the Product summary. Loaded the first time it is opened. `uploadId`: an earlier version shown
// (Deere's files up to it).
export function PartLedgerSection({ part, uploadId }: { part: string; uploadId?: number }) {
  const [open, setOpen] = useState(false);
  const [opened, setOpened] = useState(false);

  return (
    <div className="border-t border-neutral-100 pt-2">
      <button type="button" aria-expanded={open}
              onClick={() => { setOpen((o) => !o); setOpened(true); }}
              className="inline-flex items-center gap-1 text-xs font-medium text-violet-700 hover:text-violet-900">
        <ChevronDownIcon size={14} className={`transition-transform ${open ? "rotate-180" : ""}`} />
        Info · Qty added and removed by Deere
      </button>
      {opened && <div className={open ? "mt-3" : "hidden"}><LedgerTable part={part} uploadId={uploadId} /></div>}
    </div>
  );
}

function LedgerTable({ part, uploadId }: { part: string; uploadId?: number }) {
  const { data, error, loading } = useApi<{ data: PartLedger }>("/api/orders/part_ledger", { part, upload_id: uploadId });
  if (error) return <Alert title="Could not load the Qty history">{error.message}</Alert>;
  if (loading || !data) return <Skeleton className="h-40 w-full" />;
  const l = data.data;
  if (l.rows.length === 0) return <p className="text-sm text-ink-muted">No Firm or Order Qty of this part in Deere&apos;s files.</p>;
  const t = l.total;
  const th = "px-3 py-2 font-semibold whitespace-nowrap";
  const totalTip = t.charge
    ? "A charge (freight), not pieces: the Product summary has no Qty to check against."
    : t.matches
    ? "Qty and Shipped match the Product summary's Total ordered and Dispatched."
    : `Product summary: Total ordered ${formatQty(t.ordered)}, Dispatched ${formatQty(t.dispatched)}. ` +
      `Differences: Qty ${formatQty(String(Number(t.qty) - Number(t.ordered)))}, Shipped ${formatQty(String(Number(t.shipped) - Number(t.dispatched)))}.`;

  return (
    <div className="space-y-2">
      <div className="overflow-x-auto rounded-md ring-1 ring-line">
        <table className="w-full text-sm">
          <thead className="bg-neutral-50">
            <tr className="text-left text-2xs uppercase tracking-wider text-ink-faint">
              {l.multiple_businesses && <th className={th}>Business</th>}
              <th className={th}>PO · Line</th>
              <th className={th}>Ship date</th>
              <th className={th}>Firm date</th>
              <th className={`${th} text-right`}>Price</th>
              <th className={`${th} text-right`}>Qty</th>
              <th className={`${th} text-right`}>Shipped</th>
              <th className={`${th} text-right`}>Balance</th>
              <th className={th}>Invoice (qty)</th>
              <th className={`${th} text-center`}>Check</th>
              <th className={th}>Deere file</th>
              <th className={th}>Row</th>
            </tr>
          </thead>
          <tbody className="divide-y divide-neutral-100">
            {l.rows.map((r, i) => <LedgerRow key={i} r={r} business={l.multiple_businesses} />)}
            <tr className="bg-neutral-50 font-semibold">
              <td className="px-3 py-2 text-ink" colSpan={l.multiple_businesses ? 5 : 4}>
                Total{Number(t.removed) > 0 && <span className="ml-2 text-xs font-normal text-red-700">({formatQty(t.removed)} removed by Deere)</span>}
              </td>
              <td className="px-3 py-2 text-right tabular text-ink">{formatQty(t.qty)}</td>
              <td className="px-3 py-2 text-right tabular text-violet-700">{formatQty(t.shipped)}</td>
              <td className={`px-3 py-2 text-right tabular ${Number(t.balance) > 0 ? "text-amber-700" : "text-ink"}`}>{formatQty(t.balance)}</td>
              <td className="px-3 py-2" />
              <td className="px-3 py-2 text-center" title={totalTip}>{t.charge ? dash : t.matches ? "✅" : "❌"}</td>
              <td className="whitespace-nowrap px-3 py-2 text-ink">
                {l.latest_files.map((f) => (
                  <span key={f.business} className="block" title={`Open in Deere's latest file: ${formatQty(f.open)}`}>
                    {l.multiple_businesses && `${f.business.toUpperCase()} `}{formatDate(f.file_date)}
                  </span>
                ))}
              </td>
              <td className="px-3 py-2 tabular text-ink">
                {l.latest_files.map((f) => <span key={f.business} className="block">{rowsText(f.rows)}</span>)}
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      <p className="text-xs text-ink-muted">
        Each PO line compared file by file: a rise in Deere&apos;s Qty is added; a drop is goods received when Deere&apos;s receipts
        or SASH Inc invoices explain it, else removed by Deere (❌). Dispatches go to the oldest added Qty first.
        Total ✅ = Qty and Shipped match Total ordered and Dispatched above.
      </p>
    </div>
  );
}

function LedgerRow({ r, business }: { r: PartLedgerRow; business: boolean }) {
  const removed = r.kind === "removed";
  return (
    <tr className={removed ? "bg-red-50/60 text-red-800" : "hover:bg-neutral-50"}>
      {business && <td className="px-3 py-2 text-ink-muted">{r.business.toUpperCase()}</td>}
      <td className="whitespace-nowrap px-3 py-2 text-ink-muted">{r.po_number}{r.po_line_number ? ` · ${r.po_line_number}` : ""}</td>
      <td className="whitespace-nowrap px-3 py-2">{formatDate(r.ship_date)}</td>
      <td className="whitespace-nowrap px-3 py-2">{formatDate(r.firm_date)}</td>
      <td className="px-3 py-2 text-right tabular">{r.price ? Number(r.price).toLocaleString("en-US", { maximumFractionDigits: 4 }) : dash}</td>
      <td className={`px-3 py-2 text-right tabular font-semibold ${removed ? "" : "text-ink"}`}>{signed(r.qty)}</td>
      <td className="px-3 py-2 text-right tabular text-violet-700">{formatQty(r.shipped)}</td>
      <td className="px-3 py-2 text-right tabular">{formatQty(r.balance)}</td>
      <td className="px-3 py-2 text-ink-muted">
        {r.invoices.length ? r.invoices.map((i) => `${i.invoice} (${formatQty(i.qty)})`).join(", ") : dash}
      </td>
      <td className="px-3 py-2 text-center" title={removed ? `Deere lowered the Qty by ${formatQty(r.qty.replace("-", ""))} with no delivery to explain it.` : "Qty added by Deere."}>
        {removed ? "❌" : "✅"}
      </td>
      <td className="whitespace-nowrap px-3 py-2 text-ink-muted">{r.manual ? "Manual order" : formatDate(r.file_date)}</td>
      <td className="px-3 py-2 tabular text-ink-muted">{r.manual ? dash : rowsText(r.file_rows)}</td>
    </tr>
  );
}
