"use client";

import { Fragment, useState } from "react";
import { api, ApiError } from "@/lib/api";
import { can } from "@/lib/permissions";
import { formatCount, formatDate, formatDateTime, formatQty } from "@/lib/format";
import type { InvoiceDetail, InvoiceKind, InvoiceListRow, InvoicesPage } from "@/lib/types";
import { BusinessPicker } from "@/components/business-switch";
import { ChevronDownIcon, TrashIcon, TruckIcon } from "@/components/icons";
import { InvoiceNumberLink } from "@/components/invoices/invoice-number-link";
import { InvoiceUploadPanel } from "@/components/orders/invoice-upload-panel";
import { RelatedLink } from "@/components/orders/related-popover";
import { useSession } from "@/components/session";
import { useToast } from "@/components/toast";
import { useApi, useDebounced } from "@/components/use-api";
import { useListQuery } from "@/components/use-list-query";
import { useTableColumns, type ColumnDef } from "@/components/use-table-columns";
import { Button } from "@/components/ui/button";
import { ColumnsMenu } from "@/components/ui/columns-menu";
import { ConfirmDialog } from "@/components/ui/confirm-dialog";
import { Alert, EmptyState } from "@/components/ui/feedback";
import { ListToolbar } from "@/components/ui/list-toolbar";
import { PageHeader, Panel } from "@/components/ui/panel";
import { PdfViewer } from "@/components/ui/pdf-viewer";
import { ExcelViewer } from "@/components/ui/excel-viewer";
import { SearchInput } from "@/components/ui/search-input";
import { Skeleton, TableSkeleton } from "@/components/ui/skeleton";
import { SortTh } from "@/components/ui/sort-header";
import { Pagination, Table, Td, Th } from "@/components/ui/table";
import { Tabs } from "@/components/ui/tabs";

const dash = <span className="text-neutral-300">—</span>;

// The Type badge: SASH India (dispatched from India) in violet, SASH Inc (delivered to Deere) in green.
const KIND_BADGE: Record<InvoiceKind, { label: string; className: string }> = {
  india: { label: "SASH India", className: "border-violet-200 bg-violet-50 text-violet-700" },
  inc: { label: "SASH Inc", className: "border-inc/20 bg-inc-bg text-inc" },
};

// The columns of the invoices list (Columns chooses and orders them per user); Removed (with Show removed), Remove
// (admins) and the open arrow always come last.
const INVOICE_COLUMNS: ColumnDef[] = [
  { key: "invoice_number", label: "Invoice no.", sort: "invoice_number" },
  { key: "kind", label: "Type" },
  { key: "invoice_date", label: "Date", sort: "invoice_date" },
  { key: "file", label: "File" },
  { key: "lines", label: "Lines", align: "right" },
  { key: "total_qty", label: "Quantity", sort: "total_qty", align: "right" },
  { key: "created_at", label: "Uploaded", sort: "created_at" },
];

// The columns of an opened invoice's lines (Columns chooses and orders them per user).
const LINE_COLUMNS: ColumnDef[] = [
  { key: "index", label: "#" },
  { key: "po", label: "PO" },
  { key: "part", label: "Part" },
  { key: "qty", label: "Quantity", align: "right" },
  { key: "allocations", label: "Order rows that took the Quantity" },
  { key: "unmatched", label: "Not matched" },
];

// Invoices: every uploaded SASH India and SASH Inc invoice (.pdf or .xlsx, Orders → Actions → Upload invoice) of the
// business view, newest Invoice Date first. The invoice number and the file open it in a window (a PDF in the PDF
// viewer, an .xlsx in the Excel viewer); a row opens to its lines (PO, Part, Qty) and the order rows each line's Qty went to. Upload invoice as on the Orders page (the Warehouse
// Manager: SASH Inc only); an admin removes an invoice (kept as removed: Show removed lists it).
export default function InvoicesPage() {
  const me = useSession().user;
  const role = me?.role;
  const uploader = role === "admin" || role === "warehouse_manager" || (role === "employee" && can(me, "orders", "edit"));
  const admin = role === "admin";
  const notify = useToast();
  const list = useListQuery({}, 100, { key: "invoice_date", direction: "desc" });
  const [search, setSearch] = useState("");
  const q = useDebounced(search.trim());
  const showRemoved = list.filters.removed === "1";
  // Tabs: SASH India invoices (the default) and SASH Inc invoices.
  const kind: "india" | "inc" = list.filters.kind === "inc" ? "inc" : "india";
  const { data, error, loading, reload } = useApi<InvoicesPage>("/api/invoices", {
    q, kind, removed: list.filters.removed, sort: list.sort, direction: list.direction, page: list.page, per_page: list.perPage,
  });
  const sortProps = { sort: list.sort, direction: list.direction, onSort: list.toggleSort };
  const columns = useTableColumns("invoices", INVOICE_COLUMNS);
  const filtered = q !== "" || showRemoved;
  const [uploading, setUploading] = useState(false);
  const [openId, setOpenId] = useState<number | null>(null);
  const [viewing, setViewing] = useState<InvoiceListRow | null>(null);
  const [removing, setRemoving] = useState<InvoiceListRow | null>(null);
  const [busy, setBusy] = useState(false);
  const [removeError, setRemoveError] = useState<string | null>(null);

  async function remove() {
    if (!removing) return;
    setBusy(true);
    setRemoveError(null);
    try {
      await api.delete(`/api/invoices/${removing.id}`);
      notify(`${removing.label} ${removing.invoice_number} removed.`);
      setRemoving(null);
      reload();
    } catch (err) {
      setRemoveError(err instanceof ApiError ? err.message : "Could not remove the invoice.");
    } finally {
      setBusy(false);
    }
  }

  // The chosen columns, then Removed (when shown), Remove (admins) and the open arrow.
  const columnCount = columns.shown.length + 1 + (showRemoved ? 1 : 0) + (admin ? 1 : 0);

  return (
    <>
      <PageHeader title="Invoices" description="SASH India and SASH Inc invoices uploaded from the Orders page, with their lines and the orders they went to."
                  actions={<div className="flex flex-wrap items-center gap-2">
                    <BusinessPicker />
                    {uploader && <Button variant="primary" onClick={() => setUploading(true)}><TruckIcon size={15} />Upload invoice</Button>}
                  </div>} />
      {uploading && <InvoiceUploadPanel onClose={() => setUploading(false)} onSaved={reload} />}
      <div className="mb-5 flex items-center border-b border-line">
        <Tabs active={kind} onChange={(k) => list.setFilter("kind", k)} tabs={[
          { key: "india" as const, label: "SASH India", count: data?.meta.counts.india ?? null },
          { key: "inc" as const, label: "SASH Inc", count: data?.meta.counts.inc ?? null },
        ]} />
      </div>
      <Panel flush>
        <ListToolbar summary={data ? `${formatCount(data.meta.total)} invoice${data.meta.total === 1 ? "" : "s"}` : ""}>
          <SearchInput label="Search invoices" placeholder="Search invoice no., file, PO or part" value={search}
                       onSearch={(v) => { setSearch(v); list.resetPage(); }} className="w-full sm:w-72" />
          <label className="flex items-center gap-2 text-sm text-ink-muted">
            <input type="checkbox" checked={showRemoved} onChange={(e) => list.setFilter("removed", e.target.checked ? "1" : "")}
                   className="h-4 w-4 accent-[var(--color-accent)]" />
            Show removed
          </label>
          <ColumnsMenu {...columns.menu} />
        </ListToolbar>
        {error ? (
          <div className="p-4"><Alert title="Could not load the invoices">{error.message}</Alert></div>
        ) : loading && !data ? (
          <TableSkeleton rows={8} columns={8} />
        ) : data && data.data.length === 0 ? (
          <EmptyState title={filtered ? "No invoices match" : `No ${kind === "india" ? "SASH India" : "SASH Inc"} invoices yet`}
                      description={filtered ? "Try a different search or filter." : "Upload SASH India and SASH Inc invoices from Orders → Actions → Upload invoice."} />
        ) : data && (<>
          <Table minWidth="min-w-[1080px]" stickyHeader>
            <thead>
              <tr>
                {columns.shown.map((c) => columns.head(c, c.sort
                  ? <SortTh key={c.key} label={c.label} sortKey={c.sort} align={c.align} {...sortProps} />
                  : <Th key={c.key} align={c.align}>{c.label}</Th>))}
                {showRemoved && <Th>Removed</Th>}
                {admin && <Th />}
                <Th className="w-10" />
              </tr>
            </thead>
            <tbody>
              {data.data.map((row) => (
                <Fragment key={row.id}>
                  <Row row={row} columns={columns.shown} open={openId === row.id} showRemoved={showRemoved} admin={admin}
                       onToggle={() => setOpenId((id) => (id === row.id ? null : row.id))} onView={() => setViewing(row)}
                       onRemove={() => { setRemoveError(null); setRemoving(row); }} />
                  {openId === row.id && (
                    <tr><td colSpan={columnCount} className="border-b border-neutral-100 bg-subtle/50 px-4 py-3 sm:px-6"><InvoiceLines id={row.id} /></td></tr>
                  )}
                </Fragment>
              ))}
            </tbody>
          </Table>
          <Pagination meta={data.meta} onPage={list.setPage} onPerPage={list.setPerPage} noun="invoices" />
        </>)}
      </Panel>
      {viewing?.file_id != null && !/\.pdf$/i.test(viewing.original_filename) && (
        <ExcelViewer url={`/api/invoices/${viewing.file_id}/sheet`} downloadUrl={`/api/invoices/${viewing.file_id}/download`}
                     title={`${viewing.invoice_number} · ${viewing.original_filename}`} onClose={() => setViewing(null)} />
      )}
      {viewing?.file_id != null && /\.pdf$/i.test(viewing.original_filename) && (
        <PdfViewer url={`/api/invoices/${viewing.file_id}/download?inline=1`} downloadUrl={`/api/invoices/${viewing.file_id}/download`}
                   title={`${viewing.invoice_number} · ${viewing.original_filename}`} onClose={() => setViewing(null)} />
      )}
      {removing && (
        <ConfirmDialog title={`Remove ${removing.label} ${removing.invoice_number}?`} confirmLabel="Remove" busyLabel="Removing…" busy={busy} error={removeError}
                       onConfirm={remove} onCancel={() => setRemoving(null)}>
          Its Quantity is taken back from every order it went to ({removing.kind === "india" ? "no longer dispatched" : "no longer outbound"}). The invoice
          stays in the records as removed; upload it again if needed.
        </ConfirmDialog>
      )}
    </>
  );
}

// One invoice: the chosen columns (the invoice number opens it in a window, as the file does), then Removed, Remove and
// the open arrow. A click elsewhere on the row opens its lines.
function Row({ row, columns, open, showRemoved, admin, onToggle, onView, onRemove }: {
  row: InvoiceListRow; columns: ColumnDef[]; open: boolean; showRemoved: boolean; admin: boolean; onToggle: () => void; onView: () => void; onRemove: () => void;
}) {
  const removed = row.removed_at !== null;
  const unmatched = Number(row.unmatched_qty);
  const badge = KIND_BADGE[row.kind];
  return (
    <tr className={`cursor-pointer hover:bg-subtle/60 ${removed ? "text-ink-muted" : ""}`} onClick={onToggle} aria-expanded={open}>
      {columns.map((c) => {
        switch (c.key) {
          // A removed invoice is no longer looked up by number: its number stays text (its file still opens).
          case "invoice_number": return (
            <Td key={c.key} className="py-2">
              {removed
                ? <span className="block font-medium text-ink-muted line-through">{row.invoice_number}</span>
                : <span className="block"><InvoiceNumberLink number={row.invoice_number} id={row.id} kind={row.kind} /></span>}
              {removed && <span className="block text-xs text-dec">Removed</span>}
            </Td>
          );
          case "kind": return (
            <Td key={c.key}>
              <span className={`inline-flex items-center whitespace-nowrap rounded border px-2.5 py-1 text-xs font-medium leading-none ${badge.className}`} title={row.label}>
                {badge.label}
              </span>
            </Td>
          );
          case "invoice_date": return <Td key={c.key}>{formatDate(row.invoice_date)}</Td>;
          case "file": return <Td key={c.key} className="max-w-72 py-2" onClick={(e) => e.stopPropagation()}><FileCell row={row} onView={onView} /></Td>;
          case "lines": return (
            <Td key={c.key} align="right" className="py-2">
              <span className="block">{formatCount(row.line_count)}</span>
              <span className="block text-xs text-ink-muted">{formatCount(row.parts_count)} part{row.parts_count === 1 ? "" : "s"}</span>
            </Td>
          );
          case "total_qty": return (
            <Td key={c.key} align="right" className="py-2">
              <span className="block font-medium">{formatQty(row.total_qty)}</span>
              {unmatched > 0 && <span className="block text-xs text-tint-amber-ink" title="Quantity of its lines no order row took">{formatQty(row.unmatched_qty)} not matched</span>}
            </Td>
          );
          default: return (
            <Td key={c.key} className="py-2">
              <span className="block">{row.uploaded_by ?? dash}</span>
              <span className="block text-xs text-ink-muted">{formatDateTime(row.created_at)}</span>
            </Td>
          );
        }
      })}
      {showRemoved && (
        <Td className="py-2">
          {removed ? <>
            <span className="block">{row.removed_by ?? dash}</span>
            <span className="block text-xs text-ink-muted">{formatDateTime(row.removed_at)}</span>
          </> : dash}
        </Td>
      )}
      {admin && (
        <Td align="right" onClick={(e) => e.stopPropagation()}>
          {!removed && (
            <button type="button" onClick={onRemove} title="Remove this invoice"
                    className="inline-flex items-center rounded-md p-1.5 text-ink-muted hover:bg-subtle hover:text-dec">
              <TrashIcon size={14} />
            </button>
          )}
        </Td>
      )}
      <Td align="right">
        <ChevronDownIcon size={15} className={`text-ink-muted transition-transform ${open ? "rotate-180" : ""}`} />
      </Td>
    </tr>
  );
}

// The invoice's file: a PDF opens in the PDF viewer, an .xlsx in the Excel viewer; grey when the file is not stored.
function FileCell({ row, onView }: { row: InvoiceListRow; onView: () => void }) {
  const extension = row.original_filename.split(".").pop()?.toUpperCase() ?? "";
  const tag = (
    <span className="ml-1.5 shrink-0 rounded border border-neutral-200 bg-white px-1.5 py-px text-2xs font-semibold text-ink-muted">{extension}</span>
  );
  const name = <span className="min-w-0 truncate">{row.original_filename}</span>;
  const link = "flex max-w-full items-center font-medium text-violet-700 hover:text-violet-900 hover:underline";
  if (row.file_id === null) {
    return <span className="flex max-w-full items-center text-ink-faint" title="This invoice's file is not stored in the app.">{name}{tag}</span>;
  }
  return <button type="button" onClick={onView} title={`Open ${row.original_filename}`} className={link}>{name}{tag}</button>;
}

// An opened invoice: each line (PO, Part, Qty) with the order rows its Qty went to (PO Line, Ship Date, Type, Qty of
// the order's Qty then) and the Qty no order took, with the reason; a part opens its Product summary. Loaded when the row
// is opened; Columns chooses and orders the columns.
function InvoiceLines({ id }: { id: number }) {
  const { data, error } = useApi<{ data: InvoiceDetail }>(`/api/invoices/${id}`);
  const columns = useTableColumns("invoice_lines", LINE_COLUMNS);
  if (error) return <Alert title="Could not load the invoice's lines">{error.message}</Alert>;
  if (!data) return <div className="space-y-2"><Skeleton className="h-4 w-1/3" /><Skeleton className="h-4 w-2/3" /><Skeleton className="h-4 w-1/2" /></div>;
  const invoice = data.data;
  return (
    <div className="space-y-2">
      <div className="flex flex-wrap items-center justify-end gap-2">
        {invoice.exporter && <p className="mr-auto text-xs text-ink-muted">Exporter: {invoice.exporter}</p>}
        <ColumnsMenu {...columns.menu} />
      </div>
      <div className="overflow-hidden rounded-lg border border-line bg-white">
        <Table dense minWidth="min-w-[860px]">
          <thead>
            <tr>{columns.shown.map((c) => columns.head(c, <Th key={c.key} align={c.align}>{c.label}</Th>))}</tr>
          </thead>
          <tbody>
            {invoice.lines.length === 0 ? (
              <tr><Td colSpan={columns.shown.length} className="text-ink-muted">No lines read from this invoice.</Td></tr>
            ) : invoice.lines.map((line) => (
              <tr key={line.index} className="align-top">
                {columns.shown.map((c) => {
                  switch (c.key) {
                    case "index": return <Td key={c.key} className="tabular text-ink-muted">{line.index + 1}</Td>;
                    case "po": return (
                      <Td key={c.key} className="py-2">
                        <span className="block">{line.po_number ?? dash}</span>
                        {line.po_date && <span className="block text-xs text-ink-muted">{formatDate(line.po_date)}</span>}
                      </Td>
                    );
                    case "part": return (
                      <Td key={c.key} className="max-w-56 py-2">
                        <span className="block">{line.part_number ? <RelatedLink kind="part" value={line.part_number} /> : dash}</span>
                        {line.description && <span className="block truncate text-xs text-ink-muted" title={line.description}>{line.description}</span>}
                      </Td>
                    );
                    case "qty": return <Td key={c.key} align="right" className="font-medium">{formatQty(line.qty)}</Td>;
                    case "allocations": return (
                      <Td key={c.key} className="py-2">
                        {line.allocations.length === 0 ? dash : line.allocations.map((a) => (
                          <span key={a.id} className="block text-xs">
                            <span className="font-semibold tabular text-ink">{formatQty(a.qty)}</span>
                            <span className="text-ink-muted">
                              {" → "}{a.manual_order_id !== null ? "Manual order · " : ""}PO Line {a.po_line_number} · ship {formatDate(a.ship_date)} · {a.order_type}
                              {a.order_qty !== null ? ` · Order Quantity ${formatQty(a.order_qty)}` : ""}
                            </span>
                          </span>
                        ))}
                      </Td>
                    );
                    default: return (
                      <Td key={c.key} className="py-2">
                        {line.unmatched_qty === null ? dash : <>
                          <span className="block text-xs font-semibold text-tint-amber-ink">{formatQty(line.unmatched_qty)}</span>
                          {line.reason && <span className="block whitespace-normal text-xs text-ink-muted">{line.reason}</span>}
                        </>}
                      </Td>
                    );
                  }
                })}
              </tr>
            ))}
          </tbody>
        </Table>
      </div>
    </div>
  );
}
