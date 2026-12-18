"use client";

import { Fragment, useRef, useState } from "react";
import { api, ApiError } from "@/lib/api";
import { formatCount, formatDate } from "@/lib/format";
import type { DispatchImportResult } from "@/lib/types";
import { TruckIcon, UploadIcon } from "../icons";
import { useToast } from "../toast";
import { Button } from "../ui/button";
import { Alert } from "../ui/feedback";
import { Sheet } from "../ui/sheet";
import { ExampleLink } from "../ui/example-link";
import { Table, Td, Th } from "../ui/table";
import { ColumnsMenu } from "../ui/columns-menu";
import { useTableColumns, type ColumnDef } from "../use-table-columns";
import { InvoiceNumberLink } from "../invoices/invoice-number-link";
import { RelatedLink } from "./related-popover";

// The columns of the Matched under our PO and Skipped rows tables (Columns chooses and orders them per user).
const MARKED_COLUMNS: ColumnDef[] = [
  { key: "row", label: "Row", align: "right" },
  { key: "part_number", label: "Part Number" },
  { key: "date", label: "Date" },
  { key: "invoice", label: "Invoice" },
  { key: "file_po", label: "PO in the file" },
  { key: "po_number", label: "Our PO (used)" },
];
const SKIPPED_COLUMNS: ColumnDef[] = [
  { key: "row", label: "Row", align: "right" },
  { key: "po_number", label: "PO Number" },
  { key: "part_number", label: "Part Number" },
  { key: "date", label: "Date" },
  { key: "invoice", label: "Invoice" },
  { key: "reason", label: "Reason" },
];

// The SASH India invoice number(s) of a row of the list, each opening the invoice in a window ("—" without one).
function Invoices({ value, part }: { value: string | null; part: string | null }) {
  const numbers = [...new Set((value ?? "").split(",").map((n) => n.trim()).filter(Boolean))];
  if (numbers.length === 0) return <>—</>;
  return numbers.map((n, i) => (
    <Fragment key={n}>
      {i > 0 && ", "}
      <InvoiceNumberLink number={n} kind="india" part={part ?? undefined} />
    </Fragment>
  ));
}

// Orders → Actions → Import dispatched list (admin or employee with Orders edit): SASH India's List of Dispatched Orders or Book 38 (.xlsx). The
// orders it matches (PO + Part + Ship Date or Due Date; when the file's PO does not fit, the Part's order on that date
// under our PO) are marked Dispatched with their invoice numbers; the rows marked under our PO and the rows it skipped
// (with the reason, to be marked by hand) are listed. Importing the same file again only skips what is already marked.
export function DispatchImportPanel({ onClose, onImported }: { onClose: () => void; onImported: () => void }) {
  const notify = useToast();
  const input = useRef<HTMLInputElement>(null);
  const [importing, setImporting] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [result, setResult] = useState<(DispatchImportResult & { filename: string }) | null>(null);
  const markedColumns = useTableColumns("dispatch_import_marked", MARKED_COLUMNS);
  const skippedColumns = useTableColumns("dispatch_import_skipped", SKIPPED_COLUMNS);

  async function importFile(file: File | undefined) {
    if (!file) return;
    setImporting(true);
    setError(null);
    const form = new FormData();
    form.append("file", file);
    try {
      const { data } = await api.post<{ data: DispatchImportResult }>("/api/order_deliveries/import", form);
      setResult({ ...data, filename: file.name });
      const known = data.skipped.filter(alreadyIn).length;
      const problems = data.skipped.length - known;
      notify(`${formatCount(data.orders_marked)} order${data.orders_marked === 1 ? "" : "s"} marked Dispatched` +
             `${known ? `, ${formatCount(known)} row${known === 1 ? "" : "s"} already recorded` : ""}` +
             `${problems ? `, ${formatCount(problems)} row${problems === 1 ? "" : "s"} skipped` : ""}.`,
             problems ? "error" : "success");
      onImported();
    } catch (err) {
      setError(err instanceof ApiError ? err.message : "The import failed.");
    } finally {
      setImporting(false);
      if (input.current) input.current.value = "";
    }
  }

  const known = result?.skipped.filter(alreadyIn) ?? [];
  const problems = result?.skipped.filter((s) => !alreadyIn(s)) ?? [];

  return (
    <Sheet open wide onClose={onClose} title="Import dispatched list" icon={<TruckIcon size={18} />}
           description="SASH India's List of Dispatched Orders or Book 38: matching orders are marked Dispatched with their invoice number."
           footer={<>
             <Button variant="ghost" onClick={onClose} disabled={importing}>Close</Button>
             <Button variant="primary" onClick={() => input.current?.click()} disabled={importing}>
               <UploadIcon size={15} />{importing ? "Importing…" : result ? "Import another file" : "Choose .xlsx file"}
             </Button>
           </>}>
      <input ref={input} type="file" accept=".xlsx" hidden onChange={(e) => importFile(e.target.files?.[0])} />
      {error && <div className="mb-4"><Alert>{error}</Alert></div>}
      <p className="mb-3"><ExampleLink kind="dispatched_list" /></p>
      {!result ? (
        <div className="space-y-2 text-sm text-ink-muted">
          <p>Two files can be imported:</p>
          <ul className="list-disc space-y-1 pl-5">
            <li><b>List of Dispatched Orders</b>: columns <b>SASH PART</b>, <b>POnumber</b>, <b>Invoice Number</b>, <b>Invoice Date</b> and <b>SHIP DATE REQD</b> (DTP) or <b>Due Date</b> (GMBH); <b>Qty</b> helps when a PO + Part has several orders on that date.</li>
            <li><b>Book 38</b>: columns <b>Part</b>, <b>Calc Sales Order No</b>, <b>SHIP DATE REQD</b> and the shipments (<b>Invoice No</b> + <b>Qty</b>). It has no invoice date: the date of that SASH India invoice when it was uploaded, else today. Orders with nothing shipped are left out.</li>
          </ul>
          <p>Each row is matched to the order with the same PO Number and Part Number whose Ship Date or Due Date is that date, in the current order data. When the file&apos;s PO has no such order, the PO in our order data is used: the order of that Part Number on that date. A row of a combined order marks the combined order. An order sent on several invoices gets all of them.</p>
          <p>Rows that match no order, or several, and orders already dispatched are skipped and listed here, to be marked by hand.</p>
        </div>
      ) : (
        <div className="space-y-4">
          <p className="text-sm text-ink">
            <b>{result.filename}</b>: {formatCount(result.rows)} rows · <b>{formatCount(result.orders_marked)}</b> order{result.orders_marked === 1 ? "" : "s"} marked
            Dispatched (from {formatCount(result.rows_marked)} row{result.rows_marked === 1 ? "" : "s"})
            {known.length > 0 && <> · <b>{formatCount(known.length)}</b> already recorded</>} · <b>{formatCount(problems.length)}</b> skipped
          </p>
          {result.orders_marked === 0 && known.length > 0 && (
            <p className="rounded-md bg-subtle px-3 py-2 text-sm text-ink-muted">Nothing new in this file: its shipments were already recorded by an earlier upload.</p>
          )}
          {result.po_corrected.length > 0 && (
            <section className="overflow-hidden rounded-lg border border-line bg-white shadow-card">
              <header className="flex flex-wrap items-center justify-between gap-2 border-b border-neutral-100 px-4 py-3">
                <div>
                  <h3 className="text-sm font-semibold text-ink">Matched under our PO</h3>
                  <p className="mt-0.5 text-xs text-ink-muted">The file named another PO; the order of this Part Number on that date in our order data was used.</p>
                </div>
                <div className="flex items-center gap-1"><ColumnsMenu {...markedColumns.menu} /></div>
              </header>
              <Table dense minWidth="min-w-[640px]">
                <thead>
                  <tr>{markedColumns.shown.map((c) => markedColumns.head(c, <Th key={c.key} align={c.align}>{c.label}</Th>))}</tr>
                </thead>
                <tbody>
                  {result.po_corrected.map((c, i) => (
                    <tr key={`${c.row}-${i}`}>
                      {markedColumns.shown.map((col) => {
                        switch (col.key) {
                          case "row": return <Td key={col.key} align="right" className="tabular text-ink-muted">{c.row}</Td>;
                          case "part_number": return <Td key={col.key}>{c.part_number ? <RelatedLink kind="part" value={c.part_number} /> : "—"}</Td>;
                          case "date": return <Td key={col.key} className="whitespace-nowrap">{c.date ? formatDate(c.date) : "—"}</Td>;
                          case "invoice": return <Td key={col.key} className="whitespace-nowrap"><Invoices value={c.invoice_number} part={c.part_number} /></Td>;
                          case "file_po": return <Td key={col.key} className="tabular text-ink-muted line-through decoration-neutral-300">{c.file_po ?? "—"}</Td>;
                          default: return <Td key={col.key} className="tabular font-medium">{c.po_number}</Td>;
                        }
                      })}
                    </tr>
                  ))}
                </tbody>
              </Table>
            </section>
          )}
          {problems.length > 0 && (
            <section className="overflow-hidden rounded-lg border border-line bg-white shadow-card">
              <header className="flex flex-wrap items-center justify-between gap-2 border-b border-neutral-100 px-4 py-3">
                <div>
                  <h3 className="text-sm font-semibold text-ink">Skipped rows</h3>
                  <p className="mt-0.5 text-xs text-ink-muted">Not marked: set their status by hand on the Orders page if needed.</p>
                </div>
                <div className="flex items-center gap-1"><ColumnsMenu {...skippedColumns.menu} /></div>
              </header>
              <Table dense minWidth="min-w-[760px]">
                <thead>
                  <tr>{skippedColumns.shown.map((c) => skippedColumns.head(c, <Th key={c.key} align={c.align}>{c.label}</Th>))}</tr>
                </thead>
                <tbody>
                  {problems.map((s, i) => (
                    <tr key={`${s.row}-${i}`}>
                      {skippedColumns.shown.map((col) => {
                        switch (col.key) {
                          case "row": return <Td key={col.key} align="right" className="tabular text-ink-muted">{s.row}</Td>;
                          case "po_number": return <Td key={col.key} className="tabular">{s.po_number ?? "—"}</Td>;
                          case "part_number": return <Td key={col.key}>{s.part_number ? <RelatedLink kind="part" value={s.part_number} /> : "—"}</Td>;
                          case "date": return <Td key={col.key} className="whitespace-nowrap">{s.date ? formatDate(s.date) : "—"}</Td>;
                          case "invoice": return <Td key={col.key} className="whitespace-nowrap"><Invoices value={s.invoice_number} part={s.part_number} /></Td>;
                          default: return <Td key={col.key} className="text-ink-muted">{s.reason}</Td>;
                        }
                      })}
                    </tr>
                  ))}
                </tbody>
              </Table>
            </section>
          )}
        </div>
      )}
    </Sheet>
  );
}

// A skipped row whose shipment is already in (an earlier upload of the list recorded it): not a problem.
function alreadyIn(s: DispatchImportResult["skipped"][number]) {
  return /^the order is already marked Dispatched with this invoice|^this shipment is already recorded/.test(s.reason);
}
