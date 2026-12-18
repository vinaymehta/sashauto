"use client";

import { useState, type ReactNode } from "react";
import { api, ApiError } from "@/lib/api";
import { formatCount, formatDate, formatDateTime, formatQty } from "@/lib/format";
import type { PageMeta, Paginated, PurchaseIssue, Vendor } from "@/lib/types";
import { AlertIcon, PencilIcon, PlusIcon, TruckIcon } from "../icons";
import { RelatedLink } from "../orders/related-popover";
import { useToast } from "../toast";
import { useApi, useDebounced } from "../use-api";
import { useListQuery } from "../use-list-query";
import { useTableColumns, type ColumnDef } from "../use-table-columns";
import { Badge } from "../ui/badge";
import { Button } from "../ui/button";
import { ColumnsMenu } from "../ui/columns-menu";
import { Alert, EmptyState } from "../ui/feedback";
import { ListToolbar } from "../ui/list-toolbar";
import { Panel } from "../ui/panel";
import { SearchInput } from "../ui/search-input";
import { Sheet } from "../ui/sheet";
import { TableSkeleton } from "../ui/skeleton";
import { Pagination, Table, Td, Th } from "../ui/table";

type Status = PurchaseIssue["status"];
type IssuesPage = { data: PurchaseIssue[]; meta: PageMeta & { counts: Record<Status, number> } };
const STATUS_LABEL: Record<Status, string> = { open: "Open", resolved: "Resolved", dismissed: "Dismissed" };
const KIND_LABEL: Record<PurchaseIssue["reason_kind"], string> = {
  vendor: "Vendor not found", order: "No PO / order", recorded: "Already in", forecast: "Forecast", qty: "No Quantity", received: "Over PO Quantity", columns: "Columns mixed up", other: "Other",
};
const RESOLUTION: Record<string, string> = { linked: "vendor chosen", vendor_created: "vendor added", recorded: "recorded as received" };
const dash = <span className="text-ink-faint">—</span>;
// The columns of the import issues table (Columns chooses and orders them per user), with their widths; Resolved /
// Dismissed (on those tabs) and Action always come last.
const ISSUE_COLUMNS: (ColumnDef & { width?: string })[] = [
  { key: "excel_row", label: "Excel row", width: "w-48" },
  { key: "part", label: "Part", width: "w-40" },
  { key: "vendor", label: "Vendor", width: "w-48" },
  { key: "type", label: "Type", width: "w-40" },
  { key: "problem", label: "Problem" },
];
const FILE_KIND: Record<PurchaseIssue["kind"], string> = { received: "Purchase received", orders: "Vendor PO list" };
// The row's values (PurchaseIssue#row_data) under the file's own column names, in the file's order.
const FILE_FIELDS: Record<PurchaseIssue["kind"], { key: string; label: string; format?: "date" | "qty" | "money" }[]> = {
  received: [
    { key: "received_on", label: "Vendor Invoice Date", format: "date" }, { key: "invoice_number", label: "Vendor Invoice No." },
    { key: "part_number", label: "Part" }, { key: "vendor", label: "Description (vendor)" }, { key: "qty", label: "Quantity", format: "qty" },
    { key: "rate", label: "Rate", format: "money" }, { key: "value", label: "Value", format: "money" },
  ],
  orders: [
    { key: "order_type", label: "Type" }, { key: "po_number", label: "PO Number" }, { key: "po_line_number", label: "PO Line Number" },
    { key: "part_number", label: "Part Number" }, { key: "date", label: "Ship Date", format: "date" }, { key: "vendor", label: "Vendor Name" },
    { key: "issued", label: "PO Quantity Issued", format: "qty" }, { key: "vendor_po", label: "Purchase Order No." },
    { key: "order_date", label: "PO Date", format: "date" },
  ],
};

// Purchase orders → Import issues, as on Products and Vendors: the rows of uploaded vendor PO lists and Purchase
// Received files that were not recorded. Open / Resolved / Dismissed. Clicking a row opens its panel (the data from the
// file and the actions): a row whose vendor was not found can be given a vendor (Choose vendor, or Add as vendor with
// the file's name) and is then recorded; any can be dismissed, a dismissed one reopened.
export function PurchaseIssuesPanel({ canEdit, onChanged }: { canEdit: boolean; onChanged: () => void }) {
  const notify = useToast();
  const list = useListQuery({}, 100);
  const [status, setStatus] = useState<Status>("open");
  const [search, setSearch] = useState("");
  const q = useDebounced(search.trim());
  const { data, error, loading, reload } = useApi<IssuesPage>("/api/purchase_issues", { status, q, page: list.page, per_page: list.perPage });
  const [choosing, setChoosing] = useState<PurchaseIssue | null>(null);
  const [viewing, setViewing] = useState<PurchaseIssue | null>(null);
  const [working, setWorking] = useState<number | null>(null);
  const changed = () => { reload(); onChanged(); };
  const columns = useTableColumns("purchase_issues", ISSUE_COLUMNS);

  async function act(issue: PurchaseIssue, path: string, done: string, body?: object) {
    setWorking(issue.id);
    try {
      await api.post(`/api/purchase_issues/${issue.id}/${path}`, body);
      notify(done);
      changed();
      return true;
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "That did not work.", "error");
      return false;
    } finally {
      setWorking(null);
    }
  }

  // The actions on the issue, at the bottom of its panel (IssuePanel): Choose vendor closes it and opens the vendor
  // picker; Add as vendor, Dismiss and Reopen keep it open while they run and close it once done (open on an error).
  const actionButtons = (issue: PurchaseIssue) => {
    if (!canEdit) return undefined;
    const busy = working === issue.id;
    const thenClose = (action: () => Promise<boolean>) => async () => { if (await action()) setViewing(null); };
    if (issue.status === "dismissed") {
      return <Button size="sm" onClick={thenClose(() => act(issue, "reopen", `Issue on row ${issue.excel_row} reopened.`))} disabled={busy}>{busy ? "Reopening…" : "Reopen"}</Button>;
    }
    if (issue.status !== "open") return undefined;
    return (<>
      {issue.reason_kind === "vendor" && (<>
        <Button size="sm" onClick={() => { setViewing(null); setChoosing(issue); }} disabled={busy}><TruckIcon size={14} className="text-ink-muted" />Choose vendor</Button>
        <Button size="sm" onClick={thenClose(() => act(issue, "create_vendor", `"${issue.vendor}" added as a vendor and the row recorded.`))} disabled={busy}
                title="Add this name as a new vendor and record the row">
          <PlusIcon size={14} className="text-ink-muted" />Add as vendor
        </Button>
      </>)}
      <Button size="sm" variant="ghost" onClick={thenClose(() => act(issue, "dismiss", `Issue on row ${issue.excel_row} dismissed.`))} disabled={busy}>
        {busy ? "Dismissing…" : "Dismiss"}
      </Button>
    </>);
  };

  return (
    <Panel flush>
      <ListToolbar wrap summary={data ? `${formatCount(data.meta.total)} ${STATUS_LABEL[status].toLowerCase()} issue${data.meta.total === 1 ? "" : "s"}` : ""}>
        <div role="radiogroup" aria-label="Status" className="inline-flex rounded-md border border-line bg-subtle p-0.5">
          {(Object.keys(STATUS_LABEL) as Status[]).map((s) => (
            <button key={s} type="button" role="radio" aria-checked={status === s} onClick={() => { setStatus(s); list.resetPage(); }}
                    className={`rounded px-3 py-1 text-sm font-medium transition-colors ${status === s ? "bg-white text-ink shadow-sm" : "text-ink-muted hover:text-ink"}`}>
              {STATUS_LABEL[s]}{data ? <span className="ml-1 text-xs text-ink-faint">{formatCount(data.meta.counts[s])}</span> : null}
            </button>
          ))}
        </div>
        <SearchInput label="Search issues" placeholder="Search part, vendor, PO, invoice or problem" value={search}
                     onSearch={(v) => { setSearch(v); list.resetPage(); }} className="w-full sm:w-72" />
        <ColumnsMenu {...columns.menu} />
      </ListToolbar>
      {error ? (
        <div className="p-4"><Alert title="Could not load the import issues">{error.message}</Alert></div>
      ) : loading && !data ? (
        <TableSkeleton rows={6} columns={6} />
      ) : data && data.data.length === 0 ? (
        <EmptyState title={q ? "No issues match" : status === "open" ? "No open import issues" : `No ${STATUS_LABEL[status].toLowerCase()} issues`}
                    description={q ? "Try a different search." : status === "open" ? "Rows of uploaded vendor PO lists and Purchase Received files that could not be recorded appear here." : undefined} />
      ) : data ? (
        <div className={`transition-opacity duration-200 ${loading ? "opacity-50" : ""}`}>
          {/* The Problem column takes what is left: the minimum width keeps it at least ~22rem wide (narrower screens scroll
              the table sideways) so its text does not wrap into a tall, thin column. */}
          <Table fixed minWidth={status === "open" ? "min-w-[1100px]" : "min-w-[1300px]"} stickyHeader>
            <colgroup>
              {columns.shown.map((c) => <col key={c.key} className={c.width} />)}
              {status !== "open" && <col className="w-52" />}
              <col className="w-24" />
            </colgroup>
            <thead>
              <tr>
                {columns.shown.map((c) => columns.head(c, <Th key={c.key}>{c.label}</Th>))}
                {status !== "open" && <Th>{STATUS_LABEL[status]}</Th>}
                <Th align="right">Action</Th>
              </tr>
            </thead>
            <tbody>
              {data.data.map((issue) => (
                <tr key={issue.id} onClick={() => setViewing(issue)} aria-haspopup="dialog"
                    className="cursor-pointer text-sm leading-5 transition-colors hover:bg-neutral-50">
                  {columns.shown.map((c) => {
                    switch (c.key) {
                      case "excel_row": return (
                        <Td key={c.key} className="py-3 align-top">
                          <span className="block font-semibold text-ink">Row {issue.excel_row ?? "—"}</span>
                          <span className="block truncate text-xs text-ink-muted" title={issue.filename}>{FILE_KIND[issue.kind]} · {issue.filename}</span>
                          <span className="block text-xs text-ink-faint">{formatDateTime(issue.uploaded_at)} · {issue.uploaded_by ?? "—"}</span>
                        </Td>
                      );
                      // The part opens its Product summary (the rest of the row opens the issue).
                      case "part": return (
                        <Td key={c.key} className="py-3 align-top">
                          <span className="block truncate" title={issue.part_number ?? undefined}>{issue.part_number ? <RelatedLink kind="part" value={issue.part_number} /> : dash}</span>
                          {issue.po_number && <span className="block truncate text-xs text-ink-muted">PO {issue.po_number}</span>}
                        </Td>
                      );
                      // The reference of a Purchase received row is the vendor's own invoice (not a SASH one): text.
                      case "vendor": return (
                        <Td key={c.key} className="py-3 align-top">
                          <span className="block truncate font-medium" title={issue.vendor ?? undefined}>{issue.vendor || dash}</span>
                          <span className="block truncate text-xs text-ink-muted" title={issue.reference ?? undefined}>
                            {issue.reference ? `${issue.kind === "received" ? "Invoice" : "PO"} ${issue.reference}` : ""}{issue.qty ? ` · ${formatQty(issue.qty)} pcs` : ""}
                            {issue.date ? ` · ${formatDate(issue.date)}` : ""}
                          </span>
                        </Td>
                      );
                      case "type": return <Td key={c.key} className="py-3 align-top"><Badge tone={issue.reason_kind === "vendor" ? "warn" : "down"}>{KIND_LABEL[issue.reason_kind]}</Badge></Td>;
                      default: return <Td key={c.key} className="whitespace-normal! break-words py-3 align-top text-ink">{issue.reason}</Td>;
                    }
                  })}
                  {status !== "open" && (
                    <Td className="py-3 align-top text-ink-muted">
                      <span className="block">{formatDateTime(issue.resolved_at)}</span>
                      <span className="block text-xs">{issue.resolved_by ?? "—"}{issue.resolution ? ` · ${RESOLUTION[issue.resolution] ?? issue.resolution}` : ""}</span>
                    </Td>
                  )}
                  {/* One icon: opens the issue's panel (the data from the file, the actions on an open issue, Reopen on a dismissed one). */}
                  <Td align="right" className="py-3 align-top" onClick={(e) => e.stopPropagation()}>
                    <button type="button" onClick={() => setViewing(issue)} aria-label={`Open the issue on Excel row ${issue.excel_row}`}
                            title={canEdit && issue.status !== "resolved" ? "Edit: data from the file and actions" : "Data from the file"}
                            className="-my-1.5 inline-flex h-8 w-8 items-center justify-center rounded-md text-neutral-500 transition-colors hover:bg-neutral-100 hover:text-ink">
                      <PencilIcon size={16} />
                    </button>
                  </Td>
                </tr>
              ))}
            </tbody>
          </Table>
          <Pagination meta={data.meta} onPage={list.setPage} onPerPage={list.setPerPage} noun="issues" />
        </div>
      ) : null}
      {viewing && <IssuePanel issue={viewing} onClose={() => setViewing(null)} actions={actionButtons(viewing)} />}
      {choosing && (
        <ChooseVendor issue={choosing} onClose={() => setChoosing(null)}
                      onChoose={async (vendor) => {
                        if (await act(choosing, "link_vendor", `Row ${choosing.excel_row} recorded with ${vendor.name}.`, { vendor_id: vendor.id })) setChoosing(null);
                      }} />
      )}
    </Panel>
  );
}

// Side panel with everything the file had on the issue's row (read-only), as on the Import issues of Products and
// Vendors. `actions`: the issue's action buttons, in the footer.
function IssuePanel({ issue, onClose, actions }: { issue: PurchaseIssue; onClose: () => void; actions?: ReactNode }) {
  const text = (value: string | null | undefined, format?: "date" | "qty" | "money") => {
    if (value === null || value === undefined || value === "") return null;
    if (format === "date") return formatDate(value);
    if (format === "qty") return `${formatQty(value)} pcs`;
    if (format === "money") return formatQty(value);
    return value;
  };
  return (
    <Sheet open onClose={onClose} title={`Excel row ${issue.excel_row ?? "—"}`} description={`${FILE_KIND[issue.kind]} · ${issue.filename}`}
           icon={<AlertIcon size={18} />} footer={actions && <span className="flex flex-wrap justify-end gap-2">{actions}</span>}>
      <div className="space-y-4">
        <Alert tone="warning" title={KIND_LABEL[issue.reason_kind]}><span className="whitespace-pre-line">{issue.reason}</span></Alert>
        {issue.status !== "open" && (
          <p className="rounded-lg border border-line bg-white px-5 py-3 text-sm text-ink shadow-card">
            <b>{STATUS_LABEL[issue.status]}</b> {formatDateTime(issue.resolved_at)} by {issue.resolved_by ?? "—"}
            {issue.resolution ? <span className="text-ink-muted"> · {RESOLUTION[issue.resolution] ?? issue.resolution}</span> : null}
          </p>
        )}
        <section className="overflow-hidden rounded-lg border border-line bg-white shadow-card">
          <h3 className="border-b border-neutral-100 px-5 py-3 text-xs font-semibold uppercase tracking-wider text-ink-muted">Data from the file</h3>
          <dl className="divide-y divide-neutral-100">
            {FILE_FIELDS[issue.kind].map((f) => (
              <div key={f.key} className="grid gap-1 px-5 py-2.5 text-sm sm:grid-cols-[12rem_1fr] sm:gap-4">
                <dt className="text-ink-muted">{f.label}</dt>
                <dd className="whitespace-pre-line break-words text-ink">{text(issue.row_data[f.key], f.format) ?? dash}</dd>
              </div>
            ))}
          </dl>
        </section>
        <p className="text-xs text-ink-muted">
          {issue.business.toUpperCase()} · uploaded {formatDateTime(issue.uploaded_at)} by {issue.uploaded_by ?? "—"}.
        </p>
      </div>
    </Sheet>
  );
}

// Choose vendor: search Vendors and pick the one the file means.
function ChooseVendor({ issue, onClose, onChoose }: { issue: PurchaseIssue; onClose: () => void; onChoose: (vendor: Vendor) => void }) {
  const first = (issue.vendor ?? "").split(/[\s,.(]+/).find((w) => w.length > 2) ?? "";
  const [search, setSearch] = useState(first);
  const q = useDebounced(search.trim());
  const { data, loading } = useApi<Paginated<Vendor>>(q ? "/api/vendors" : null, { q, per_page: 25 });
  return (
    <Sheet open onClose={onClose} title="Choose vendor" icon={<TruckIcon size={18} />}
           description={<>The file says <b>{issue.vendor}</b> (row {issue.excel_row}). Pick the vendor it means: the row is then recorded with it.</>}>
      <SearchInput label="Search vendors" placeholder="Search vendor name" value={search} onSearch={setSearch} className="mb-3 w-full" />
      {!q ? <p className="text-sm text-ink-muted">Type part of the vendor name.</p>
        : loading && !data ? <p className="text-sm text-ink-muted">Searching…</p>
        : data && data.data.length === 0 ? <p className="text-sm text-ink-muted">No vendor matches. Use Add as vendor instead.</p>
        : (
          <ul className="divide-y divide-line rounded-lg border border-line">
            {data?.data.map((v) => (
              <li key={v.id} className="flex items-center justify-between gap-3 px-3 py-2 text-sm">
                <span className="min-w-0 truncate font-medium">{v.name}{v.code ? <span className="ml-2 text-xs text-ink-muted">{v.code}</span> : null}</span>
                <Button size="sm" onClick={() => onChoose(v)}>Choose</Button>
              </li>
            ))}
          </ul>
        )}
    </Sheet>
  );
}

// Open issues, for the tab count.
export function useOpenPurchaseIssues() {
  const { data, reload } = useApi<IssuesPage>("/api/purchase_issues", { status: "open", per_page: 1 });
  return { count: data?.meta.counts.open ?? null, reload };
}
