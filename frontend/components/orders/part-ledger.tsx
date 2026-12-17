"use client";

import { useState } from "react";
import type { PartLedger, PartLedgerRow } from "@/lib/types";
import { formatDate, formatQty } from "@/lib/format";
import { useApi } from "../use-api";
import { ChevronDownIcon, EyeIcon } from "../icons";
import { ExcelViewer } from "../ui/excel-viewer";
import { PdfViewer } from "../ui/pdf-viewer";
import { Alert } from "../ui/feedback";
import { Skeleton } from "../ui/skeleton";

const dash = <span className="text-ink-faint">—</span>;
// "333, 334", a longer run as "344–352".
function rowsText(rows: number[]) {
  if (!rows.length) return "not listed";
  const runs: [number, number][] = [];
  for (const n of rows) {
    const last = runs[runs.length - 1];
    if (last && n === last[1] + 1) last[1] = n;
    else runs.push([n, n]);
  }
  return runs.map(([a, b]) => (a === b ? `${a}` : b === a + 1 ? `${a}, ${b}` : `${a}–${b}`)).join(", ");
}

type ViewedFile = { uploadId: number; name: string; rows: number[] };
type Invoice = PartLedgerRow["invoices"][number];

// How the ship date changed in the file this order came in, as the file shows it, row by row:
// "row 368 −10, row 371 −10, row 367 +60 = 20 moved in + 40 new".
function cameText(r: PartLedgerRow) {
  const fresh = Number(r.qty) + Number(r.cut);
  const moved = r.came.reduce((sum, c) => sum + Number(c.qty), 0);
  const left = r.came.map((c) => `row ${rowsText(c.rows)} −${formatQty(c.qty)}`);
  return `${left.join(", ")}, row ${rowsText(r.file_rows)} +${formatQty(String(moved + fresh))} = ${formatQty(String(moved))} moved in + ${formatQty(String(fresh))} new`;
}


// An invoice with its Qty; one uploaded with its file opens in the PDF window (a file that is not a PDF downloads).
function InvoiceLink({ i, onOpen }: { i: Invoice; onOpen: (i: Invoice) => void }) {
  const text = `${i.invoice} (${formatQty(i.qty)})`;
  const link = "font-medium text-violet-700 hover:text-violet-900 hover:underline";
  if (i.file_id === null) return <span title="This invoice's file is not uploaded in the app.">{text}</span>;
  if (!/\.pdf$/i.test(i.file_name ?? "")) return <a href={`/api/invoices/${i.file_id}/download`} download title={`Download ${i.file_name}`} className={link}>{text}</a>;
  return <button type="button" onClick={() => onOpen(i)} title={`Open ${i.file_name}`} className={link}>{text}</button>;
}

// The exact Deere file the row numbers are of (a day can have several), with View: the file's sheet at these rows.
function FileName({ name, uploadId, rows, onView }: { name: string | null; uploadId: number | null; rows: number[]; onView: (file: ViewedFile) => void }) {
  if (!name) return null;
  return (
    <span className="flex items-center gap-2 text-xs font-normal text-ink-muted">
      {uploadId === null ? <span className="shrink-0 text-ink-faint" title="The original file is not stored in the app, so it cannot be opened.">Not stored</span> : (
        <button type="button" onClick={() => onView({ uploadId, name, rows })} title={`Open ${name} at this order's rows`}
                className="inline-flex shrink-0 items-center gap-1 font-medium text-violet-700 hover:text-violet-900 hover:underline">
          <EyeIcon size={13} className="shrink-0" />View
        </button>
      )}
      <span className="max-w-36 truncate" title={name}>{name}</span>
    </span>
  );
}

// Product summary → Info (closed by default): the orders that make up the part's Total ordered, one row per Qty Deere
// ordered, as much of it as still stands, what was dispatched against it and the balance, with a Total checked against the
// Product summary. Loaded the first time it is opened. `uploadId`: an earlier version shown (Deere's files up to it).
export function PartLedgerSection({ part, uploadId }: { part: string; uploadId?: number }) {
  const [open, setOpen] = useState(false);
  const [opened, setOpened] = useState(false);

  return (
    <div className="border-t border-neutral-100 pt-2">
      <button type="button" aria-expanded={open}
              onClick={() => { setOpen((o) => !o); setOpened(true); }}
              className="inline-flex items-center gap-1 text-xs font-medium text-violet-700 hover:text-violet-900">
        <ChevronDownIcon size={14} className={`transition-transform ${open ? "rotate-180" : ""}`} />
        Info · Orders in the total Qty
      </button>
      {opened && <div className={open ? "mt-3" : "hidden"}><LedgerTable part={part} uploadId={uploadId} /></div>}
    </div>
  );
}

function LedgerTable({ part, uploadId }: { part: string; uploadId?: number }) {
  const { data, error, loading } = useApi<{ data: PartLedger }>("/api/orders/part_ledger", { part, upload_id: uploadId });
  const [viewing, setViewing] = useState<ViewedFile | null>(null);
  const [invoice, setInvoice] = useState<Invoice | null>(null);
  if (error) return <Alert title="Could not load the orders">{error.message}</Alert>;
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
              <th className={th}>Ship date</th>
              <th className={th}>Firm date</th>
              <th className={`${th} text-right`}>Price</th>
              <th className={`${th} text-right`}>Qty</th>
              <th className={`${th} text-right`}>Shipped</th>
              <th className={`${th} text-right`}>Balance</th>
              <th className={th}>Invoice (qty)</th>
              <th className={th}>Deere file</th>
              <th className={th}>Row</th>
            </tr>
          </thead>
          <tbody className="divide-y divide-neutral-100">
            {l.rows.map((r, i) => <LedgerRow key={i} r={r} business={l.multiple_businesses} onView={setViewing} onInvoice={setInvoice} />)}
            <tr className="bg-neutral-50 font-semibold">
              <td className="px-3 py-2 text-ink" colSpan={l.multiple_businesses ? 4 : 3}>
                Total <span className="ml-1 font-normal" title={totalTip}>{t.charge ? dash : t.matches ? "✅" : "❌"}</span>
              </td>
              <td className="px-3 py-2 text-right tabular text-ink">{formatQty(t.qty)}</td>
              <td className="px-3 py-2 text-right tabular text-violet-700">{formatQty(t.shipped)}</td>
              <td className={`px-3 py-2 text-right tabular ${Number(t.balance) > 0 ? "text-amber-700" : "text-ink"}`}>{formatQty(t.balance)}</td>
              <td className="px-3 py-2" />
              <td className="whitespace-nowrap px-3 py-2 text-ink">
                {l.latest_files.map((f) => (
                  <span key={f.business} className="block" title={`Open in Deere's latest file: ${formatQty(f.open)}`}>
                    {l.multiple_businesses && `${f.business.toUpperCase()} `}{formatDate(f.file_date)}
                    <FileName name={f.file_name} uploadId={f.file_upload_id} rows={f.rows} onView={setViewing} />
                  </span>
                ))}
              </td>
              <td className="whitespace-nowrap px-3 py-2 tabular text-ink">
                {l.latest_files.map((f) => (
                  <span key={f.business} className="block">
                    {rowsText(f.rows)}
                    {l.latest_files.length > 1 && <span aria-hidden className="block text-xs">&nbsp;</span>}
                  </span>
                ))}
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      <p className="text-xs text-ink-muted">
        One row per Qty Deere ordered, as much of it as still stands, so the rows add up to the total. Qty Deere cut is already taken
        off; &quot;now&quot; is the ship date Deere moved it to. Row: where the order is in that Deere file; View opens the file there with the row in yellow. Dispatches go to
        the earliest ship date first. Total ✅ = Qty and Shipped match Total ordered and Dispatched above.
      </p>
      {viewing && <ExcelViewer uploadId={viewing.uploadId} title={viewing.name} highlight={viewing.rows} onClose={() => setViewing(null)} />}
      {invoice?.file_id != null && (
        <PdfViewer url={`/api/invoices/${invoice.file_id}/download?inline=1`} downloadUrl={`/api/invoices/${invoice.file_id}/download`}
                   title={`${invoice.invoice} · ${invoice.file_name}`} onClose={() => setInvoice(null)} />
      )}
    </div>
  );
}

function LedgerRow({ r, business, onView, onInvoice }: { r: PartLedgerRow; business: boolean; onView: (file: ViewedFile) => void; onInvoice: (i: Invoice) => void }) {
  return (
    <tr className="hover:bg-neutral-50">
      {business && <td className="px-3 py-2 text-ink-muted">{r.business.toUpperCase()}</td>}
      <td className="whitespace-nowrap px-3 py-2">
        {formatDate(r.ship_date)}
        {r.ship_date_now !== r.ship_date && <span className="block text-xs text-ink-muted">now {formatDate(r.ship_date_now)}</span>}
      </td>
      <td className="whitespace-nowrap px-3 py-2">{formatDate(r.firm_date)}</td>
      <td className="px-3 py-2 text-right tabular">{r.price ? Number(r.price).toLocaleString("en-US", { maximumFractionDigits: 4 }) : dash}</td>
      <td className="px-3 py-2 text-right tabular font-semibold text-ink">
        {formatQty(r.qty)}
        {Number(r.cut) > 0 && <span className="block whitespace-nowrap text-xs font-normal text-ink-muted">after Deere cut {formatQty(r.cut)}</span>}
      </td>
      <td className="px-3 py-2 text-right tabular text-violet-700">{formatQty(r.shipped)}</td>
      <td className="px-3 py-2 text-right tabular">{formatQty(r.balance)}</td>
      <td className="px-3 py-2 text-ink-muted">
        {r.invoices.length ? r.invoices.map((i, n) => <span key={n}>{n > 0 && ", "}<InvoiceLink i={i} onOpen={onInvoice} /></span>) : dash}
      </td>
      <td className="whitespace-nowrap px-3 py-2 text-ink-muted">
        {r.manual ? "Manual order" : formatDate(r.file_date)}
        <FileName name={r.file_name} uploadId={r.file_upload_id} rows={r.file_rows} onView={onView} />
      </td>
      <td className="whitespace-nowrap px-3 py-2 tabular text-ink-muted">
        {r.manual ? dash : rowsText(r.file_rows)}
        {r.came.length > 0 && (
          <span className="flex items-center gap-2 text-xs" title="How Qty of this ship date rose in this file: Qty Deere moved here from other rows (blank there now) and the new Qty.">
            {r.file_upload_id !== null && r.file_name && (
              <button type="button" onClick={() => onView({ uploadId: r.file_upload_id!, name: r.file_name!, rows: [...r.file_rows, ...r.came.flatMap((c) => c.rows)] })}
                      title="Open the file at the rows of this change"
                      className="inline-flex shrink-0 items-center gap-1 font-medium text-violet-700 hover:text-violet-900 hover:underline">
                <EyeIcon size={13} className="shrink-0" />View
              </button>
            )}
            {cameText(r)}
          </span>
        )}
      </td>
    </tr>
  );
}
