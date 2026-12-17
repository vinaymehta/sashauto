"use client";

import { useState } from "react";
import type { PartLedger, PartLedgerHistory, PartLedgerInvoice, PartLedgerRow } from "@/lib/types";
import { formatDate, formatQty } from "@/lib/format";
import { useApi } from "../use-api";
import { ChevronDownIcon, EyeIcon } from "../icons";
import { ExcelViewer } from "../ui/excel-viewer";
import { PdfViewer } from "../ui/pdf-viewer";
import { Alert } from "../ui/feedback";
import { Skeleton } from "../ui/skeleton";

const dash = <span className="text-ink-faint">—</span>;
const signed = (v: string) => (Number(v) > 0 ? `+${formatQty(v)}` : formatQty(v));

type ViewedFile = { uploadId: number; name: string; rows: number[] };
type Invoice = PartLedgerInvoice;

// India / Inc tag of an invoice: SASH India (sent from India) or SASH Inc (invoiced to Deere).
function KindTag({ kind }: { kind: Invoice["kind"] }) {
  return kind === "inc"
    ? <span title="SASH Inc invoice: invoiced to Deere" className="mr-1 rounded bg-sky-100 px-1 text-2xs font-semibold text-sky-800">Inc</span>
    : <span title="SASH India invoice: sent from India" className="mr-1 rounded bg-amber-100 px-1 text-2xs font-semibold text-amber-800">India</span>;
}

// An invoice with its India / Inc tag and Qty; one uploaded with its file opens in the PDF window (a file that is not a
// PDF downloads), one from the dispatched orders list opens that list at its rows.
function InvoiceLink({ i, onOpen }: { i: Invoice; onOpen: (i: Invoice) => void }) {
  const text = `${i.invoice} (${formatQty(i.qty)})`;
  const link = "font-medium text-violet-700 hover:text-violet-900 hover:underline";
  const body = i.file_id === null && i.from_list
    ? <button type="button" onClick={() => onOpen(i)} title="Open the dispatched orders list at this invoice (made from the app's data)" className={link}>{text}</button>
    : i.file_id === null
    ? <span title="This invoice's file is not uploaded in the app.">{text}</span>
    : !/\.pdf$/i.test(i.file_name ?? "")
    ? <a href={`/api/invoices/${i.file_id}/download`} download title={`Download ${i.file_name}`} className={link}>{text}</a>
    : <button type="button" onClick={() => onOpen(i)} title={`Open ${i.file_name}`} className={link}>{text}</button>;
  return <span className="whitespace-nowrap"><KindTag kind={i.kind} />{body}</span>;
}

// View: the Deere file's original sheet, opened at these rows (in yellow).
function ViewButton({ name, uploadId, rows, onView }: { name: string | null; uploadId: number | null; rows: number[]; onView: (file: ViewedFile) => void }) {
  if (!name || uploadId === null) return null;
  return (
    <button type="button" onClick={() => onView({ uploadId, name, rows })} title={`Open ${name} at this row`}
            className="flex items-center gap-1 text-xs font-medium text-violet-700 hover:text-violet-900 hover:underline">
      <EyeIcon size={13} className="shrink-0" />View
    </button>
  );
}
const datesText = (dates: string[]) => dates.map(formatDate).join(", ");

// Product summary → Info (closed by default): how the part's Total ordered was built. Each change Deere made to a PO
// line's Qty, file by file and ship date by ship date (added, moved to another ship date, received by Deere, removed by
// Deere), what was dispatched against it (first in, first out) and the balance, with a Total checked against the
// Product summary. Loaded the first time it is opened. `uploadId`: an earlier version shown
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
        Info · Qty added, received and removed by Deere
      </button>
      {opened && <div className={open ? "mt-3" : "hidden"}><LedgerTable part={part} uploadId={uploadId} /></div>}
    </div>
  );
}

function LedgerTable({ part, uploadId }: { part: string; uploadId?: number }) {
  const { data, error, loading } = useApi<{ data: PartLedger }>("/api/orders/part_ledger", { part, upload_id: uploadId });
  const [viewing, setViewing] = useState<ViewedFile | null>(null);
  const [invoice, setInvoice] = useState<Invoice | null>(null);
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
      <HistorySummary h={l.history} onInvoice={setInvoice} />
      <div className="overflow-x-auto rounded-md ring-1 ring-line">
        <table className="w-full text-sm">
          <thead className="bg-neutral-50">
            <tr className="text-left text-2xs uppercase tracking-wider text-ink-faint">
              {l.multiple_businesses && <th className={th}>Business</th>}
              <th className={th}>Ship date</th>
              <th className={th}>Firm date</th>
              <th className={`${th} text-right`}>Qty</th>
              <th className={`${th} text-right`}>Shipped</th>
              <th className={`${th} text-right`}>Balance</th>
              <th className={th}>Invoice (qty)</th>
              <th className={`${th} text-center`}>Check</th>
              <th className={th}>Date</th>
            </tr>
          </thead>
          <tbody className="divide-y divide-neutral-100">
            {l.rows.map((r, i) => <LedgerRow key={i} r={r} business={l.multiple_businesses} onView={setViewing} onInvoice={setInvoice} />)}
            <tr className="bg-neutral-50 font-semibold">
              <td className="px-3 py-2 text-ink" colSpan={l.multiple_businesses ? 3 : 2}>
                Total
                {Number(t.removed) > 0 && <span className="ml-2 text-xs font-normal text-red-700">({formatQty(t.removed)} removed by Deere)</span>}
                {Number(t.received) > 0 && <span className="ml-2 text-xs font-normal text-emerald-700">(incl. {formatQty(t.received)} received by Deere)</span>}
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
                    <ViewButton name={f.file_name} uploadId={f.file_upload_id} rows={f.rows} onView={setViewing} />
                  </span>
                ))}
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      <p className="text-xs text-ink-muted">
        Each PO line compared file by file, one line per ship date: a rise in Deere&apos;s Qty is added (✅); a drop is
        received by Deere (📦) when Deere&apos;s receipts or SASH Inc invoices explain it, moved (↔) when another ship date
        rose in the same file, else removed by Deere (❌). Dispatches go to the oldest added Qty first. Total Qty = added
        − moved − removed (it includes the Qty Deere received); ✅ = Qty and Shipped match Total ordered and Dispatched above.
      </p>
      {viewing && <ExcelViewer uploadId={viewing.uploadId} title={viewing.name} highlight={viewing.rows} onClose={() => setViewing(null)} />}
      {invoice?.file_id == null && invoice?.from_list && (
        <ExcelViewer url={`/api/order_deliveries/dispatch_sheet?${new URLSearchParams({ invoice: invoice.invoice, part })}`}
                     title={`${invoice.invoice} · Dispatched orders list (made from the app's data)`} onClose={() => setInvoice(null)} />
      )}
      {invoice?.file_id != null && (
        <PdfViewer url={`/api/invoices/${invoice.file_id}/download?inline=1`} downloadUrl={`/api/invoices/${invoice.file_id}/download`}
                   title={`${invoice.invoice} · ${invoice.file_name}`} onClose={() => setInvoice(null)} />
      )}
    </div>
  );
}

const KIND = {
  added: { icon: "✅", row: "hover:bg-neutral-50", tip: "Qty added by Deere." },
  moved: { icon: "↔", row: "bg-neutral-50/70 text-ink-muted", tip: "Moved by Deere to another ship date of the line: still ordered." },
  received: { icon: "📦", row: "bg-emerald-50/60 text-emerald-900", tip: "Received by Deere: delivered, still counted as ordered." },
  removed: { icon: "❌", row: "bg-red-50/60 text-red-800", tip: "" },
} as const;

function LedgerRow({ r, business, onView, onInvoice }: { r: PartLedgerRow; business: boolean; onView: (file: ViewedFile) => void; onInvoice: (i: Invoice) => void }) {
  const kind = KIND[r.kind];
  const added = r.kind === "added";
  const tip = r.kind === "removed" ? `Deere lowered the Qty by ${formatQty(r.qty.replace("-", ""))} with no delivery to explain it.` : kind.tip;
  return (
    <tr className={kind.row}>
      {business && <td className="px-3 py-2 text-ink-muted">{r.business.toUpperCase()}</td>}
      <td className="whitespace-nowrap px-3 py-2" title={`PO ${r.po_number}${r.po_line_number ? ` · line ${r.po_line_number}` : ""}`}>{formatDate(r.ship_date)}</td>
      <td className="whitespace-nowrap px-3 py-2">{formatDate(r.firm_date)}</td>
      <td className={`px-3 py-2 text-right tabular font-semibold ${added ? "text-ink" : ""}`}>{signed(r.qty)}</td>
      <td className="px-3 py-2 text-right tabular text-violet-700">{added || r.kind === "removed" ? formatQty(r.shipped) : dash}</td>
      <td className="px-3 py-2 text-right tabular">{r.balance === null ? dash : formatQty(r.balance)}</td>
      <td className="px-3 py-2 text-ink-muted"><RowDetail r={r} onInvoice={onInvoice} /></td>
      <td className="px-3 py-2 text-center" title={tip}>{kind.icon}</td>
      <td className="whitespace-nowrap px-3 py-2 text-ink-muted">
        {r.manual ? "Manual order" : formatDate(r.file_date)}
        <ViewButton name={r.file_name} uploadId={r.file_upload_id} rows={r.file_rows} onView={onView} />
      </td>
    </tr>
  );
}

// Invoice (qty) column: the invoices of added Qty (and what was moved in), where moved Qty went, what explains a receipt.
function RowDetail({ r, onInvoice }: { r: PartLedgerRow; onInvoice: (i: Invoice) => void }) {
  if (r.kind === "moved") return <>Moved to {datesText(r.moved_dates)}</>;
  if (r.kind === "received") {
    const parts = [
      r.receipt && `Deere receipt ${formatQty(r.receipt.qty)} on ${formatDate(r.receipt.date)}`,
      r.by_invoices && "SASH Inc invoices",
    ].filter(Boolean);
    return <>Received by Deere{parts.length ? ` · ${parts.join(" + ")}` : ""}</>;
  }
  return (
    <>
      {r.invoices.length ? r.invoices.map((i, n) => <span key={n}>{n > 0 && ", "}<InvoiceLink i={i} onOpen={onInvoice} /></span>) : dash}
      {Number(r.moved_in) > 0 && (
        <span className="block text-2xs text-ink-faint">incl. {formatQty(r.moved_in)} moved from {datesText(r.moved_dates)}</span>
      )}
    </>
  );
}

// Above the Info table: every SASH India (sent from India) and SASH Inc (invoiced to Deere) invoice of the part.
function HistorySummary({ h, onInvoice }: { h: PartLedgerHistory; onInvoice: (i: Invoice) => void }) {
  const india = h.invoices.filter((i) => i.kind === "india");
  const inc = h.invoices.filter((i) => i.kind === "inc");
  const list = (items: Invoice[]) => items.length
    ? items.map((i, n) => <span key={n} className="mr-3 inline-block">{formatDate(i.date)} <InvoiceLink i={i} onOpen={onInvoice} /></span>)
    : dash;
  return (
    <div className="space-y-2 text-sm">
      <div className="space-y-1 rounded-md px-3 py-2 ring-1 ring-line">
        <p><span className="font-semibold text-ink">Sent from India: {formatQty(h.india)}</span> <span className="text-ink-muted">· {list(india)}</span></p>
        <p><span className="font-semibold text-ink">SASH Inc invoiced to Deere: {formatQty(h.inc)}</span> <span className="text-ink-muted">· {list(inc)}</span></p>
      </div>
    </div>
  );
}
