"use client";

import { useState, type ReactNode } from "react";
import type { PartLedger, PartLedgerInvoice, PartLedgerRow } from "@/lib/types";
import { formatDate, formatQty } from "@/lib/format";
import { useApi } from "../use-api";
import { ChevronDownIcon, EyeIcon } from "../icons";
import { ExcelViewer } from "../ui/excel-viewer";
import { PdfViewer } from "../ui/pdf-viewer";
import { Alert } from "../ui/feedback";
import { Skeleton } from "../ui/skeleton";
import { ColumnsMenu } from "../ui/columns-menu";
import { InfoTip } from "../ui/info-tip";
import { useTableColumns, type ColumnDef } from "../use-table-columns";

const dash = <span className="text-ink-faint">—</span>;
const signed = (v: string) => (Number(v) > 0 ? `+${formatQty(v)}` : formatQty(v));

type ViewedFile = { uploadId: number; name: string; rows: number[] };
type Invoice = PartLedgerInvoice;

// The columns of the Info table (Columns chooses and orders them per user); `tip`: the header's hover text. Business is
// drawn only for a part both businesses order.
interface LedgerColumn extends ColumnDef { tip?: string }
const LEDGER_COLUMNS: LedgerColumn[] = [
  { key: "business", label: "Business" },
  { key: "date", label: "Date", tip: "The day it happened: Deere's file, the status mark or the invoice" },
  { key: "step", label: "Status" },
  { key: "ship_date", label: "Ship date", tip: "The order's ship date (PO · line on hover)" },
  { key: "qty", label: "Quantity", align: "right" },
  { key: "shipped", label: "Shipped", align: "right", tip: "Sent from India against the order" },
  { key: "balance", label: "Balance", align: "right", tip: "Still to send from India" },
  { key: "invoice", label: "Invoice" },
  { key: "check", label: "Check", align: "center" },
  { key: "file", label: "Deere file" },
];

// How many columns from `n` on are in `keys` (0 when column `n` is not).
function runOf(columns: LedgerColumn[], n: number, keys: Set<string>) {
  let span = 0;
  while (n + span < columns.length && keys.has(columns[n + span]!.key)) span++;
  return span;
}

// An invoice number; one uploaded with its file opens in the PDF window (an .xlsx in the Excel viewer), one from the
// dispatched orders list opens that list at its rows.
function InvoiceLink({ i, onOpen }: { i: Invoice; onOpen: (i: Invoice) => void }) {
  const text = i.invoice;
  const link = "font-medium text-violet-700 hover:text-violet-900 hover:underline";
  const body = i.file_id === null && i.from_list
    ? <button type="button" onClick={() => onOpen(i)} title="Open the dispatched orders list at this invoice (made from the app's data)" className={link}>{text}</button>
    : i.file_id === null
    ? <span title="This invoice's file is not uploaded in the app.">{text}</span>
    : <button type="button" onClick={() => onOpen(i)} title={`Open ${i.file_name}`} className={link}>{text}</button>;
  return <span className="block whitespace-nowrap">{body}</span>;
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

// Product summary → Info (closed by default): the part's whole history, one row per thing that happened, by date
// (oldest first; on one day by ship date, then route order): each change Deere made (an order added, moved to another ship date, received by Deere, removed by Deere) and
// each invoice of an order's route (sent from India to SASH Inc, sent to Deere), with the balance still to send and a Total checked against the Product summary. Loaded the first time it is
// opened. `uploadId`: an earlier version shown (Deere's files up to it).
export function PartLedgerSection({ part, uploadId }: { part: string; uploadId?: number }) {
  const [open, setOpen] = useState(false);
  const [opened, setOpened] = useState(false);

  return (
    <div className="border-t border-neutral-100 pt-2">
      <button type="button" aria-expanded={open}
              onClick={() => { setOpen((o) => !o); setOpened(true); }}
              className="inline-flex items-center gap-1 text-xs font-medium text-violet-700 hover:text-violet-900">
        <ChevronDownIcon size={14} className={`transition-transform ${open ? "rotate-180" : ""}`} />
        Info · Quantity added, received and removed by Deere
      </button>
      {opened && <div className={open ? "mt-3" : "hidden"}><LedgerTable part={part} uploadId={uploadId} /></div>}
    </div>
  );
}

function LedgerTable({ part, uploadId }: { part: string; uploadId?: number }) {
  const { data, error, loading } = useApi<{ data: PartLedger }>("/api/orders/part_ledger", { part, upload_id: uploadId });
  const [viewing, setViewing] = useState<ViewedFile | null>(null);
  const [invoice, setInvoice] = useState<Invoice | null>(null);
  const columns = useTableColumns("part_ledger_history", LEDGER_COLUMNS);
  if (error) return <Alert title="Could not load the Quantity history">{error.message}</Alert>;
  if (loading || !data) return <Skeleton className="h-40 w-full" />;
  const l = data.data;
  if (l.rows.length === 0) return <p className="text-sm text-ink-muted">No Firm or Order Quantity of this part in Deere&apos;s files.</p>;
  const t = l.total;
  const th = "px-3 py-2 font-semibold whitespace-nowrap";
  // Business only for a part both businesses order (it stays in the user's saved choice for those).
  const available = (c: ColumnDef) => c.key !== "business" || l.multiple_businesses;
  const shown = columns.shown.filter(available);
  const menu = { ...columns.menu, columns: LEDGER_COLUMNS.filter(available), shown: shown.map((c) => c.key) };
  // The Total row: "Total" over the leading columns with no total, then each column's total.
  const lead = runOf(shown, 0, new Set(["business", "date", "step", "ship_date"]));
  // One column's total: its cell's class, content and hover text.
  const totalOf = (key: string): [string, ReactNode, string?] => {
    switch (key) {
      case "qty": return ["text-right tabular text-ink", formatQty(t.qty),
        `Ordered ${formatQty(t.ordered_qty)} − sent to Deere ${formatQty(t.inc)}` +
        (Number(t.received_unsent) > 0 ? ` − received by Deere with no SASH Inc invoice ${formatQty(t.received_unsent)}` : "") +
        ` = ${formatQty(t.qty)} still open with Deere`];
      case "shipped": return ["text-right tabular text-violet-700", formatQty(t.shipped)];
      case "balance": return [`text-right tabular ${Number(t.balance) > 0 ? "text-amber-700" : "text-ink"}`, formatQty(t.balance)];
      case "invoice": return ["text-xs font-normal text-ink-muted", (
        <>
          <span className="block whitespace-nowrap">Sent from India {formatQty(t.india)}</span>
          <span className="block whitespace-nowrap">Sent to Deere {formatQty(t.inc)}</span>
          <span className="block whitespace-nowrap text-emerald-700">Received by Deere {formatQty(t.received)}</span>
        </>
      )];
      case "check": return ["text-center", t.charge ? dash : t.matches ? "✅" : "❌", totalTip];
      case "file": return ["whitespace-nowrap text-ink", l.latest_files.map((f) => (
        <span key={f.business} className="block" title={`Open in Deere's latest file: ${formatQty(f.open)}`}>
          {l.multiple_businesses && `${f.business.toUpperCase()} `}{formatDate(f.file_date)}
          <ViewButton name={f.file_name} uploadId={f.file_upload_id} rows={f.rows} onView={setViewing} />
        </span>
      ))];
      default: return ["", null];
    }
  };
  const totalLabel = (
    <>
      Total
      {Number(t.removed) > 0 && <span className="ml-2 text-xs font-normal text-red-700">({formatQty(t.removed)} removed by Deere)</span>}
      {Number(t.inc) > 0 && <span className="ml-2 text-xs font-normal text-indigo-700">(ordered {formatQty(t.ordered_qty)} − {formatQty(t.inc)} sent to Deere)</span>}
    </>
  );
  const totalTip = t.charge
    ? "A charge (freight), not pieces: the Product summary has no Quantity to check against."
    : t.matches
    ? "Quantity and Shipped match the Product summary's Total ordered and Dispatched."
    : `Product summary: Total ordered ${formatQty(t.ordered)}, Dispatched ${formatQty(t.dispatched)}. ` +
      `Differences: ordered Quantity ${formatQty(String(Number(t.ordered_qty) - Number(t.ordered)))}, Shipped ${formatQty(String(Number(t.shipped) - Number(t.dispatched)))}.`;

  return (
    <div className="space-y-2">
      <div className="flex justify-end gap-1"><ColumnsMenu {...menu} /></div>
      <div className="overflow-x-auto rounded-md ring-1 ring-line">
        <table className="w-full text-sm">
          <thead className="bg-neutral-50">
            <tr className="text-left text-2xs uppercase tracking-wider text-ink-faint">
              {shown.map((c) => columns.head(c, (
                <th key={c.key} title={c.tip} className={`${th} ${c.align === "right" ? "text-right" : c.align === "center" ? "text-center" : ""}`}>{c.label}</th>
              )))}
            </tr>
          </thead>
          <tbody className="divide-y divide-neutral-100">
            {l.rows.map((r, i) => <LedgerRow key={i} r={r} columns={shown} onView={setViewing} onInvoice={setInvoice} />)}
            <tr className="bg-neutral-50 font-semibold">
              {lead > 0 && <td className="px-3 py-2 text-ink" colSpan={lead}>{totalLabel}</td>}
              {shown.slice(lead).map((c, n) => {
                const [cls, content, tip] = totalOf(c.key);
                // No leading column without a total: "Total" goes above the first column's total.
                return (
                  <td key={c.key} className={`px-3 py-2 ${cls}`} title={tip}>
                    {n === 0 && lead === 0 && <span className="block text-ink">{totalLabel}</span>}
                    {content}
                  </td>
                );
              })}
            </tr>
          </tbody>
        </table>
      </div>
      <p className="text-xs text-ink-muted">
        Every change Deere made, file by file and ship date by ship date, and every step of each order, by date (oldest
        first):
        ordered by Deere (✅, a rise in Deere&apos;s Quantity), sent from India to SASH Inc on a SASH India
        invoice (🚚), sent to Deere on a SASH Inc invoice (📤), received by Deere (📦,
        a drop Deere&apos;s receipts or SASH Inc invoices explain), moved by Deere to another ship date (↔) or removed by
        Deere (❌). Invoices go to the oldest order first. Total Quantity = added − moved − removed − sent to Deere: what
        Deere still has open. Sent to Deere takes the Quantity off, so received by Deere is not taken off again (it names
        the Sent to Deere invoice it was taken off at; only a receipt no SASH Inc invoice covers is taken off there).
        Sent from India is not counted. ✅ = added − moved − removed and Shipped match Total ordered and Dispatched above.
      </p>
      {viewing && <ExcelViewer uploadId={viewing.uploadId} title={viewing.name} highlight={viewing.rows} onClose={() => setViewing(null)} />}
      {invoice?.file_id == null && invoice?.from_list && (
        <ExcelViewer url={`/api/order_deliveries/dispatch_sheet?${new URLSearchParams({ invoice: invoice.invoice, part })}`}
                     title={`${invoice.invoice} · Dispatched orders list (made from the app's data)`} onClose={() => setInvoice(null)} />
      )}
      {invoice?.file_id != null && !/\.pdf$/i.test(invoice.file_name ?? "") && (
        <ExcelViewer url={`/api/invoices/${invoice.file_id}/sheet`} downloadUrl={`/api/invoices/${invoice.file_id}/download`}
                     title={`${invoice.invoice} · ${invoice.file_name}`} onClose={() => setInvoice(null)} />
      )}
      {invoice?.file_id != null && /\.pdf$/i.test(invoice.file_name ?? "") && (
        <PdfViewer url={`/api/invoices/${invoice.file_id}/download?inline=1`} downloadUrl={`/api/invoices/${invoice.file_id}/download`}
                   title={`${invoice.invoice} · ${invoice.file_name}`} onClose={() => setInvoice(null)} />
      )}
    </div>
  );
}

// `meaning`: the status's info icon (Status column), what it means and what in the data makes it (Orders::PartLedger).
const KIND: Record<PartLedgerRow["kind"], { icon: string; label: string; row: string; tip: string; meaning: string }> = {
  added: { icon: "✅", label: "Ordered by Deere", row: "hover:bg-neutral-50", tip: "Quantity added by Deere.",
    meaning: "Deere ordered this quantity: a new order, or more quantity on an order. A manual order made in the app also shows here." },
  sent_india: { icon: "🚚", label: "Sent from India to SASH Inc", row: "bg-violet-50/40 text-violet-900", tip: "Sent from India on a SASH India invoice.",
    meaning: "SASH India sent this quantity to SASH Inc (USA). Deere has not got it yet, so the open quantity does not change." },
  sent_deere: { icon: "📤", label: "Sent to Deere", row: "bg-indigo-50/50 text-indigo-900", tip: "Sent to Deere on a SASH Inc invoice.",
    meaning: "SASH Inc sent this quantity to Deere on an invoice. It is taken off the open quantity." },
  received: { icon: "📦", label: "Received by Deere", row: "bg-emerald-50/60 text-emerald-900", tip: "Received by Deere: already taken off at Sent to Deere.",
    meaning: "Deere confirmed it received this quantity. This order was already handled at \"Sent to Deere\" (the SASH Inc invoice)." },
  moved: { icon: "↔", label: "Moved by Deere", row: "bg-neutral-50/70 text-ink-muted", tip: "Moved by Deere to another ship date of the line: still ordered.",
    meaning: "Deere only changed the ship date: the quantity moved to another date of the same order. Nothing was added or cancelled." },
  removed: { icon: "❌", label: "Removed by Deere", row: "bg-red-50/60 text-red-800", tip: "",
    meaning: "Deere cancelled this quantity: it is gone from Deere's file and was not sent, received or moved to another date." },
};

function LedgerRow({ r, columns, onView, onInvoice }: { r: PartLedgerRow; columns: LedgerColumn[]; onView: (file: ViewedFile) => void; onInvoice: (i: Invoice) => void }) {
  const kind = KIND[r.kind];
  const added = r.kind === "added";
  const deere = ["added", "moved", "received", "removed"].includes(r.kind);
  const tip = r.kind === "removed" ? `Deere lowered the Quantity by ${formatQty((r.qty ?? "").replace("-", ""))} with no delivery to explain it.` : kind.tip;
  const cell = (key: string) => {
    switch (key) {
      case "business": return <td key={key} className="px-3 py-2 text-ink-muted">{r.business.toUpperCase()}</td>;
      case "date": return <td key={key} className="whitespace-nowrap px-3 py-2">{formatDate(r.firm_date)}</td>;
      case "step": return (
        <td key={key} className="px-3 py-2">
          <span className="flex items-start gap-1">
            <span><RowDetail r={r} label={kind.label} /></span>
            <InfoTip label={`What ${kind.label} means`}>{r.kind === "received" ? receivedMeaning(r) : kind.meaning}</InfoTip>
          </span>
        </td>
      );
      case "ship_date": return <td key={key} className="whitespace-nowrap px-3 py-2" title={r.po_number ? `PO ${r.po_number}${r.po_line_number ? ` · line ${r.po_line_number}` : ""}` : "Several orders on this invoice"}>{formatDate(r.ship_date)}</td>;
      case "qty": return (
        <td key={key} className={`px-3 py-2 text-right tabular ${deere ? "font-semibold" : ""} ${added ? "text-ink" : ""}`}>
          {r.kind === "received" ? <ReceivedQty r={r} /> : r.qty === null ? dash : deere || r.kind === "sent_deere" ? signed(r.qty) : formatQty(r.qty)}
          {Number(r.moved_in) > 0 && (
            <span className="block whitespace-nowrap text-2xs font-normal text-ink-faint">incl. {formatQty(r.moved_in)} moved from {datesText(r.moved_dates)}</span>
          )}
        </td>
      );
      case "shipped": return <td key={key} className="px-3 py-2 text-right tabular text-violet-700">{added || r.kind === "removed" ? formatQty(r.shipped) : dash}</td>;
      case "balance": return <td key={key} className="px-3 py-2 text-right tabular">{r.balance === null ? dash : formatQty(r.balance)}</td>;
      case "invoice": return (
        <td key={key} className="px-3 py-2">
          {r.kind === "sent_india" || r.kind === "sent_deere" ? r.invoices.map((i, n) => <InvoiceLink key={n} i={i} onOpen={onInvoice} />) : dash}
        </td>
      );
      case "check": return <td key={key} className="px-3 py-2 text-center" title={tip}>{kind.icon}</td>;
      default: return (
        <td key={key} className="whitespace-nowrap px-3 py-2 text-ink-muted">
          {r.manual && added ? "Manual order" : deere ? formatDate(r.file_date) : dash}
          {deere && <ViewButton name={r.file_name} uploadId={r.file_upload_id} rows={r.file_rows} onView={onView} />}
        </td>
      );
    }
  };
  return <tr className={kind.row}>{columns.map((c) => cell(c.key))}</tr>;
}

// The "i" of a Received by Deere row: where the quantity was already handled, by the SASH Inc invoice number and date.
function receivedMeaning(r: PartLedgerRow) {
  const refs = r.sent_refs ?? [];
  if (refs.length === 0) return "Deere confirmed it received this quantity. No SASH Inc invoice covers it, so it is taken off here.";
  const invoices = refs.map((s) => `invoice ${s.invoice}${s.date ? ` of ${formatDate(s.date)}` : ""}`).join(", ");
  const left = Number(r.deducted ?? 0);
  return `Deere confirmed it received this quantity. This order was already handled at "Sent to Deere" (${invoices}).${
    left < 0 ? ` ${formatQty(String(-left))} had no SASH Inc invoice and is taken off here.` : ""}`;
}

// Received by Deere: taken off already at Sent to Deere, so no minus here, with the SASH Inc invoices it was taken off
// at; only the part no invoice covers (`deducted`) is taken off on this row.
function ReceivedQty({ r }: { r: PartLedgerRow }) {
  const refs = r.sent_refs ?? [];
  const received = (r.qty ?? "").replace("-", "");
  const left = Number(r.deducted ?? r.qty);
  if (refs.length === 0) return <>{signed(r.qty)}</>;
  return (
    <>
      {left < 0 ? signed(r.deducted!) : <span className="font-normal text-ink-muted">{formatQty(received)}</span>}
      <span className="block whitespace-nowrap text-2xs font-normal text-ink-faint">
        {left < 0 ? `of ${formatQty(received)}; ` : ""}deducted at Sent to Deere
      </span>
      {refs.map((s) => (
        <span key={`${s.invoice}-${s.date}`} className="block whitespace-nowrap text-2xs font-normal text-ink-faint">
          {s.invoice}{s.date ? ` · ${formatDate(s.date)}` : ""}{refs.length > 1 || left < 0 ? ` · ${formatQty(s.qty)}` : ""}
        </span>
      ))}
    </>
  );
}

// Status: the step, and for moved Qty where it went, for a receipt Deere's receipt or the SASH Inc invoices that
// explain it.
function RowDetail({ r, label }: { r: PartLedgerRow; label: string }) {
  if (r.kind === "moved") return <>Moved to {datesText(r.moved_dates)}</>;
  if (r.kind !== "received") return <>{label}</>;
  const parts = [
    r.receipt && `Deere receipt ${formatQty(r.receipt.qty)} on ${formatDate(r.receipt.date)}`,
    r.by_invoices && "SASH Inc invoices",
  ].filter(Boolean);
  return <>{label}{parts.length ? <span className="block text-2xs text-ink-faint">{parts.join(" + ")}</span> : null}</>;
}

