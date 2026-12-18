"use client";

import { Fragment, useState } from "react";
import { api, ApiError } from "@/lib/api";
import { can } from "@/lib/permissions";
import { formatCount, formatDate, formatDateTime, formatQty } from "@/lib/format";
import type { InvoiceDetail, InvoiceKind, InvoiceListRow, InvoicesPage } from "@/lib/types";
import { BusinessPicker } from "@/components/business-switch";
import { ChevronDownIcon, TrashIcon, TruckIcon } from "@/components/icons";
import { InvoiceUploadPanel } from "@/components/orders/invoice-upload-panel";
import { useSession } from "@/components/session";
import { useToast } from "@/components/toast";
import { useApi, useDebounced } from "@/components/use-api";
import { useListQuery } from "@/components/use-list-query";
import { Button } from "@/components/ui/button";
import { ConfirmDialog } from "@/components/ui/confirm-dialog";
import { Alert, EmptyState } from "@/components/ui/feedback";
import { Select } from "@/components/ui/field";
import { ListToolbar } from "@/components/ui/list-toolbar";
import { PageHeader, Panel } from "@/components/ui/panel";
import { PdfViewer } from "@/components/ui/pdf-viewer";
import { ExcelViewer } from "@/components/ui/excel-viewer";
import { SearchInput } from "@/components/ui/search-input";
import { Skeleton, TableSkeleton } from "@/components/ui/skeleton";
import { SortTh } from "@/components/ui/sort-header";
import { Pagination, Table, Td, Th } from "@/components/ui/table";

const dash = <span className="text-neutral-300">—</span>;

// The Type badge: SASH India (dispatched from India) in violet, SASH Inc (delivered to Deere) in green.
const KIND_BADGE: Record<InvoiceKind, { label: string; className: string }> = {
  india: { label: "SASH India", className: "border-violet-200 bg-violet-50 text-violet-700" },
  inc: { label: "SASH Inc", className: "border-inc/20 bg-inc-bg text-inc" },
};

// Invoices: every uploaded SASH India and SASH Inc invoice (.pdf or .xlsx, Orders → Actions → Upload invoice) of the
// business view, newest Invoice Date first. A PDF opens in the viewer, an .xlsx downloads; a row opens to its lines
// (PO, Part, Qty) and the order rows each line's Qty went to. Upload invoice as on the Orders page (the Warehouse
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
  const { data, error, loading, reload } = useApi<InvoicesPage>("/api/invoices", {
    q, kind: list.filters.kind, removed: list.filters.removed, sort: list.sort, direction: list.direction, page: list.page, per_page: list.perPage,
  });
  const sortProps = { sort: list.sort, direction: list.direction, onSort: list.toggleSort };
  const filtered = q !== "" || !!list.filters.kind || showRemoved;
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

  // Invoice, Type, Date, File, Lines, Qty, Uploaded, then Removed (when shown) and Remove (admins).
  const columnCount = 8 + (showRemoved ? 1 : 0) + (admin ? 1 : 0);

  return (
    <>
      <PageHeader title="Invoices" description="SASH India and SASH Inc invoices uploaded from the Orders page, with their lines and the orders they went to."
                  actions={<div className="flex flex-wrap items-center gap-2">
                    <BusinessPicker />
                    {uploader && <Button variant="primary" onClick={() => setUploading(true)}><TruckIcon size={15} />Upload invoice</Button>}
                  </div>} />
      {uploading && <InvoiceUploadPanel onClose={() => setUploading(false)} onSaved={reload} />}
      <Panel flush>
        <ListToolbar summary={data ? `${formatCount(data.meta.total)} invoice${data.meta.total === 1 ? "" : "s"}` : ""}>
          <SearchInput label="Search invoices" placeholder="Search invoice no., file, PO or part" value={search}
                       onSearch={(v) => { setSearch(v); list.resetPage(); }} className="w-full sm:w-72" />
          <Select aria-label="Type" value={list.filters.kind ?? ""} onChange={(e) => list.setFilter("kind", e.target.value)} className="h-9 w-40 text-sm">
            <option value="">All types</option>
            <option value="india">SASH India</option>
            <option value="inc">SASH Inc</option>
          </Select>
          <label className="flex items-center gap-2 text-sm text-ink-muted">
            <input type="checkbox" checked={showRemoved} onChange={(e) => list.setFilter("removed", e.target.checked ? "1" : "")}
                   className="h-4 w-4 accent-[var(--color-accent)]" />
            Show removed
          </label>
        </ListToolbar>
        {error ? (
          <div className="p-4"><Alert title="Could not load the invoices">{error.message}</Alert></div>
        ) : loading && !data ? (
          <TableSkeleton rows={8} columns={8} />
        ) : data && data.data.length === 0 ? (
          <EmptyState title={filtered ? "No invoices match" : "No invoices yet"}
                      description={filtered ? "Try a different search or filter." : "Upload SASH India and SASH Inc invoices from Orders → Actions → Upload invoice."} />
        ) : data && (<>
          <Table minWidth="min-w-[1080px]" stickyHeader>
            <thead>
              <tr>
                <SortTh label="Invoice no." sortKey="invoice_number" {...sortProps} />
                <Th>Type</Th>
                <SortTh label="Date" sortKey="invoice_date" {...sortProps} />
                <Th>File</Th>
                <Th align="right">Lines</Th>
                <SortTh label="Qty" sortKey="total_qty" align="right" {...sortProps} />
                <SortTh label="Uploaded" sortKey="created_at" {...sortProps} />
                {showRemoved && <Th>Removed</Th>}
                {admin && <Th />}
                <Th className="w-10" />
              </tr>
            </thead>
            <tbody>
              {data.data.map((row) => (
                <Fragment key={row.id}>
                  <Row row={row} open={openId === row.id} showRemoved={showRemoved} admin={admin}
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
          Its Qty is taken back from every order it went to ({removing.kind === "india" ? "no longer dispatched" : "no longer outbound"}). The invoice
          stays in the records as removed; upload it again if needed.
        </ConfirmDialog>
      )}
    </>
  );
}

function Row({ row, open, showRemoved, admin, onToggle, onView, onRemove }: {
  row: InvoiceListRow; open: boolean; showRemoved: boolean; admin: boolean; onToggle: () => void; onView: () => void; onRemove: () => void;
}) {
  const removed = row.removed_at !== null;
  const unmatched = Number(row.unmatched_qty);
  const badge = KIND_BADGE[row.kind];
  return (
    <tr className={`cursor-pointer hover:bg-subtle/60 ${removed ? "text-ink-muted" : ""}`} onClick={onToggle} aria-expanded={open}>
      <Td className="py-2">
        <span className={`block font-medium ${removed ? "text-ink-muted line-through" : ""}`}>{row.invoice_number}</span>
        {removed && <span className="block text-xs text-dec">Removed</span>}
      </Td>
      <Td>
        <span className={`inline-flex items-center whitespace-nowrap rounded border px-2.5 py-1 text-xs font-medium leading-none ${badge.className}`} title={row.label}>
          {badge.label}
        </span>
      </Td>
      <Td>{formatDate(row.invoice_date)}</Td>
      <Td className="max-w-72 py-2" onClick={(e) => e.stopPropagation()}><FileCell row={row} onView={onView} /></Td>
      <Td align="right" className="py-2">
        <span className="block">{formatCount(row.line_count)}</span>
        <span className="block text-xs text-ink-muted">{formatCount(row.parts_count)} part{row.parts_count === 1 ? "" : "s"}</span>
      </Td>
      <Td align="right" className="py-2">
        <span className="block font-medium">{formatQty(row.total_qty)}</span>
        {unmatched > 0 && <span className="block text-xs text-tint-amber-ink" title="Qty of its lines no order row took">{formatQty(row.unmatched_qty)} not matched</span>}
      </Td>
      <Td className="py-2">
        <span className="block">{row.uploaded_by ?? dash}</span>
        <span className="block text-xs text-ink-muted">{formatDateTime(row.created_at)}</span>
      </Td>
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
// the order's Qty then) and the Qty no order took, with the reason. Loaded when the row is opened.
function InvoiceLines({ id }: { id: number }) {
  const { data, error } = useApi<{ data: InvoiceDetail }>(`/api/invoices/${id}`);
  if (error) return <Alert title="Could not load the invoice's lines">{error.message}</Alert>;
  if (!data) return <div className="space-y-2"><Skeleton className="h-4 w-1/3" /><Skeleton className="h-4 w-2/3" /><Skeleton className="h-4 w-1/2" /></div>;
  const invoice = data.data;
  return (
    <div className="space-y-2">
      {invoice.exporter && <p className="text-xs text-ink-muted">Exporter: {invoice.exporter}</p>}
      <div className="overflow-hidden rounded-lg border border-line bg-white">
        <Table dense minWidth="min-w-[860px]">
          <thead>
            <tr><Th>#</Th><Th>PO</Th><Th>Part</Th><Th align="right">Qty</Th><Th>Order rows that took the Qty</Th><Th>Not matched</Th></tr>
          </thead>
          <tbody>
            {invoice.lines.length === 0 ? (
              <tr><Td colSpan={6} className="text-ink-muted">No lines read from this invoice.</Td></tr>
            ) : invoice.lines.map((line) => (
              <tr key={line.index} className="align-top">
                <Td className="tabular text-ink-muted">{line.index + 1}</Td>
                <Td className="py-2">
                  <span className="block">{line.po_number ?? dash}</span>
                  {line.po_date && <span className="block text-xs text-ink-muted">{formatDate(line.po_date)}</span>}
                </Td>
                <Td className="max-w-56 py-2">
                  <span className="block font-medium">{line.part_number}</span>
                  {line.description && <span className="block truncate text-xs text-ink-muted" title={line.description}>{line.description}</span>}
                </Td>
                <Td align="right" className="font-medium">{formatQty(line.qty)}</Td>
                <Td className="py-2">
                  {line.allocations.length === 0 ? dash : line.allocations.map((a) => (
                    <span key={a.id} className="block text-xs">
                      <span className="font-semibold tabular text-ink">{formatQty(a.qty)}</span>
                      <span className="text-ink-muted">
                        {" → "}{a.manual_order_id !== null ? "Manual order · " : ""}PO Line {a.po_line_number} · ship {formatDate(a.ship_date)} · {a.order_type}
                        {a.order_qty !== null ? ` · Order Qty ${formatQty(a.order_qty)}` : ""}
                      </span>
                    </span>
                  ))}
                </Td>
                <Td className="py-2">
                  {line.unmatched_qty === null ? dash : <>
                    <span className="block text-xs font-semibold text-tint-amber-ink">{formatQty(line.unmatched_qty)}</span>
                    {line.reason && <span className="block whitespace-normal text-xs text-ink-muted">{line.reason}</span>}
                  </>}
                </Td>
              </tr>
            ))}
          </tbody>
        </Table>
      </div>
    </div>
  );
}
