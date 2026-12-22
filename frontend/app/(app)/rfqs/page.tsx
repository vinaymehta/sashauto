"use client";

import { useEffect, useRef, useState, useSyncExternalStore, type ReactNode } from "react";
import { api, ApiError } from "@/lib/api";
import { formatCount, formatDate, formatDateOnly, formatDateTime, formatQty, todayIst } from "@/lib/format";
import type { Rfq, RfqCommodity, RfqDetail, RfqDumpInfo, RfqEntity, RfqLine, RfqsPage, RfqSyncStatus } from "@/lib/types";
import Link from "next/link";
import { AlertIcon, CalendarIcon, CheckIcon, CloseIcon, DownloadIcon, FileIcon, FileSearchIcon, PlusIcon, RefreshIcon, TableIcon, TrashIcon, UploadIcon } from "@/components/icons";
import { ConfirmDialog } from "@/components/ui/confirm-dialog";
import { Kpi } from "@/components/upload-summary";
import { useToast } from "@/components/toast";
import { useApi, useDebounced } from "@/components/use-api";
import { useListQuery } from "@/components/use-list-query";
import { useTableColumns, type ColumnDef } from "@/components/use-table-columns";
import { Dropdown } from "@/components/orders/orders-menu";
import { RelatedLink } from "@/components/orders/related-popover";
import { SupplierPackButton } from "@/components/rfqs/supplier-pack-button";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Alert, EmptyState, Spinner } from "@/components/ui/feedback";
import { FilterChips, FilterMenu, type FilterGroup, type FilterValues } from "@/components/ui/filter-menu";
import { ColumnsMenu } from "@/components/ui/columns-menu";
import { ListToolbar } from "@/components/ui/list-toolbar";
import { PageHeader, Panel } from "@/components/ui/panel";
import { PdfViewer } from "@/components/ui/pdf-viewer";
import { SearchInput } from "@/components/ui/search-input";
import { Sheet } from "@/components/ui/sheet";
import { TableSkeleton } from "@/components/ui/skeleton";
import { SortTh } from "@/components/ui/sort-header";
import { Pagination, Table, Td, Th } from "@/components/ui/table";
import { Tabs } from "@/components/ui/tabs";

const ENTITIES: { key: RfqEntity; label: string; short: string; code: string }[] = [
  { key: "india", label: "SASH India", short: "India", code: "0000372699" },
  { key: "inc", label: "SASH Autotech Inc (US)", short: "Inc (US)", code: "0000383803" },
];
const SHORT: Record<RfqEntity, string> = { india: "SASH India", inc: "SASH Inc" };
const dash = <span className="text-ink-faint">—</span>;
const SYNC_POLL_MS = 5000;

// The columns of the RFQ table (Columns chooses and orders them per user); `width`: the column's width in the table.
type RfqColumn = ColumnDef & { width?: string };
const RFQ_COLUMNS: RfqColumn[] = [
  { key: "entity", label: "Entity", sort: "entity", width: "w-32" },
  { key: "rfq_number", label: "RFQ No.", sort: "rfq_number", width: "w-32" },
  { key: "description", label: "Description" },
  { key: "parts", label: "Parts", width: "w-36" },
  { key: "part_category", label: "Part category", sort: "part_category", width: "w-44" },
  { key: "due_date", label: "Due date", sort: "due_date", width: "w-36" },
  { key: "quote_submitted", label: "Quote submitted", width: "w-44" },
];

// The columns of an RFQ's parts in its panel (Columns chooses and orders them per user); the tick is always first.
const LINE_COLUMNS: ColumnDef[] = [
  { key: "part", label: "Part" },
  { key: "description", label: "Description" },
  { key: "eau", label: "EAU", align: "right" },
  { key: "moq", label: "MOQ", align: "right" },
  { key: "drawing", label: "Drawing" },
];

// The columns of the Commodity letters table (Columns chooses and orders them per user); Remove is always last.
const COMMODITY_COLUMNS: ColumnDef[] = [
  { key: "letter", label: "Letter" },
  { key: "name", label: "Commodity" },
  { key: "keywords", label: "Words in the description" },
  { key: "used", label: "Parts", align: "right" },
];

// The list filters. Status is applied by the server (it chooses the RFQs loaded); the others pick from the RFQs loaded.
// Part category lists the categories in use (a value is "c:" + the category, encoded, so a comma in it is safe).
function rfqFilters(categories: string[]): FilterGroup[] {
  return [
    { section: "RFQ list", key: "status", label: "Status", defaultValue: "open", options: [
      { value: "open", label: "Open in JDSN" }, { value: "closed", label: "No longer listed" }, { value: "all", label: "All" },
    ] },
    { section: "RFQ list", key: "change", label: "Latest dump", options: [{ value: "new", label: "New in the latest dump" }, { value: "due_changed", label: "Due date changed" }] },
    { section: "Quote", key: "due", label: "Due date", options: [{ value: "soon", label: "Due in 7 days" }, { value: "overdue", label: "Past due, not submitted" }] },
    { section: "Quote", key: "submitted", label: "Quote submitted", options: [{ value: "yes", label: "Submitted" }, { value: "no", label: "Not submitted" }] },
    { section: "Parts", key: "category", label: "Part category", options: [
      { value: "none", label: "No category" }, ...categories.map((c) => ({ value: `c:${encodeURIComponent(c)}`, label: c })),
    ] },
    { section: "Parts", key: "drawing", label: "Drawing", options: [
      { value: "has", label: "All drawings in" }, { value: "missing", label: "A part without drawing" }, { value: "not_read", label: "Drawings not read yet" },
    ] },
  ];
}
const PICK_FILTERS = ["change", "due", "submitted", "category", "drawing"];

const addDays = (day: string, n: number) => {
  const d = new Date(`${day}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
};

// Does an RFQ pass the filters that pick from the loaded list? Several options of one filter: any of them; several
// filters: all of them. Due in 7 days: today to 7 days on, as the "Due in 7 days" card counts.
function matches(rfq: Rfq, f: FilterValues, today: string): boolean {
  const test = (key: string, ok: (value: string) => boolean) => {
    const values = f[key] ? f[key].split(",").filter(Boolean) : [];
    return values.length === 0 || values.some(ok);
  };
  return test("change", (v) => (v === "new" ? rfq.new : rfq.due_changed))
    && test("due", (v) => !!rfq.due_date && (v === "soon" ? rfq.due_date >= today && rfq.due_date <= addDays(today, 7)
      : rfq.due_date < today && !rfq.quote_submitted && rfq.open))
    && test("submitted", (v) => rfq.quote_submitted === (v === "yes"))
    && test("category", (v) => (v === "none" ? !rfq.part_category?.trim() : rfq.part_category?.trim() === decodeURIComponent(v.slice(2))))
    && test("drawing", (v) => (v === "not_read" ? !rfq.details_synced_at
      : !!rfq.details_synced_at && (v === "missing" ? rfq.line_counts.without_drawing > 0 : rfq.line_counts.without_drawing === 0)));
}

// RFQs (SOP "JDSN RFQ Download, RFQ Preparation and Drawing Sanitisation", Part A and the tracker of Part C): every open
// John Deere RFQ of SASH India and SASH Inc from the JDSN RFQ dumps, with Entity, RFQ No., Part Category, Due Date and
// Quote Submitted. RFQs new in the latest dump and changed due dates are highlighted. The Entity dropdown shows one
// entity or both; Filter and Columns work as on the other tables. Sync from JDSN downloads both dumps (the RFQ sync, run
// by hand for now); Upload RFQ dump reads one downloaded by hand. Only users with RFQ access see this page (the menu
// hides it and the server refuses everyone else).
export default function RfqsPage() {
  const notify = useToast();
  const list = useListQuery({}, 100, { key: "due_date", direction: "asc" });
  const [search, setSearch] = useState("");
  const q = useDebounced(search.trim());
  const [entity, setEntity] = useState<RfqEntity | "">("");
  const status = list.filters.status || "open";
  const today = todayIst();
  const { data, error, loading, reload } = useApi<RfqsPage>("/api/rfqs", {
    entity, status, q, sort: list.sort, direction: list.direction, page: list.page, per_page: list.perPage, today,
  });
  const [uploading, setUploading] = useState(false);
  const [letters, setLetters] = useState(false);
  const [viewing, setViewing] = useState<Rfq | null>(null);
  const sync = useRfqSync(reload);
  // The RFQ list, or what went wrong in the last JDSN sync (its own tab, so the list is not pushed down).
  const [tab, setTab] = useState<"rfqs" | "problems">("rfqs");
  const problems = syncProblems(sync);
  const columns = useTableColumns("rfqs", RFQ_COLUMNS);
  const sortProps = { sort: list.sort, direction: list.direction, onSort: list.toggleSort };

  async function save(rfq: Rfq, body: Partial<Pick<Rfq, "part_category" | "quote_submitted">>, done: string) {
    try {
      const res = await api.patch<{ data: Rfq }>(`/api/rfqs/${rfq.id}`, body);
      notify(done);
      if (viewing?.id === rfq.id) setViewing(res.data);
      reload();
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not save.", "error");
    }
  }

  const counts = data?.meta.counts;
  const categories = [...new Set((data?.data ?? []).flatMap((r) => r.part_category?.trim() || []))].sort((a, b) => a.localeCompare(b));
  const filters = rfqFilters(categories);
  const picking = PICK_FILTERS.some((k) => list.filters[k]);
  const rows = data ? (picking ? data.data.filter((r) => matches(r, list.filters, today)) : data.data) : [];
  const filtered = !!(q || entity || picking || status !== "open");
  const clearAll = () => { list.clearFilters(); setSearch(""); };
  // A KPI card shows its RFQs: the open list with only that card's filters.
  const show = (picked: FilterValues) => {
    list.clearFilters();
    Object.entries(picked).forEach(([k, v]) => list.setFilter(k, v));
    setTab("rfqs");
  };
  return (
    <>
      <PageHeader title="RFQs"
                  actions={<>
                    <EntityPicker value={entity} dumps={data?.dumps} onChange={(e) => { setEntity(e); list.resetPage(); }} />
                    <RfqActions entity={entity} onLetters={() => setLetters(true)} onUpload={() => setUploading(true)} />
                    <SyncButton sync={sync} />
                  </>} />
      <SyncStatus sync={sync} problems={problems.length} onShowProblems={() => setTab("problems")} />
      <div className="mb-4 border-b border-line">
        <Tabs active={tab} onChange={setTab} tabs={[
          { key: "rfqs", label: "RFQs", icon: <FileSearchIcon size={15} />, count: counts?.open ?? null },
          { key: "problems", label: "Sync problems", icon: <AlertIcon size={15} />, count: problems.length || null },
        ]} />
      </div>
      {tab === "problems" ? <SyncProblems problems={problems} sync={sync} /> : <>
      {counts && (
        <dl className="mb-5 grid grid-cols-2 gap-4 sm:grid-cols-3 xl:grid-cols-5">
          <Kpi label="Open RFQs" value={formatCount(counts.open)} hint={entity ? SHORT[entity] : "Both entities"} icon={<FileSearchIcon size={16} />}
               tint="violet" onClick={() => show({})} />
          <Kpi label="New in the latest dump" value={formatCount(counts.new)} hint="First listed in the last download" icon={<PlusIcon size={16} />}
               tint="inc" onClick={() => show({ change: "new" })} />
          <Kpi label="Due date changed" value={formatCount(counts.due_changed)} hint="Quote due date moved in the last download" icon={<CalendarIcon size={16} />}
               tint="amber" onClick={() => show({ change: "due_changed" })} />
          <Kpi label="Due in 7 days" value={formatCount(counts.due_soon)} hint="Quote not submitted yet" icon={<AlertIcon size={16} />}
               tint="dec" onClick={() => show({ due: "soon", submitted: "no" })} />
          <Kpi label="RFQs with parts without drawing" value={formatCount(counts.no_drawing)} hint={`${formatCount(counts.no_details)} not read from JDSN yet`} icon={<FileIcon size={16} />}
               tint="aqua" onClick={() => show({ drawing: "missing" })} />
        </dl>
      )}
      <Panel flush>
        <ListToolbar wrap summary={data ? (picking
          ? `${formatCount(rows.length)} of ${formatCount(data.data.length)} RFQs`
          : `${formatCount(data.meta.total)} RFQ${data.meta.total === 1 ? "" : "s"}`) : ""}>
          <SearchInput label="Search RFQs" placeholder="Search RFQ, description, part or category" value={search}
                       onSearch={(v) => { setSearch(v); list.resetPage(); }} className="w-full sm:w-72" />
          <FilterMenu groups={filters} values={list.filters} onChange={list.setFilter} onClear={list.clearFilters} />
          <ColumnsMenu {...columns.menu} />
        </ListToolbar>
        <FilterChips groups={filters} values={list.filters} onChange={list.setFilter} onClear={list.clearFilters} />
        {picking && data && data.meta.total_pages > 1 && (
          <p className="border-b border-line bg-subtle/50 px-6 py-2 text-xs text-ink-muted">
            These filters pick from the {formatCount(data.data.length)} RFQs on this page; the other pages are not included.
          </p>
        )}
        {error ? (
          <div className="p-4"><Alert title="Could not load the RFQs">{error.message}</Alert></div>
        ) : loading && !data ? (
          <TableSkeleton rows={8} columns={columns.shown.length} />
        ) : data && rows.length === 0 ? (
          <EmptyState title={filtered ? "No RFQs match" : "No RFQs yet"}
                      description={filtered ? "Try a different search or clear the filters." : "Sync from JDSN, or upload the RFQ list downloaded from JDSN (Quote Search → By RFQ → Table Options → Excel Download)."}
                      action={filtered ? <Button size="sm" onClick={() => { clearAll(); setEntity(""); }}>Clear search and filters</Button> : undefined} />
        ) : data ? (
          <div className={`transition-opacity duration-200 ${loading ? "opacity-50" : ""}`}>
            {/* Fits a 1440px screen with the menu open; narrower screens scroll the table sideways inside its card. */}
            <Table fixed minWidth="min-w-[1140px]" stickyHeader>
              <colgroup>{columns.shown.map((c) => <col key={c.key} className={c.width} />)}</colgroup>
              <thead>
                <tr>
                  {columns.shown.map((c) => columns.head(c, c.sort
                    ? <SortTh key={c.key} label={c.label} sortKey={c.sort} {...sortProps} />
                    : <Th key={c.key}>{c.label}</Th>))}
                </tr>
              </thead>
              <tbody>
                {rows.map((rfq) => (
                  <Row key={rfq.id} rfq={rfq} columns={columns.shown} onOpen={() => setViewing(rfq)} onSave={save} />
                ))}
              </tbody>
            </Table>
            <Pagination meta={data.meta} onPage={list.setPage} onPerPage={list.setPerPage} noun="RFQs" />
          </div>
        ) : null}
      </Panel>
      </>}
      {uploading && <UploadSheet onClose={() => setUploading(false)} onDone={reload} />}
      {letters && <CommoditySheet onClose={() => setLetters(false)} />}
      {viewing && <RfqPanel rfq={viewing} sync={sync} onClose={() => setViewing(null)} onSave={save} onChanged={reload} />}
    </>
  );
}

// "Entity" dropdown in the page header, styled as the Business picker: All (both), SASH India or SASH Inc. Each
// entity shows its supplier code and when its last RFQ list was read.
function EntityPicker({ value, dumps, onChange }: {
  value: RfqEntity | ""; dumps?: Record<RfqEntity, RfqDumpInfo | null>; onChange: (entity: RfqEntity | "") => void;
}) {
  const choices: { key: RfqEntity | ""; label: string; hint: string }[] = [
    { key: "", label: "All", hint: "SASH India and SASH Inc together" },
    ...ENTITIES.map((e) => ({ key: e.key, label: SHORT[e.key], hint: `Supplier ${e.code}` })),
  ];
  return (
    <Dropdown width="w-80" label={<><span className="text-ink-muted">Entity</span><span className="font-semibold text-ink">{value ? SHORT[value] : "All"}</span></>}>
      {(close) => (
        <div className="py-1">
          {choices.map((c) => {
            const d = c.key ? dumps?.[c.key] : null;
            return (
              <button key={c.key || "all"} type="button" role="menuitemradio" aria-checked={value === c.key}
                      onClick={() => { close(); if (value !== c.key) onChange(c.key); }}
                      className={`flex w-full items-center justify-between gap-3 px-4 py-2.5 text-left text-sm transition-colors hover:bg-neutral-50 ${value === c.key ? "font-semibold text-ink" : "text-ink-muted"}`}>
                <span className="min-w-0">
                  <span className="block">{c.label}<span className="ml-2 text-xs font-normal text-ink-faint">{c.hint}</span></span>
                  {c.key && <span className="block text-xs font-normal text-ink-faint">{d ? `Last list ${formatDateTime(d.created_at)}` : "No RFQ list yet"}</span>}
                </span>
                {value === c.key && <CheckIcon size={14} className="shrink-0 text-ink" />}
              </button>
            );
          })}
        </div>
      )}
    </Dropdown>
  );
}

// One RFQ, its cells in the columns the user shows. New in the latest dump: green; due date changed: amber (the old
// date struck through). Part category is typed in place (saved when the box is left); Quote submitted is a Y / N switch.
// Clicking elsewhere on the row opens its panel.
function Row({ rfq, columns, onOpen, onSave }: {
  rfq: Rfq; columns: RfqColumn[]; onOpen: () => void; onSave: (rfq: Rfq, body: object, done: string) => void;
}) {
  const today = todayIst();
  const overdue = !!rfq.due_date && rfq.due_date < today && !rfq.quote_submitted && rfq.open;
  const tint = !rfq.open ? "opacity-60" : rfq.new ? "bg-inc-bg/40" : rfq.due_changed ? "bg-tint-amber/40" : "";
  const cell = (key: string): ReactNode => {
    switch (key) {
      case "entity":
        return (
          <Td key={key} className="py-3 align-top">
            <span className="block font-medium text-ink">{SHORT[rfq.entity]}</span>
            <span className="block text-xs text-ink-faint">{ENTITIES.find((e) => e.key === rfq.entity)?.code}</span>
          </Td>
        );
      case "rfq_number":
        return (
          <Td key={key} className="py-3 align-top">
            <span className="block font-semibold text-ink">{rfq.rfq_number}</span>
            <span className="mt-1 flex flex-wrap gap-1">
              {rfq.new && <Badge tone="up">New</Badge>}
              {!rfq.open && <Badge>No longer listed</Badge>}
            </span>
          </Td>
        );
      case "description":
        return (
          <Td key={key} className="whitespace-normal! py-3 align-top">
            <span className="line-clamp-2 break-words text-ink" title={rfq.description ?? undefined}>{rfq.description || dash}</span>
            {rfq.program && <span className="block truncate text-xs text-ink-muted">{rfq.program}</span>}
          </Td>
        );
      case "parts":
        return (
          <Td key={key} className="py-3 align-top">
            <PartCount rfq={rfq} />
            {!rfq.details_synced_at ? <span className="block text-xs text-ink-faint">Drawings not read yet</span>
              : rfq.line_counts.without_drawing > 0 ? (
                <span className="block text-xs font-medium text-dec">
                  {formatCount(rfq.line_counts.without_drawing)} without drawing{rfq.line_counts.requested ? ` · ${formatCount(rfq.line_counts.requested)} requested` : ""}
                </span>
              ) : <span className="block text-xs text-inc">All drawings in</span>}
          </Td>
        );
      case "part_category":
        return (
          <Td key={key} className="py-2 align-top" onClick={(e) => e.stopPropagation()}>
            <CategoryInput key={rfq.part_category ?? ""} rfq={rfq} onSave={onSave} />
          </Td>
        );
      case "due_date":
        return (
          <Td key={key} className="py-3 align-top">
            <span className={`block font-medium ${overdue ? "text-dec" : "text-ink"}`}>{rfq.due_date ? formatDate(rfq.due_date) : dash}</span>
            {rfq.due_changed && rfq.previous_due_date && (
              <span className="mt-0.5 flex flex-wrap items-center gap-1 text-xs">
                <span className="text-ink-faint line-through">{formatDate(rfq.previous_due_date)}</span>
                <Badge tone="warn">Changed</Badge>
              </span>
            )}
            {overdue && <span className="block text-xs text-dec">Past due</span>}
          </Td>
        );
      default:
        return (
          <Td key={key} className="py-2 align-top" onClick={(e) => e.stopPropagation()}>
            <SubmittedSwitch rfq={rfq} onSave={onSave} />
          </Td>
        );
    }
  };
  return (
    <tr onClick={onOpen} aria-haspopup="dialog" className={`cursor-pointer text-sm transition-colors hover:bg-neutral-50 ${tint}`}>
      {columns.map((c) => cell(c.key))}
    </tr>
  );
}

function CategoryInput({ rfq, onSave }: { rfq: Rfq; onSave: (rfq: Rfq, body: object, done: string) => void }) {
  // Rendered with key = the saved category, so a change from elsewhere (the panel, a reload) starts it afresh.
  const [value, setValue] = useState(rfq.part_category ?? "");
  const commit = () => {
    const next = value.trim();
    if (next === (rfq.part_category ?? "")) return;
    onSave(rfq, { part_category: next }, next ? `RFQ ${rfq.rfq_number}: part category ${next}.` : `RFQ ${rfq.rfq_number}: part category cleared.`);
  };
  return (
    <input value={value} onChange={(e) => setValue(e.target.value)} onBlur={commit} onKeyDown={(e) => { if (e.key === "Enter") e.currentTarget.blur(); }}
           maxLength={100} placeholder="e.g. Sweeps" aria-label={`Part category of RFQ ${rfq.rfq_number}`}
           className="h-8 w-full rounded-md border border-transparent bg-transparent px-2 text-sm hover:border-neutral-300 focus:border-neutral-400 focus:bg-white focus:outline-none" />
  );
}

function SubmittedSwitch({ rfq, onSave }: { rfq: Rfq; onSave: (rfq: Rfq, body: object, done: string) => void }) {
  const set = (value: boolean) => {
    if (value === rfq.quote_submitted) return;
    onSave(rfq, { quote_submitted: value }, `RFQ ${rfq.rfq_number}: quote ${value ? "submitted" : "not submitted"}.`);
  };
  return (
    <div>
      <div role="radiogroup" aria-label={`Quote submitted for RFQ ${rfq.rfq_number}`} className="inline-flex rounded-md border border-line bg-subtle p-0.5">
        {([true, false] as const).map((v) => (
          <button key={String(v)} type="button" role="radio" aria-checked={rfq.quote_submitted === v} onClick={() => set(v)}
                  className={`w-9 rounded px-2 py-0.5 text-sm font-semibold transition-colors ${
                    rfq.quote_submitted === v ? (v ? "bg-inc text-white shadow-sm" : "bg-white text-ink shadow-sm") : "text-ink-muted hover:text-ink"}`}>
            {v ? "Y" : "N"}
          </button>
        ))}
      </div>
      {rfq.quote_submitted && rfq.quote_submitted_at && (
        <span className="mt-0.5 block truncate text-xs text-ink-faint" title={`${formatDateTime(rfq.quote_submitted_at)} · ${rfq.quote_submitted_by ?? ""}`}>
          {formatDateOnly(rfq.quote_submitted_at)} · {rfq.quote_submitted_by ?? "—"}
        </span>
      )}
    </div>
  );
}

// Actions menu (as on the Orders page): Commodity letters, Upload RFQ dump, and Download RFQs folder — the SOP's whole
// RFQ folder tree as one ZIP (built by the server): the Master Working of every open RFQ, both entities' latest dumps,
// and a folder per open RFQ under "John Deere (JDSN)" (only the picked entity's RFQs when one is picked).
const menuItem = "flex w-full items-center gap-2 px-4 py-2.5 text-left text-base text-ink transition-colors hover:bg-canvas";

function RfqActions({ entity, onLetters, onUpload }: { entity: RfqEntity | ""; onLetters: () => void; onUpload: () => void }) {
  return (
    <Dropdown label="Actions" width="w-72">
      {(close) => (
        <div className="py-1">
          <button role="menuitem" type="button" onClick={() => { close(); onLetters(); }} className={menuItem}
                  title="The letters new SASH part numbers are built with">
            <TableIcon size={16} className="text-ink-muted" />Commodity letters
          </button>
          <button role="menuitem" type="button" onClick={() => { close(); onUpload(); }} className={menuItem}>
            <UploadIcon size={16} className="text-ink-muted" />Upload RFQ dump
          </button>
          <a role="menuitem" href={`/api/rfqs/folder${entity ? `?entity=${entity}` : ""}`} download onClick={close} className={menuItem}
             title={`Master Working, latest RFQ dumps and a folder per open RFQ${entity ? ` of ${SHORT[entity]}` : ""}, as in the SOP`}>
            <DownloadIcon size={16} className="text-ink-muted" />Download RFQs folder (ZIP)
          </a>
        </div>
      )}
    </Dropdown>
  );
}

// Sync from JDSN: downloads both entities' RFQ lists (the RFQ sync). Disabled while a sync runs.
function SyncButton({ sync }: { sync: RfqSyncState }) {
  const notify = useToast();
  const [starting, setStarting] = useState(false);
  async function run() {
    setStarting(true);
    try {
      await api.post("/api/rfqs/sync", {});
      notify("Sync started: the RFQ lists of SASH India and SASH Inc are downloaded from JDSN.");
      sync.reload();
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not start the sync.", "error");
    } finally {
      setStarting(false);
    }
  }
  return (
    <Button variant="primary" onClick={run} disabled={starting || sync.busy}>
      <RefreshIcon size={15} className={sync.busy ? "animate-spin" : ""} />{sync.busy ? "Syncing…" : "Sync from JDSN"}
    </Button>
  );
}

type RfqSyncState = ReturnType<typeof useRfqSync>;

// The RFQ sync's status, polled while it runs. `onFinished`: called once when a run ends (to reload the list).
function useRfqSync(onFinished?: () => void) {
  const { data, reload } = useApi<{ data: RfqSyncStatus }>("/api/rfqs/sync");
  const status = data?.data;
  const busy = !!status && (status.state === "queued" || status.state === "running");
  const wasBusy = useRef(false);
  useEffect(() => {
    if (!busy && !status?.otp) return;
    const timer = setInterval(reload, SYNC_POLL_MS);
    return () => clearInterval(timer);
  }, [busy, status?.otp, reload]);
  useEffect(() => {
    if (wasBusy.current && !busy) onFinished?.();
    wasBusy.current = busy;
  }, [busy, onFinished]);
  return { status, busy, reload };
}

// What went wrong in the last JDSN sync (none while one runs): the sync itself, an entity's list, each RFQ not read.
type SyncProblem = { key: string; title: string; message?: string | null; tone: "error" | "info" };
function syncProblems({ status, busy }: RfqSyncState): SyncProblem[] {
  if (!status || busy) return [];
  const out: SyncProblem[] = [];
  if (status.state === "failed") out.push({ key: "sync", title: "The last JDSN sync failed", message: status.error, tone: "error" });
  status.results?.filter((r) => r.status === "failed").forEach((r) => out.push({ key: `list-${r.entity}`, title: `${SHORT[r.entity]}: RFQ list not downloaded`, message: r.message, tone: "error" }));
  // An RFQ whose every line SASH already answered No Quote shows Deere an empty grid: not a problem, nothing to read.
  status.details?.filter((d) => d.status !== "read" && !/no quote lines|^No Quote:/.test(d.message ?? "")).forEach((d) => out.push({
    key: `rfq-${d.entity}-${d.rfq_number}`, tone: d.status === "skipped" ? "info" : "error", message: d.message,
    title: `RFQ ${d.rfq_number} (${SHORT[d.entity]}): ${d.status === "skipped" ? "not read this time" : "parts and drawings not read"}`,
  }));
  return out;
}

// The Sync problems tab: when the last sync ran and each problem with JDSN's message. A later sync that reads an RFQ
// clears its line.
function SyncProblems({ problems, sync }: { problems: SyncProblem[]; sync: RfqSyncState }) {
  const status = sync.status;
  if (problems.length === 0) {
    return <Panel><EmptyState title="No sync problems" description={sync.busy ? "A JDSN sync is running." : "The last JDSN sync had no problems."} /></Panel>;
  }
  return (
    <Panel title="Problems in the last JDSN sync"
           description={status ? `Started ${formatDateTime(status.started_at)}${status.by ? ` by ${status.by}` : ""} · ended ${formatDateTime(status.finished_at)}. The next sync tries these again.` : undefined}>
      <ul className="space-y-2">
        {problems.map((p) => <li key={p.key}><Alert tone={p.tone} title={p.title}>{p.message}</Alert></li>)}
      </ul>
    </Panel>
  );
}

// Under the header, only while there is something to say: the sync running (with the SMS OTP box when Deere asks for
// it) or that the last sync failed or had problems (with a link to the Sync problems tab). The failed/problems line can
// be closed: it stays hidden for that sync (remembered in the browser) and shows again when a later sync has problems.
const DISMISSED_SYNC_KEY = "rfqs.dismissed_sync_problems";
const DISMISSED_SYNC_EVENT = "rfqs:dismissed-sync";
const subscribeDismissed = (onChange: () => void) => {
  window.addEventListener("storage", onChange);
  window.addEventListener(DISMISSED_SYNC_EVENT, onChange);
  return () => {
    window.removeEventListener("storage", onChange);
    window.removeEventListener(DISMISSED_SYNC_EVENT, onChange);
  };
};
const getDismissed = () => window.localStorage.getItem(DISMISSED_SYNC_KEY);

function SyncStatus({ sync, problems, onShowProblems }: { sync: RfqSyncState; problems: number; onShowProblems: () => void }) {
  const { status, busy, reload } = sync;
  const dismissed = useSyncExternalStore(subscribeDismissed, getDismissed, () => null);
  const syncId = status?.finished_at ?? null;
  const problemsShown = !!status && !busy && problems > 0 && !(syncId && dismissed === syncId);
  if (!status || !(busy || status.otp || problemsShown)) return null;
  const dismiss = () => {
    if (!syncId) return;
    window.localStorage.setItem(DISMISSED_SYNC_KEY, syncId);
    window.dispatchEvent(new Event(DISMISSED_SYNC_EVENT));
  };
  return (
    <section className="mb-5 rounded-xl border border-line bg-white px-4 py-3 shadow-card sm:px-5">
      {busy && !status.otp && (
        <p className="flex items-center gap-2 text-sm text-ink"><Spinner className="h-4 w-4" />
          {status.state === "queued" ? "Sync queued…"
            : `${status.step ?? (status.scope === "details" ? "Reading RFQs from JDSN" : "Downloading the RFQ lists from JDSN")} (started ${formatDateTime(status.started_at)}${status.by ? ` by ${status.by}` : ""})…`}
        </p>
      )}
      {status.otp && <OtpBox otp={status.otp} onSent={reload} />}
      {problemsShown && (
        <div className="flex items-start gap-2">
          <p className="flex min-w-0 flex-1 flex-wrap items-center gap-x-2 gap-y-1 text-sm text-ink">
            <AlertIcon size={15} className="text-dec" />
            {status.state === "failed" ? "The last JDSN sync failed" : "The last JDSN sync had problems"}
            <span className="text-ink-muted">({formatCount(problems)} item{problems === 1 ? "" : "s"}, {formatDateTime(status.finished_at)})</span>
            <button type="button" onClick={onShowProblems} className="font-medium text-accent hover:underline">See sync problems</button>
          </p>
          {syncId && (
            <button type="button" onClick={dismiss} aria-label="Close" title="Close"
                    className="-my-1 shrink-0 rounded-md p-1 text-ink-muted transition-colors hover:bg-subtle hover:text-ink">
              <CloseIcon size={15} />
            </button>
          )}
        </div>
      )}
    </section>
  );
}

function OtpBox({ otp, onSent }: { otp: NonNullable<RfqSyncStatus["otp"]>; onSent: () => void }) {
  const notify = useToast();
  const [code, setCode] = useState("");
  const [busy, setBusy] = useState(false);
  async function send() {
    setBusy(true);
    try {
      await api.post("/api/rfqs/sync/otp", { code });
      notify("Code sent to Deere.");
      setCode("");
      onSent();
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not send the code.", "error");
    } finally {
      setBusy(false);
    }
  }
  if (otp.status === "submitted") return <p className="flex items-center gap-2 text-sm text-ink"><Spinner className="h-4 w-4" />Checking the code with Deere…</p>;
  return (
    <form onSubmit={(e) => { e.preventDefault(); void send(); }} className="flex flex-wrap items-center gap-2">
      <span className="text-sm text-ink">{otp.message || "Deere sent an SMS code. Enter it to continue the sync."}</span>
      <input value={code} onChange={(e) => setCode(e.target.value)} inputMode="numeric" autoComplete="one-time-code" placeholder="SMS code" aria-label="SMS code"
             className="h-9 w-32 rounded-md border border-neutral-300 px-2.5 text-sm" />
      <Button type="submit" variant="primary" size="sm" disabled={busy || !code.trim()}>{busy ? "Sending…" : "Send code"}</Button>
    </form>
  );
}

// Upload RFQ dump: one entity's RFQ list, downloaded from JDSN by hand.
function UploadSheet({ onClose, onDone }: { onClose: () => void; onDone: () => void }) {
  const notify = useToast();
  const file = useRef<HTMLInputElement>(null);
  const [entity, setEntity] = useState<RfqEntity | "">("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  async function upload(chosen: File | undefined) {
    if (file.current) file.current.value = "";
    if (!chosen || !entity) return;
    setBusy(true);
    setError(null);
    const form = new FormData();
    form.append("file", chosen);
    form.append("entity", entity);
    try {
      const { data } = await api.post<{ data: RfqDumpInfo }>("/api/rfqs/import", form);
      notify(`${SHORT[entity]}: ${formatCount(data.rfqs)} RFQs read, ${formatCount(data.new)} new, ${formatCount(data.due_changed)} due date changed, ${formatCount(data.closed)} no longer listed.`);
      onDone();
      onClose();
    } catch (err) {
      setError(err instanceof ApiError ? err.message : "The upload failed.");
    } finally {
      setBusy(false);
    }
  }
  return (
    <Sheet open onClose={onClose} title="Upload RFQ dump" icon={<UploadIcon size={18} />}
           description="The RFQ list of one entity, downloaded from JDSN: Quote Search → By RFQ → Supplier → Search → Table Options → Excel Download."
           footer={<>
             <Button variant="ghost" onClick={onClose} disabled={busy}>Close</Button>
             <Button variant="primary" onClick={() => file.current?.click()} disabled={busy || !entity}
                     title={entity ? undefined : "Choose the entity first"}>
               <UploadIcon size={15} />{busy ? "Uploading…" : "Choose .xlsx file"}
             </Button>
           </>}>
      <input ref={file} type="file" accept=".xlsx" hidden onChange={(e) => upload(e.target.files?.[0])} />
      {error && <div className="mb-4"><Alert>{error}</Alert></div>}
      <fieldset className="space-y-2">
        <legend className="mb-2 text-sm font-medium text-ink">Whose RFQ list is it?</legend>
        {ENTITIES.map((e) => (
          <label key={e.key} className={`flex cursor-pointer items-center gap-3 rounded-lg border px-4 py-3 text-sm ${entity === e.key ? "border-accent bg-accent/5" : "border-line"}`}>
            <input type="radio" name="entity" value={e.key} checked={entity === e.key} onChange={() => setEntity(e.key)} className="accent-[var(--color-accent)]" />
            <span><span className="block font-medium text-ink">{e.label}</span><span className="block text-xs text-ink-muted">Supplier {e.code}</span></span>
          </label>
        ))}
      </fieldset>
      <div className="mt-4 space-y-2 text-sm text-ink-muted">
        <p>RFQs not in the list yet are marked New; a changed Quote Due Date keeps the old date; open RFQs this list no longer has are closed.</p>
        <p>Part category and Quote submitted are never changed by an upload.</p>
      </div>
    </Sheet>
  );
}

// Side panel of one RFQ: the tracker columns, its parts as JDSN lists them (quote lines, SOP Part B) with their Deere
// drawings, and everything the dump had on its row. Get details from JDSN reads the RFQ now. Parts without drawing can
// be ticked for the SOP's "no drawing" comment: after a confirmation that shows the exact text, the sync posts it in
// JDSN (the only thing ever written there) and the part shows "Drawing requested on <date>". A part opens its Product
// summary; Columns chooses and orders the parts' columns.
function RfqPanel({ rfq, sync, onClose, onSave, onChanged }: {
  rfq: Rfq; sync: RfqSyncState; onClose: () => void; onSave: (rfq: Rfq, body: object, done: string) => void; onChanged: () => void;
}) {
  const notify = useToast();
  const { data, error, reload } = useApi<{ data: RfqDetail }>(`/api/rfqs/${rfq.id}`);
  const detail = data?.data;
  // A sync that ends may have read this RFQ: load it again.
  const finished = sync.status?.finished_at;
  useEffect(() => { reload(); }, [finished, reload]);
  const [picked, setPicked] = useState<number[]>([]);
  const [confirming, setConfirming] = useState(false);
  const [busy, setBusy] = useState<string | null>(null);
  const [confirmError, setConfirmError] = useState<string | null>(null);
  const requestable = (detail?.lines ?? []).filter((l) => l.drawing_status === "none" && (l.comment_status === null || l.comment_status === "failed"));
  const chosen = requestable.filter((l) => picked.includes(l.id));
  const columns = useTableColumns("rfq_lines", LINE_COLUMNS);

  async function getDetails() {
    setBusy("details");
    try {
      await api.post(`/api/rfqs/${rfq.id}/details`, {});
      notify(`Reading RFQ ${rfq.rfq_number} from JDSN: its parts and drawings.`);
      sync.reload();
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not start.", "error");
    } finally {
      setBusy(null);
    }
  }

  async function requestDrawings() {
    setBusy("request");
    setConfirmError(null);
    try {
      const res = await api.post<{ data: RfqDetail; queued: number; started: boolean }>(`/api/rfqs/${rfq.id}/request_drawing`, { line_ids: chosen.map((l) => l.id) });
      notify(res.started ? `Confirmed for ${res.queued} part${res.queued === 1 ? "" : "s"}: the sync is posting the comment in JDSN now.`
        : `Confirmed for ${res.queued} part${res.queued === 1 ? "" : "s"}: a sync is running, so the comment is posted on the next JDSN run.`);
      setConfirming(false);
      setPicked([]);
      reload();
      sync.reload();
      onChanged();
    } catch (err) {
      setConfirmError(err instanceof ApiError ? err.message : "Could not confirm.");
    } finally {
      setBusy(null);
    }
  }

  async function takeBack(line: RfqLine) {
    try {
      await api.post(`/api/rfqs/${rfq.id}/cancel_request`, { line_id: line.id });
      notify(`Comment on ${line.part_number ?? line.quote_number} taken back.`);
      reload();
      onChanged();
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not take it back.", "error");
    }
  }

  const facts: [string, ReactNode][] = [
    ["Entity", `${rfq.entity_label} · ${ENTITIES.find((e) => e.key === rfq.entity)?.code}`],
    ["Program", rfq.program || dash],
    ["Due date", rfq.due_date ? <>{formatDate(rfq.due_date)}{rfq.previous_due_date && <span className="ml-2 text-xs text-ink-muted">was {formatDate(rfq.previous_due_date)} (changed {formatDateTime(rfq.due_date_changed_at)})</span>}</> : dash],
    ["Unit(s)", rfq.units || dash],
    ["Type · purpose", [rfq.rfq_type, rfq.request_purpose].filter(Boolean).join(" · ") || dash],
    ["In the RFQ list", rfq.open ? `Open, since ${formatDateTime(rfq.first_seen_at)}` : `No longer listed since ${formatDateTime(rfq.closed_at)}`],
  ];
  return (
    <Sheet open wide onClose={onClose} title={`RFQ ${rfq.rfq_number}`} description={rfq.description ?? undefined} icon={<FileSearchIcon size={18} />}
           footer={<>
             <span className="mr-auto flex flex-wrap items-center gap-x-4 gap-y-1">
               {detail && detail.lines.length > 0 && (
                 <Link href={`/rfqs/${rfq.id}`} className="inline-flex items-center gap-1.5 text-sm font-medium text-accent hover:underline">
                   <TableIcon size={14} />Working sheet
                 </Link>
               )}
               {detail?.line_items_file && (
                 <a href={`/api/rfqs/${rfq.id}/line_items`} className="inline-flex items-center gap-1.5 text-sm font-medium text-accent hover:underline">
                   <DownloadIcon size={14} />Quote Line Items (.xlsx)
                 </a>
               )}
             </span>
             <Button onClick={getDetails} disabled={!!busy || sync.busy} title={sync.busy ? "A JDSN sync is running" : "Read this RFQ's parts and drawings from JDSN now"}>
               <RefreshIcon size={15} className={sync.busy ? "animate-spin text-ink-muted" : "text-ink-muted"} />
               {sync.busy ? "JDSN sync running…" : detail?.details_synced_at ? "Read again from JDSN" : "Get details from JDSN"}
             </Button>
           </>}>
      <div className="space-y-4">
        {(rfq.new || rfq.due_changed) && (
          <Alert tone="info" title={rfq.new ? "New in the latest dump" : "Due date changed in the latest dump"}>
            {rfq.new ? "JDSN listed this RFQ for the first time (or again) in the last download." : `The Quote Due Date moved from ${formatDate(rfq.previous_due_date)} to ${formatDate(rfq.due_date)}.`}
          </Alert>
        )}
        <section className="overflow-hidden rounded-lg border border-line bg-white shadow-card">
          <dl className="divide-y divide-neutral-100">
            {facts.map(([label, value]) => (
              <div key={label} className="grid gap-1 px-5 py-2.5 text-sm sm:grid-cols-[10rem_1fr] sm:gap-4">
                <dt className="text-ink-muted">{label}</dt><dd className="break-words text-ink">{value}</dd>
              </div>
            ))}
            <div className="grid items-center gap-1 px-5 py-2 text-sm sm:grid-cols-[10rem_1fr] sm:gap-4">
              <dt className="text-ink-muted">Part category</dt><dd><CategoryInput key={rfq.part_category ?? ""} rfq={rfq} onSave={onSave} /></dd>
            </div>
            <div className="grid items-center gap-1 px-5 py-2 text-sm sm:grid-cols-[10rem_1fr] sm:gap-4">
              <dt className="text-ink-muted">Quote submitted</dt><dd><SubmittedSwitch rfq={rfq} onSave={onSave} /></dd>
            </div>
          </dl>
        </section>

        {/* The two packs (built by the server): the Supplier pack (only the sanitised drawings, by SASH PN: what may go to a
            supplier) and the internal RFQ pack (the SOP's whole RFQs folder tree with only this RFQ's folder, Deere's
            files under INTERNAL). */}
        <section className="flex flex-wrap items-center justify-between gap-3 rounded-lg border border-line bg-white px-5 py-3 shadow-card">
          <div className="min-w-0">
            <p className="text-sm font-medium text-ink">Supplier pack</p>
            <p className="text-xs text-ink-muted">Only the sanitised drawings, named by SASH PN: the one file that may go to a supplier</p>
          </div>
          <SupplierPackButton rfqId={rfq.id} size="sm" />
        </section>
        <section className="flex flex-wrap items-center justify-between gap-3 rounded-lg border border-line bg-white px-5 py-3 shadow-card">
          <div className="min-w-0">
            <p className="text-sm font-medium text-ink">RFQ pack <span className="font-normal text-dec">· internal only, never to a supplier</span></p>
            <p className="text-xs text-ink-muted">The SOP&apos;s RFQs folder for this RFQ: 03 Sanitised, and under INTERNAL the Master Working, RFQ dumps, Quote Line Items, Working Sheet, 01 Deere Original and 02 JD Standards</p>
          </div>
          <a href={`/api/rfqs/${rfq.id}/pack`} download
             className="inline-flex h-8 items-center gap-1.5 rounded-md border border-neutral-300 bg-white px-3 text-sm font-medium text-neutral-700 transition-colors hover:bg-neutral-50 hover:text-neutral-900">
            <DownloadIcon size={14} className="text-ink-muted" />Download RFQ pack (ZIP)
          </a>
        </section>

        <section className="overflow-hidden rounded-lg border border-line bg-white shadow-card">
          <header className="flex flex-wrap items-center justify-between gap-2 border-b border-neutral-100 px-5 py-3">
            <h3 className="text-xs font-semibold uppercase tracking-wider text-ink-muted">
              Parts and drawings{detail?.lines.length ? <span className="ml-2 normal-case tracking-normal">{formatCount(detail.lines.length)}</span> : null}
            </h3>
            <span className="flex flex-wrap items-center gap-1">
              <span className="mr-2 text-xs text-ink-muted">
                {detail?.details_synced_at ? `Read from JDSN ${formatDateTime(detail.details_synced_at)}` : detail ? "Not read from JDSN yet" : ""}
              </span>
              {detail && detail.lines.length > 0 && <ColumnsMenu {...columns.menu} />}
            </span>
          </header>
          {error && <div className="p-4"><Alert title="Could not load the parts">{error.message}</Alert></div>}
          {detail?.details_error && <div className="px-5 pt-3"><Alert tone={detail.no_quote ? "info" : "warning"} title={detail.no_quote ? "SASH answered No Quote on this RFQ" : "The last read from JDSN had problems"}><span className="whitespace-pre-line">{detail.details_error}</span></Alert></div>}
          {!detail ? <p className="px-5 py-3 text-sm text-ink-muted">Loading…</p>
            : detail.lines.length === 0 ? (
              <div className="px-5 py-3 text-sm text-ink-muted">
                <p>Parts in the RFQ list: {rfq.part_numbers.length === 0 ? <span className="font-medium text-ink">none</span>
                  : rfq.part_numbers.map((part, i) => <span key={part}>{i > 0 && ", "}<RelatedLink kind="part" value={part} /></span>)}.</p>
                <p className="mt-1">Get details from JDSN to read each part&apos;s quote line, EAU and drawing.</p>
              </div>
            ) : (<>
              <div className="overflow-x-auto">
                <table className="w-full min-w-[720px] text-sm">
                  <thead>
                    <tr className="border-b border-neutral-100 text-left text-xs font-semibold uppercase tracking-wider text-ink-muted">
                      <th className="w-10 px-3 py-2 pl-5">
                        {requestable.length > 0 && (
                          <input type="checkbox" aria-label="Tick every part without drawing" className="h-4 w-4 accent-[var(--color-accent)]"
                                 checked={chosen.length === requestable.length} onChange={() => setPicked(chosen.length === requestable.length ? [] : requestable.map((l) => l.id))} />
                        )}
                      </th>
                      {columns.shown.map((c, i) => columns.head(c, (
                        <th key={c.key} className={`px-3 py-2 ${c.align === "right" ? "text-right" : ""} ${i === columns.shown.length - 1 ? "pr-5" : ""}`}>{c.label}</th>
                      )))}
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-neutral-100">
                    {detail.lines.map((l) => {
                      const can = requestable.includes(l);
                      return (
                        <tr key={l.id} className={l.drawing_status === "none" && l.comment_status !== "posted" ? "bg-dec-bg/30" : ""}>
                          <td className="px-3 py-2.5 pl-5 align-top">
                            {can && <input type="checkbox" checked={picked.includes(l.id)} aria-label={`Tick ${l.part_number} for the no-drawing comment`}
                                           onChange={() => setPicked((p) => p.includes(l.id) ? p.filter((x) => x !== l.id) : [...p, l.id])} className="h-4 w-4 accent-[var(--color-accent)]" />}
                          </td>
                          {columns.shown.map((c, i) => {
                            const last = i === columns.shown.length - 1 ? "pr-5" : "";
                            switch (c.key) {
                              case "part": return (
                                <td key={c.key} className={`px-3 py-2.5 align-top ${last}`}>
                                  <span className="block font-semibold text-ink">
                                    {l.part_number ? <RelatedLink kind="part" value={l.part_number} /> : dash}
                                    {l.revision && <span className="ml-1 text-xs font-normal text-ink-muted">rev {l.revision}</span>}
                                  </span>
                                  <span className="block text-xs text-ink-faint">Quote # {l.quote_number}</span>
                                </td>
                              );
                              case "description": return <td key={c.key} className={`px-3 py-2.5 align-top text-ink ${last}`}>{l.description ?? dash}</td>;
                              case "eau": return <td key={c.key} className={`tabular px-3 py-2.5 text-right align-top ${last}`}>{l.eau ? formatQty(l.eau) : dash}</td>;
                              case "moq": return <td key={c.key} className={`tabular px-3 py-2.5 text-right align-top ${last}`}>{l.moq ? formatQty(l.moq) : dash}</td>;
                              default: return <td key={c.key} className={`px-3 py-2.5 align-top ${last}`}><DrawingCell rfqId={rfq.id} line={l} onTakeBack={() => takeBack(l)} onChanged={reload} /></td>;
                            }
                          })}
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
              {requestable.length > 0 && (
                <div className="flex flex-wrap items-center justify-between gap-2 border-t border-neutral-100 bg-subtle/50 px-5 py-3">
                  <p className="text-xs text-ink-muted">
                    {formatCount(requestable.length)} part{requestable.length === 1 ? "" : "s"} without drawing. Tick them to ask Deere for the drawing in JDSN.
                  </p>
                  <Button size="sm" variant="primary" disabled={chosen.length === 0 || !!busy} onClick={() => { setConfirmError(null); setConfirming(true); }}>
                    Request drawing{chosen.length ? ` (${chosen.length})` : ""}…
                  </Button>
                </div>
              )}
            </>)}
        </section>

        <section className="overflow-hidden rounded-lg border border-line bg-white shadow-card">
          <h3 className="border-b border-neutral-100 px-5 py-3 text-xs font-semibold uppercase tracking-wider text-ink-muted">Row in the JDSN dump</h3>
          <dl className="divide-y divide-neutral-100">
            {Object.entries(rfq.row_data).map(([k, v]) => (
              <div key={k} className="grid gap-1 px-5 py-2 text-sm sm:grid-cols-[10rem_1fr] sm:gap-4">
                <dt className="text-ink-muted">{k}</dt><dd className="whitespace-pre-line break-words text-ink">{v ?? dash}</dd>
              </div>
            ))}
          </dl>
        </section>
      </div>
      {confirming && detail && (
        <ConfirmDialog title="Post the “no drawing” comment in JDSN?" tone="primary" confirmLabel="Confirm and post" busyLabel="Confirming…"
                       busy={busy === "request"} error={confirmError} onCancel={() => setConfirming(false)} onConfirm={requestDrawings}>
          <p>This is the only thing the portal writes in JDSN. On RFQ {rfq.rfq_number}, for each of these parts, it types in the quote line&apos;s Add Comments and clicks the pop-up&apos;s Save:</p>
          <blockquote className="my-2 rounded-md border-l-4 border-accent bg-subtle px-3 py-2 text-ink">{detail.comment_text}</blockquote>
          <ul className="mt-1 list-disc pl-5 text-ink">
            {chosen.map((l) => <li key={l.id}>{l.part_number} <span className="text-ink-muted">(Quote # {l.quote_number})</span></li>)}
          </ul>
          <p className="mt-2">It is skipped on a part that has a drawing by then, or already has this comment.</p>
        </ConfirmDialog>
      )}
    </Sheet>
  );
}

// How many parts the RFQ has: the quote lines read from JDSN once its details are read (exact), otherwise the part
// numbers of the dump row, with "+" when JDSN cut that list short ("More Exist").
function PartCount({ rfq }: { rfq: Rfq }) {
  const read = Boolean(rfq.details_synced_at) && rfq.line_counts.lines > 0;
  const count = read ? rfq.line_counts.lines : rfq.part_numbers.length;
  const more = !read && rfq.parts_cut_short;
  return (
    <span className="block font-medium" title={more ? "The RFQ list shows only the first parts: Get details from JDSN for the full count." : undefined}>
      {formatCount(count)}{more ? "+" : ""} part{count === 1 && !more ? "" : "s"}
    </span>
  );
}

// One drawing of a part: only its sanitised copy is shown (SOP Part F) — the Deere original is never opened here.
// Sanitise makes the copy (Re-sanitise makes it again); View sanitised opens it in the app's own PDF viewer. Below, a
// button per Deere standard the drawing references that is downloaded, opening that standard in the same viewer.
function DrawingRow({ rfqId, partNumber, sashPn, drawing, onChanged }: {
  rfqId: number; partNumber: string | null; sashPn: string | null; drawing: RfqLine["drawings"][number]; onChanged: () => void;
}) {
  const notify = useToast();
  const [viewing, setViewing] = useState<{ url: string; title: string; downloadUrl: string } | null>(null);
  const [sanitising, setSanitising] = useState(false);
  const isPdf = drawing.filename.toLowerCase().endsWith(".pdf");
  const isZip = drawing.filename.toLowerCase().endsWith(".zip");
  // A copy is there once sanitised (an older "approved" one too); "rejected" (from before) is treated as not sanitised.
  const sanitised = drawing.sanitise_status === "ready" || drawing.sanitise_status === "approved";
  const standards = drawing.standards.filter((st) => st.has_file);
  const sanitisedUrl = `/api/rfqs/${rfqId}/drawings/${drawing.id}/sanitised`;
  const originalUrl = `/api/rfqs/${rfqId}/drawings/${drawing.id}`; // as Deere sent it (for SASH's own check, never the pack)

  // Sanitising is automatic (RfqPrepareJob, after every RFQ sync); Sanitise (again) does it now, with the part's current
  // SASH PN. It stopped because the result was not clean (a scan, a check failed): no copy, the reasons are kept.
  const notClean = !sanitised && drawing.sanitise_warnings.length > 0;
  // The sanitised copy carries the SASH PN it was made with (name and title block): after the part's SASH PN changed it
  // is out of date until sanitised again (the Supplier pack refuses it meanwhile).
  const bare = (v: string | null) => (v ?? "").toUpperCase().replace(/[^A-Z0-9]/g, "");
  const outdated = sanitised && (!sashPn || !bare(drawing.sanitised_filename).startsWith(bare(sashPn)));

  async function sanitise() {
    setSanitising(true);
    try {
      await api.post(`/api/rfqs/${rfqId}/drawings/${drawing.id}/sanitise`, {});
      notify(`Drawing of ${partNumber ?? "the part"} sanitised.`);
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not sanitise the drawing.", "error");
    } finally {
      setSanitising(false);
      onChanged();
    }
  }
  const ghost = "rounded-md px-2 py-1 text-xs font-medium text-ink-muted transition-colors hover:bg-subtle hover:text-ink disabled:opacity-40";

  return (
    <div className="overflow-hidden rounded-lg border border-line bg-white shadow-sm">
      <div className="flex flex-wrap items-center gap-2.5 px-3 py-2.5">
        <span aria-hidden className="flex h-8 w-8 shrink-0 items-center justify-center rounded-md bg-subtle text-ink-faint"><FileIcon size={16} /></span>
        <span className="min-w-0 flex-1">
          <span className="block truncate text-sm font-semibold text-ink" title={sanitised ? drawing.sanitised_filename ?? undefined : undefined}>
            {sanitised ? drawing.sanitised_filename ?? "Sanitised drawing" : "Drawing"}
          </span>
          <span className={`block text-2xs font-medium ${sanitised ? "text-inc" : notClean ? "text-dec" : "text-ink-muted"}`}>
            {isZip ? "Zip file: the drawing PDFs inside it are given to their parts and sanitised there"
              : !isPdf ? "Small picture, not a drawing PDF: too small to read or clean; ask Deere for the PDF" : sanitised ? `Sanitised${drawing.sanitised_at ? ` ${formatDateTime(drawing.sanitised_at)}` : ""}`
              : notClean ? "Not clean: kept out of the pack (see why below)" : "Waiting: being sanitised automatically"}
          </span>
        </span>
        <span className="flex flex-wrap items-center gap-1.5">
        <button type="button" onClick={() => isPdf ? setViewing({ url: `${originalUrl}?inline=1`, downloadUrl: originalUrl, title: `Original · ${partNumber ?? "Drawing"} · ${drawing.filename}` }) : window.open(originalUrl, "_blank")}
                className="rounded-md border border-line px-2.5 py-1 text-xs font-semibold text-ink transition-colors hover:bg-subtle">{isPdf ? "View original" : "Download original"}</button>
        {sanitised && (
          <button type="button" onClick={() => setViewing({ url: `${sanitisedUrl}?inline=1`, downloadUrl: sanitisedUrl, title: `Sanitised · ${partNumber ?? "Drawing"} · ${drawing.sanitised_filename ?? ""}` })}
                  className="rounded-md bg-accent px-2.5 py-1 text-xs font-semibold text-white transition-colors hover:bg-accent/90">View sanitised</button>
        )}
        {isPdf && (
          <button type="button" onClick={sanitise} disabled={sanitising} title="Sanitise this drawing now, with the part's current SASH PN"
                  className="rounded-md border border-line px-2.5 py-1 text-xs font-semibold text-ink transition-colors hover:bg-subtle disabled:opacity-40">
            {sanitising ? "Sanitising…" : sanitised ? "Sanitise again" : "Sanitise"}
          </button>
        )}
        </span>
      </div>
      {outdated && (
        <p className="mx-3 mb-2.5 flex gap-1 rounded-md border border-dec/40 bg-dec-bg/40 px-2.5 py-1.5 text-2xs font-medium text-dec">
          <AlertIcon size={12} className="mt-px shrink-0" />
          {sashPn ? `SASH PN is now ${sashPn}, but this drawing was sanitised as ${drawing.sanitised_filename ?? "another number"}: press Sanitise again.`
            : "This part has no SASH PN now, but the drawing was sanitised under an old one: give it a SASH PN, then Sanitise again."}
        </p>
      )}
      {drawing.sanitise_warnings.length > 0 && (sanitised || notClean) && (
        <ul className="mx-3 mb-2.5 space-y-0.5 rounded-md border border-tint-amber bg-tint-amber/30 px-2.5 py-1.5 text-2xs text-tint-amber-ink">
          {drawing.sanitise_warnings.map((w, i) => <li key={i} className="flex gap-1"><AlertIcon size={12} className="mt-px shrink-0" />{w}</li>)}
        </ul>
      )}
      {drawing.standards.length > 0 && (
        <div className="flex flex-wrap items-center gap-1.5 border-t border-neutral-100 bg-subtle/40 px-3 py-2">
          {standards.length === 0 ? <span className="text-2xs text-ink-faint">Standards not downloaded yet</span>
            : standards.map((st, i) => (
              <button key={st.id} type="button" className={`${ghost} inline-flex items-center gap-1 border border-line bg-white`}
                      onClick={() => setViewing({
                        url: `/api/rfqs/${rfqId}/standards/${st.id}?inline=1`, downloadUrl: `/api/rfqs/${rfqId}/standards/${st.id}`,
                        title: `Standard · ${partNumber ?? "Drawing"} · ${st.reference}`,
                      })}>
                <FileIcon size={12} />View standard{standards.length > 1 ? ` ${i + 1}` : ""}
              </button>
            ))}
        </div>
      )}
      {viewing && <PdfViewer url={viewing.url} title={viewing.title} downloadUrl={viewing.downloadUrl} onClose={() => setViewing(null)} />}
    </div>
  );
}

// A part's drawings (their sanitised copies) or, without one, where the "no drawing" comment stands.
function DrawingCell({ rfqId, line, onTakeBack, onChanged }: { rfqId: number; line: RfqLine; onTakeBack: () => void; onChanged: () => void }) {
  if (line.drawing_status === "unknown") return <span className="text-ink-faint">Not read yet</span>;
  if (line.drawing_status === "found") {
    return (
      <ul className="space-y-1.5">
        {line.drawings.map((d) => <li key={d.id}><DrawingRow rfqId={rfqId} partNumber={line.part_number} sashPn={line.sash_pn} drawing={d} onChanged={onChanged} /></li>)}
        {line.drawings.length === 0 && <li className="text-xs text-tint-amber-ink">Listed in JDSN, not downloaded</li>}
      </ul>
    );
  }
  switch (line.comment_status) {
    case "queued":
      return (
        <span className="block text-xs">
          <span className="block font-medium text-tint-amber-ink">Comment confirmed</span>
          <span className="block text-ink-muted">{line.comment_requested_by ?? "—"} · {formatDateTime(line.comment_requested_at)} · posted on the next JDSN run</span>
          <button type="button" onClick={onTakeBack} className="font-medium text-accent hover:underline">Take back</button>
        </span>
      );
    case "posted":
      return (
        <span className="block text-xs">
          <span className="block font-medium text-ink">Drawing requested on {formatDateOnly(line.comment_posted_at)}</span>
          <span className="block text-ink-muted">No drawing in JDSN yet · confirmed by {line.comment_requested_by ?? "—"}</span>
        </span>
      );
    case "failed":
      return (
        <span className="block text-xs">
          <span className="block font-medium text-dec">Comment not posted</span>
          <span className="block text-ink-muted">{line.comment_error}</span>
        </span>
      );
    default:
      return <Badge tone="down">No drawing</Badge>;
  }
}

// Commodity letters (SOP Part E): the letter each commodity adds to a new SASH PN, picked by the words of the part
// description. A new commodity is one new row; I and O are never used; a letter in use cannot be removed. Every open
// RFQ's parts are numbered again after a change. Columns chooses and orders the table's columns.
function CommoditySheet({ onClose }: { onClose: () => void }) {
  const notify = useToast();
  const columns = useTableColumns("rfq_commodities", COMMODITY_COLUMNS);
  const { data, error, reload } = useApi<{ data: RfqCommodity[] }>("/api/rfq_commodities");
  const [form, setForm] = useState({ letter: "", name: "", keywords: "" });
  const [busy, setBusy] = useState(false);
  const [formError, setFormError] = useState<string | null>(null);
  const taken = new Set((data?.data ?? []).map((c) => c.letter));
  const free = "ABCDEFGHJKLMNPQRSTUVWXYZ".split("").filter((l) => !taken.has(l));

  async function add() {
    setBusy(true);
    setFormError(null);
    try {
      await api.post("/api/rfq_commodities", { letter: form.letter, name: form.name, keywords: form.keywords });
      notify(`Letter ${form.letter.toUpperCase()} added: parts it fits get their SASH PN now.`);
      setForm({ letter: "", name: "", keywords: "" });
      reload();
    } catch (err) {
      setFormError(err instanceof ApiError ? err.message : "Could not add the letter.");
    } finally {
      setBusy(false);
    }
  }
  async function change(c: RfqCommodity, body: object, done: string) {
    try {
      await api.patch(`/api/rfq_commodities/${c.id}`, body);
      notify(done);
      reload();
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not save.", "error");
    }
  }
  async function remove(c: RfqCommodity) {
    try {
      await api.delete(`/api/rfq_commodities/${c.id}`);
      notify(`Letter ${c.letter} removed.`);
      reload();
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not remove it.", "error");
    }
  }
  const input = "h-9 w-full rounded-md border border-neutral-300 bg-white px-2.5 text-sm";
  return (
    <Sheet open wide onClose={onClose} title="Commodity letters" icon={<TableIcon size={18} />}
           description="New SASH PN = letters reversed + this letter + digits reversed. The letter is picked by the words of the part description.">
      {error && <Alert title="Could not load the letters">{error.message}</Alert>}
      <div className="mb-2 flex justify-end gap-1"><ColumnsMenu {...columns.menu} /></div>
      <div className="overflow-hidden rounded-lg border border-line">
        <table className="w-full text-sm">
          <thead><tr className="border-b border-line bg-subtle text-left text-xs font-semibold uppercase tracking-wider text-ink-muted">
            {columns.shown.map((c) => columns.head(c, (
              <th key={c.key} className={c.key === "letter" ? "w-16 px-4 py-2" : c.key === "used" ? "w-24 px-3 py-2 text-right" : "px-3 py-2"}>{c.label}</th>
            )))}
            <th className="w-12 px-3 py-2" />
          </tr></thead>
          <tbody className="divide-y divide-line">
            {(data?.data ?? []).map((c) => (
              <tr key={c.id}>
                {columns.shown.map((col) => {
                  switch (col.key) {
                    case "letter": return <td key={col.key} className="px-4 py-2 text-lg font-bold text-ink">{c.letter}</td>;
                    case "name": return (
                      <td key={col.key} className="px-3 py-2"><input key={c.name} defaultValue={c.name} aria-label={`Commodity of ${c.letter}`} className={input}
                             onBlur={(e) => { if (e.target.value.trim() && e.target.value.trim() !== c.name) void change(c, { name: e.target.value }, `${c.letter}: name saved.`); }} /></td>
                    );
                    case "keywords": return (
                      <td key={col.key} className="px-3 py-2"><input key={c.keywords.join(",")} defaultValue={c.keywords.join(", ")} aria-label={`Words for ${c.letter}`} className={input}
                             onBlur={(e) => { if (e.target.value.trim() && e.target.value !== c.keywords.join(", ")) void change(c, { keywords: e.target.value }, `${c.letter}: words saved.`); }} /></td>
                    );
                    default: return <td key={col.key} className="tabular px-3 py-2 text-right text-ink-muted">{formatCount(c.used)}</td>;
                  }
                })}
                <td className="px-3 py-2 text-right">
                  {c.used === 0 && (
                    <button type="button" onClick={() => remove(c)} aria-label={`Remove ${c.letter}`} title="Remove (not used by any part)"
                            className="rounded-md p-1.5 text-ink-muted hover:bg-dec-bg hover:text-dec"><TrashIcon size={15} /></button>
                  )}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <section className="mt-5 space-y-3 rounded-lg border border-line p-4">
        <h3 className="text-sm font-semibold text-ink">Add a letter</h3>
        {formError && <Alert>{formError}</Alert>}
        <div className="grid gap-3 sm:grid-cols-[6rem_1fr_1.5fr]">
          <label className="space-y-1 text-sm"><span className="block font-medium">Letter</span>
            <select value={form.letter} onChange={(e) => setForm({ ...form, letter: e.target.value })} className={input}>
              <option value="">—</option>{free.map((l) => <option key={l}>{l}</option>)}
            </select></label>
          <label className="space-y-1 text-sm"><span className="block font-medium">Commodity</span>
            <input value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} maxLength={100} placeholder="e.g. Seals" className={input} /></label>
          <label className="space-y-1 text-sm"><span className="block font-medium">Words in the description <span className="font-normal text-ink-muted">(comma between)</span></span>
            <input value={form.keywords} onChange={(e) => setForm({ ...form, keywords: e.target.value })} placeholder="e.g. SEAL, SEALS, SEAL KIT" className={input} /></label>
        </div>
        <p className="text-xs text-ink-muted">I and O are never used: they look like 1 and 0.</p>
        <div className="flex justify-end"><Button variant="primary" onClick={add} disabled={busy || !form.letter || !form.name.trim() || !form.keywords.trim()}>{busy ? "Adding…" : "Add letter"}</Button></div>
      </section>
    </Sheet>
  );
}
