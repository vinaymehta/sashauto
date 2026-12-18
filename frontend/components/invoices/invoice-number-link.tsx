"use client";

import { useState, type ReactNode } from "react";
import { api, ApiError } from "@/lib/api";
import { ExcelViewer } from "../ui/excel-viewer";
import { PdfViewer } from "../ui/pdf-viewer";
import { useToast } from "../toast";

// What GET /api/invoices/lookup says about an invoice number.
interface FoundInvoice {
  id: number | null;
  kind: "india" | "inc" | null;
  invoice_number: string;
  file_name: string | null;
  has_file: boolean;
  from_list: boolean;
}

// A SASH India / SASH Inc invoice number that opens the invoice in a window, from anywhere in the app: a PDF in the PDF
// viewer, an .xlsx in the Excel viewer (laid out as Excel shows it), and an India invoice known only from the dispatched
// orders list in that list made again from the app's data, at its rows (of `part` when given). `id` (the invoice's id)
// and `kind` help find the right one (an India and an Inc invoice can share a number); without them it is looked up by
// number when clicked. An invoice with no file in the app says so. Clicks do not reach the row under it.
//
//   <InvoiceNumberLink number="EX/26-27/146" kind="india" part="AB12345" />
//   <InvoiceNumberLink number={m.invoice_number} id={m.invoice_id} kind={m.kind}>{m.invoice_number} (20)</InvoiceNumberLink>
export function InvoiceNumberLink({ number, id, kind, part, className, children }: {
  number: string; id?: number | null; kind?: "india" | "inc" | null; part?: string; className?: string; children?: ReactNode;
}) {
  const notify = useToast();
  const [open, setOpen] = useState<FoundInvoice | null>(null);
  const [busy, setBusy] = useState(false);

  async function show() {
    if (busy) return;
    setBusy(true);
    try {
      const { data } = await api.get<{ data: FoundInvoice }>("/api/invoices/lookup", id ? { id } : { number, kind: kind ?? undefined });
      if ((data.id !== null && data.has_file) || (data.id === null && data.from_list)) setOpen(data);
      else notify(data.id === null ? `Invoice ${number} is not uploaded in the app.` : `The file of invoice ${number} is not stored in the app.`);
    } catch (err) {
      notify(err instanceof ApiError ? err.message : `Could not open invoice ${number}.`);
    } finally {
      setBusy(false);
    }
  }

  const close = () => setOpen(null);
  const title = open ? `${open.invoice_number}${open.file_name ? ` · ${open.file_name}` : ""}` : "";
  return (
    <>
      <button type="button" onClick={(e) => { e.stopPropagation(); void show(); }} disabled={busy} title={`Open invoice ${number}`}
              className={className ?? "font-medium text-violet-700 underline decoration-violet-200 underline-offset-2 hover:text-violet-900 hover:decoration-violet-700 disabled:opacity-60"}>
        {children ?? number}
      </button>
      {/* The windows are portalled to <body>, but React events still bubble to the link's row: stopped here. */}
      {open && (
        <span className="contents" onClick={(e) => e.stopPropagation()}>
          {open.id === null ? (
            <ExcelViewer url={`/api/order_deliveries/dispatch_sheet?${new URLSearchParams(part ? { invoice: open.invoice_number, part } : { invoice: open.invoice_number })}`}
                         title={`${open.invoice_number} · Dispatched orders list (made from the app's data)`} onClose={close} />
          ) : /\.pdf$/i.test(open.file_name ?? "") ? (
            <PdfViewer url={`/api/invoices/${open.id}/download?inline=1`} downloadUrl={`/api/invoices/${open.id}/download`} title={title} onClose={close} />
          ) : (
            <ExcelViewer url={`/api/invoices/${open.id}/sheet`} downloadUrl={`/api/invoices/${open.id}/download`} title={title} onClose={close} />
          )}
        </span>
      )}
    </>
  );
}
