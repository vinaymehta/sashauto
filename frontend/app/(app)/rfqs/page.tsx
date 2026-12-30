"use client";

import { useEffect, useRef, useState, useSyncExternalStore, type ReactNode } from "react";
import { createPortal } from "react-dom";
import { api, ApiError } from "@/lib/api";
import { formatCount, formatDate, formatDateOnly, formatDateTime, formatQty, todayDeere } from "@/lib/format";
import type { Rfq, RfqCommodity, RfqDetail, RfqDumpInfo, RfqEntity, RfqLine, RfqsPage, RfqSyncStatus } from "@/lib/types";
import Link from "next/link";
import { AlertIcon, CalendarIcon, CheckIcon, CloseIcon, DownloadIcon, EyeIcon, FileIcon, FileSearchIcon, HistoryIcon, KeyIcon, PlusIcon, RefreshIcon, TableIcon, TrashIcon, UploadIcon } from "@/components/icons";
import { OtpBox as SmsOtpBox } from "@/components/deere-sync-popup";
import { ConfirmDialog } from "@/components/ui/confirm-dialog";
import { Kpi } from "@/components/upload-summary";
import { useToast } from "@/components/toast";
import { useApi, useDebounced } from "@/components/use-api";
import { useListQuery } from "@/components/use-list-query";
import { useTableColumns, type ColumnDef } from "@/components/use-table-columns";
import { Dropdown } from "@/components/orders/orders-menu";
import { RelatedLink } from "@/components/orders/related-popover";
import { useSupplierPack } from "@/components/rfqs/supplier-pack-button";
import { QuoteSubmittedSwitch } from "@/components/rfqs/quote-submitted-switch";
import { DecideRestButtons, PartDecision } from "@/components/rfqs/part-decision";
import { PartCategoriesSheet, PartCategoryPicker } from "@/components/rfqs/part-category";
import { LastSynced, notReadProblems } from "@/components/rfqs/sync-health";
import { SashPnWarnings } from "@/components/rfqs/sash-pn-warnings";
import { OtherRfqs } from "@/components/rfqs/other-rfqs";
import { RfqLog } from "@/components/rfqs/rfq-log";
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
  { key: "parts", label: "Parts", width: "w-68" },
  { key: "part_category", label: "Part category", sort: "part_category", width: "w-56" },
  // Which list tab the RFQ is in: drawn only while searching (a search covers every tab), hidden or moved like any column.
  { key: "tab", label: "Tab", width: "w-32" },
  { key: "due_date", label: "Due date", sort: "due_date", width: "w-36" },
  { key: "quote_submitted", label: "Quote submitted", width: "w-44" },
];
// The list tabs' names; a search's matches show theirs in the Tab column.
const TAB_LABELS = { current: "Open (due today or later)", past_due: "Past due", archived: "Archived" } as const;

// The columns of an RFQ's parts in its panel (Columns chooses and orders them per user); the tick is always first.
const LINE_COLUMNS: ColumnDef[] = [
  { key: "part", label: "Part" },
  { key: "description", label: "Description" },
  { key: "eau", label: "EAU", align: "right" },
  { key: "moq", label: "MOQ", align: "right" },
  { key: "drawing", label: "Drawing" },
  { key: "decision", label: "Quote / NQ" },
];

const OTHER_RFQS_COLUMN: ColumnDef = { key: "other_rfqs", label: "Other RFQs" };

// The columns of the Commodity letters table (Columns chooses and orders them per user); Remove is always last.
const COMMODITY_COLUMNS: ColumnDef[] = [
  { key: "letter", label: "Letter" },
  { key: "name", label: "Commodity" },
  { key: "keywords", label: "Words in the description" },
  { key: "used", label: "Parts", align: "right" },
];

// The list filters. Status is applied by the server (it chooses the RFQs loaded); the others pick from the RFQs loaded.
// Part category lists the categories in use (a value is "c:" + the category, encoded, so a comma in it is safe).
// "Past due, not submitted" only where past-due RFQs are listed (not on the Open tab: due today or later).
function rfqFilters(categories: string[], view: string): FilterGroup[] {
  return [
    { section: "RFQ list", key: "status", label: "Status", defaultValue: "open", options: [
      { value: "open", label: "Open in JDSN" }, { value: "closed", label: "No longer listed" }, { value: "all", label: "All" },
    ] },
    { section: "RFQ list", key: "change", label: "Latest dump", options: [{ value: "new", label: "New in the latest dump" }, { value: "due_changed", label: "Due date changed" }] },
    { section: "Quote", key: "due", label: "Due date", options: [
      { value: "soon", label: "Due in 7 days" }, ...(view === "current" ? [] : [{ value: "overdue", label: "Past due, not submitted" }]),
    ] },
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
  const today = todayDeere();
  // The list's tabs (client feedback 22 Dec 2026, point 5): Open (due today or later, nearest due date first), Past due,
  // Archived (due date passed, every part decided). `view`: the last list tab, kept while Sync problems is open.
  const [view, setView] = useState<"current" | "past_due" | "archived">("current");
  // A search looks in all three tabs (client feedback 23 Dec 2026, point 5): the tabs count its matches, each row says
  // its tab, and clicking a tab narrows the matches to it (`searchTab`; again, or "All tabs", widens). A new search
  // starts on all tabs; cleared, the list is the tab chosen as before.
  const searching = !!q;
  const [searchTab, setSearchTab] = useState<typeof view | null>(null);
  const listView = searching ? searchTab ?? "all" : view;
  const { data, error, loading, reload } = useApi<RfqsPage>("/api/rfqs", {
    entity, status, view: listView, q, sort: list.sort, direction: list.direction, page: list.page, per_page: list.perPage, today,
  });
  const [uploading, setUploading] = useState(false);
  const [letters, setLetters] = useState(false);
  const [categoryList, setCategoryList] = useState(false);
  const [viewing, setViewing] = useState<Rfq | null>(null);
  const sync = useRfqSync(reload);
  // The RFQ list, or what went wrong in the last JDSN sync (its own tab, so the list is not pushed down).
  const [tab, setTab] = useState<"current" | "past_due" | "archived" | "problems">("current");
  const pickTab = (key: typeof tab) => {
    setTab(key);
    if (key !== "problems" && searching) { setSearchTab(key === searchTab ? null : key); list.resetPage(); }
    if (key !== "problems" && key !== view) { setView(key); list.resetPage(); }
    // The Open tab lists no past-due RFQ: its "Past due, not submitted" filter goes.
    if (key === "current" && list.filters.due?.includes("overdue")) {
      list.setFilter("due", list.filters.due.split(",").filter((v) => v !== "overdue").join(","));
    }
  };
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
  // Quote submitted changed or undone (QuoteSubmittedSwitch): the panel shows the new state, the list loads again.
  const saved = (next: Rfq) => {
    if (viewing?.id === next.id) setViewing(next);
    reload();
  };

  const counts = data?.meta.counts;
  const categories = [...new Set((data?.data ?? []).flatMap((r) => r.part_category?.trim() || []))].sort((a, b) => a.localeCompare(b));
  const filters = rfqFilters(categories, listView);
  const picking = PICK_FILTERS.some((k) => list.filters[k]);
  const rows = data ? (picking ? data.data.filter((r) => matches(r, list.filters, today)) : data.data) : [];
  const filtered = !!(q || entity || picking || status !== "open");
  const clearAll = () => { list.clearFilters(); setSearch(""); };
  // A KPI card shows its RFQs: the tab it counts (the list's tab and Status, as the server counts them) with only that
  // card's filters.
  const show = (picked: FilterValues) => {
    list.clearFilters();
    if (status !== "open") list.setFilter("status", status);
    Object.entries(picked).forEach(([k, v]) => list.setFilter(k, v));
    if (tab === "problems") setTab(view);
  };
  const viewLabel = listView === "all" ? "Search matches in all tabs" : searching ? `Search matches in ${TAB_LABELS[listView]}` : TAB_LABELS[listView];
  // The Tab column says where each match is: only while searching (outside a search every row is in the tab shown).
  const shown = searching ? columns.shown : columns.shown.filter((c) => c.key !== "tab");
  return (
    <>
      <PageHeader title="RFQs"
                  actions={<>
                    <EntityPicker value={entity} dumps={data?.dumps} onChange={(e) => { setEntity(e); list.resetPage(); }} />
                    <RfqActions entity={entity} onLetters={() => setLetters(true)} onCategories={() => setCategoryList(true)} onUpload={() => setUploading(true)} />
                    <LastSynced status={sync.status} />
                    <SyncButton sync={sync} />
                  </>} />
      <SyncStatus sync={sync} problems={problems.filter((p) => !p.quiet).length} onShowProblems={() => setTab("problems")} />
      <div className="mb-4 border-b border-line">
        <Tabs<typeof tab | "all"> active={tab === "problems" || !searching ? tab : searchTab ?? "all"} onChange={(k) => { if (k !== "all") pickTab(k); }} tabs={[
          { key: "current", label: "Open (due today or later)", icon: <FileSearchIcon size={15} />, count: counts?.current ?? null },
          { key: "past_due", label: "Past due", icon: <CalendarIcon size={15} />, count: counts?.past_due ?? null },
          { key: "archived", label: "Archived", icon: <FileIcon size={15} />, count: counts?.archived ?? null },
          { key: "problems", label: "Sync problems", icon: <AlertIcon size={15} />, count: problems.length || null },
        ]} />
      </div>
      {tab === "problems" ? <SyncProblems problems={problems} sync={sync} /> : <>
      {counts && (
        <dl className="mb-5 grid grid-cols-2 gap-4 sm:grid-cols-3 xl:grid-cols-5">
          <Kpi label="RFQs" value={formatCount(counts.open)} hint={`${viewLabel} · ${entity ? SHORT[entity] : "Both entities"}`} icon={<FileSearchIcon size={16} />}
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
                       onSearch={(v) => { setSearch(v); setSearchTab(null); list.resetPage(); }} className="w-full sm:w-72" />
          <FilterMenu groups={filters} values={list.filters} onChange={list.setFilter} onClear={list.clearFilters} />
          <ColumnsMenu {...columns.menu} />
        </ListToolbar>
        <FilterChips groups={filters} values={list.filters} onChange={list.setFilter} onClear={list.clearFilters} />
        {searching && counts && (
          // A search covers every tab: one chip per tab with its matches (a click shows only that tab's, again all).
          <div className="flex flex-wrap items-center gap-2 border-b border-line bg-neutral-50 px-6 py-2.5 text-sm">
            <span className="mr-1 flex items-center gap-1.5 font-medium text-ink"><FileSearchIcon size={15} className="text-ink-muted" />Matches</span>
            {([[null, "All tabs", counts.current + counts.past_due + counts.archived], ["current", "Open", counts.current],
               ["past_due", "Past due", counts.past_due], ["archived", "Archived", counts.archived]] as const).map(([key, label, n]) => {
              const on = searchTab === key;
              return (
                <button key={label} type="button" aria-pressed={on} onClick={() => { setSearchTab(key); list.resetPage(); }}
                        className={`inline-flex items-center gap-1.5 rounded-full border px-2.5 py-0.5 text-xs font-medium transition-colors ${
                          on ? "border-accent bg-accent text-white" : "border-line bg-white text-ink-soft hover:border-line-strong"}`}>
                  {label}<span className={`tabular ${on ? "text-white/80" : "text-ink-muted"}`}>{formatCount(n)}</span>
                </button>
              );
            })}
            {status === "open" && (
              <span className="ml-auto text-xs text-ink-muted">
                Open in JDSN only ·{" "}
                <button type="button" onClick={() => list.setFilter("status", "all")} className="font-medium text-accent hover:underline">Include no longer listed</button>
              </span>
            )}
          </div>
        )}
        {picking && data && data.meta.total_pages > 1 && (
          <p className="border-b border-line bg-subtle/50 px-6 py-2 text-xs text-ink-muted">
            These filters pick from the {formatCount(data.data.length)} RFQs on this page; the other pages are not included.
          </p>
        )}
        {error ? (
          <div className="p-4"><Alert title="Could not load the RFQs">{error.message}</Alert></div>
        ) : loading && !data ? (
          <TableSkeleton rows={8} columns={shown.length} />
        ) : data && rows.length === 0 ? (
          <EmptyState title={filtered ? "No RFQs match" : "No RFQs yet"}
                      description={filtered ? "Try a different search or clear the filters." : "Sync from JDSN, or upload the RFQ list downloaded from JDSN (Quote Search → By RFQ → Table Options → Excel Download)."}
                      action={filtered ? <Button size="sm" onClick={() => { clearAll(); setEntity(""); }}>Clear search and filters</Button> : undefined} />
        ) : data ? (
          <div className={`transition-opacity duration-200 ${loading ? "opacity-50" : ""}`}>
            {/* Fits a 1440px screen with the menu open; narrower screens scroll the table sideways inside its card. */}
            <Table fixed minWidth="min-w-[1280px]" stickyHeader>
              <colgroup>{shown.map((c) => <col key={c.key} className={c.width} />)}</colgroup>
              <thead>
                <tr>
                  {shown.map((c) => columns.head(c, c.sort
                    ? <SortTh key={c.key} label={c.label} sortKey={c.sort} {...sortProps} />
                    : <Th key={c.key}>{c.label}</Th>))}
                </tr>
              </thead>
              <tbody>
                {rows.map((rfq) => (
                  <Row key={rfq.id} rfq={rfq} columns={shown} onOpen={() => setViewing(rfq)} onSave={save} onSaved={saved} />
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
      {categoryList && <PartCategoriesSheet onClose={() => setCategoryList(false)} onChanged={reload} />}
      {viewing && <RfqPanel rfq={viewing} sync={sync} onClose={() => setViewing(null)} onSave={save} onSaved={saved} onChanged={reload} />}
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
// date struck through). Part category is picked in place from the fixed list (shown in full); Quote submitted is a Y / N switch.
// Clicking elsewhere on the row opens its panel.
function Row({ rfq, columns, onOpen, onSave, onSaved }: {
  rfq: Rfq; columns: RfqColumn[]; onOpen: () => void; onSave: (rfq: Rfq, body: object, done: string) => void; onSaved: (rfq: Rfq) => void;
}) {
  const today = todayDeere();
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
              {rfq.archived_at && <Badge>Archived</Badge>}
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
            <PartsSummary rfq={rfq} />
          </Td>
        );
      case "part_category":
        return (
          <Td key={key} className="py-2 align-top [&>button]:-ml-2" onClick={(e) => e.stopPropagation()}>
            <CategoryInput key={rfq.part_category ?? ""} rfq={rfq} onSave={onSave} />
          </Td>
        );
      case "tab":
        return (
          <Td key={key} className="py-3 align-top">
            <Badge tone={rfq.tab === "current" ? "up" : rfq.tab === "past_due" ? "warn" : undefined}>
              {rfq.tab === "current" ? "Open" : TAB_LABELS[rfq.tab]}
            </Badge>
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
            <QuoteSubmittedSwitch rfq={rfq} onSaved={onSaved} />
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

// Part category: a dropdown of the fixed list with "Add a new category…" (components/rfqs/part-category.tsx).
function CategoryInput({ rfq, onSave }: { rfq: Rfq; onSave: (rfq: Rfq, body: object, done: string) => void }) {
  return <PartCategoryPicker rfq={rfq} onSave={onSave} />;
}

// Actions menu (as on the Orders page): Commodity letters, Upload RFQ dump, and Download RFQs folder — the SOP's whole
// RFQ folder tree as one ZIP (built by the server): the Master Working of every open RFQ, both entities' latest dumps,
// and a folder per open RFQ under "John Deere (JDSN)" (only the picked entity's RFQs when one is picked).
const menuItem = "flex w-full items-center gap-2 px-4 py-2.5 text-left text-base text-ink transition-colors hover:bg-canvas";

function RfqActions({ entity, onLetters, onCategories, onUpload }: {
  entity: RfqEntity | ""; onLetters: () => void; onCategories: () => void; onUpload: () => void;
}) {
  const notify = useToast();
  const [asking, setAsking] = useState(false);
  const [starting, setStarting] = useState(false);
  const [error, setError] = useState<string | null>(null);
  // The online price of every part without one on the open RFQs (RfqShopPriceJob): Deere's public shop, no JDSN sign-in.
  async function lookUpPrices() {
    setStarting(true);
    setError(null);
    try {
      const res = await api.post<{ data: { parts: number } }>("/api/rfqs/shop_prices", {});
      const parts = res.data.parts;
      setAsking(false);
      notify(parts > 0 ? `Looking up online prices for ${formatCount(parts)} ${parts === 1 ? "part" : "parts"}: about a minute a part. They show in each part's Online price.`
                       : "Every part on the open RFQs already has an online price.");
    } catch (err) {
      setError(err instanceof ApiError ? err.message : "Could not start the price lookup.");
    } finally {
      setStarting(false);
    }
  }
  return (
    <>
    <Dropdown label="Actions" width="w-72">
      {(close) => (
        <div className="py-1">
          <button role="menuitem" type="button" onClick={() => { close(); onLetters(); }} className={menuItem}
                  title="The letters new SASH part numbers are built with">
            <TableIcon size={16} className="text-ink-muted" />Commodity letters
          </button>
          <button role="menuitem" type="button" onClick={() => { close(); onCategories(); }} className={menuItem}
                  title="The list an RFQ's Part category is picked from">
            <TableIcon size={16} className="text-ink-muted" />Part categories
          </button>
          <button role="menuitem" type="button" onClick={() => { close(); onUpload(); }} className={menuItem}>
            <UploadIcon size={16} className="text-ink-muted" />Upload RFQ dump
          </button>
          <a role="menuitem" href={`/api/rfqs/folder${entity ? `?entity=${entity}` : ""}`} download onClick={close} className={menuItem}
             title={`Master Working, latest RFQ dumps and a folder per open RFQ${entity ? ` of ${SHORT[entity]}` : ""}, as in the SOP`}>
            <DownloadIcon size={16} className="text-ink-muted" />Download RFQs folder (ZIP)
          </a>
          <button role="menuitem" type="button" onClick={() => { close(); setError(null); setAsking(true); }} className={menuItem}
                  title="The online price of every part without one, on all open RFQs, from Deere's public shop">
            <FileSearchIcon size={16} className="text-ink-muted" />Look up online prices
          </button>
        </div>
      )}
    </Dropdown>
    {asking && (
      <ConfirmDialog title="Look up online prices?" tone="primary" confirmLabel="Look up" busyLabel="Starting…"
                     busy={starting} error={error} onCancel={() => setAsking(false)} onConfirm={lookUpPrices}>
        <p>Every part on the open RFQs that has no online price yet is looked up on Deere&apos;s public shop, soonest due RFQ first. No JDSN sign-in and no SMS code.</p>
        <p className="mt-2">It takes about a minute a part, and waits while a Deere sync runs.</p>
      </ConfirmDialog>
    )}
    </>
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
type SyncProblem = { key: string; title: string; message?: string | null; tone: "error" | "warning" | "info"; quiet?: boolean; what?: string; todo?: string; checked?: string | null };
function syncProblems({ status, busy }: RfqSyncState): SyncProblem[] {
  if (!status || busy) return [];
  const out: SyncProblem[] = [];
  if (status.state === "failed") out.push({ key: "sync", title: "The last JDSN sync failed", message: status.error, tone: "error" });
  status.results?.filter((r) => r.status === "failed").forEach((r) => out.push({ key: `list-${r.entity}`, title: `${SHORT[r.entity]}: RFQ list not downloaded`, message: r.message, tone: "error" }));
  // Every open RFQ not read yet, with why and when it was last tried (not only the last run's: nothing left out silently;
  // No Quote ones too, as not read on purpose). The last run's other lines: an RFQ read before that failed to read again.
  const notRead = notReadProblems(status);
  const listed = new Set(notRead.map((p) => p.key));
  status.details?.filter((d) => d.status !== "read" && !listed.has(`rfq-${d.entity}-${d.rfq_number}`)).forEach((d) => out.push({
    key: `rfq-${d.entity}-${d.rfq_number}`, tone: d.status === "skipped" ? "info" : "error", message: d.message,
    title: `RFQ ${d.rfq_number} (${SHORT[d.entity]}): ${d.status === "skipped" ? "not read this time" : "parts and drawings not read"}`,
  }));
  return [...out, ...notRead];
}

// The Sync problems tab: when the last sync ran and each problem with JDSN's message. A later sync that reads an RFQ
// clears its line.
function SyncProblems({ problems, sync }: { problems: SyncProblem[]; sync: RfqSyncState }) {
  const status = sync.status;
  if (problems.length === 0) {
    return <Panel><EmptyState title="No sync problems" description={sync.busy ? "A JDSN sync is running." : "The last JDSN sync had no problems."} /></Panel>;
  }
  const counts = (["error", "warning", "info"] as const).map((t) => [t, problems.filter((p) => p.tone === t).length] as const).filter(([, n]) => n > 0);
  return (
    <section className="overflow-hidden rounded-xl border border-line bg-white shadow-card">
      <header className="flex flex-wrap items-start justify-between gap-3 border-b border-line px-5 py-4 sm:px-6">
        <div className="min-w-0">
          <h2 className="text-base font-semibold text-ink">Problems in the last JDSN sync</h2>
          {status && (
            <p className="mt-1 flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-ink-muted">
              <span>Started <b className="font-medium text-ink">{formatDateTime(status.started_at)}</b></span>
              <span>Finished <b className="font-medium text-ink">{formatDateTime(status.finished_at)}</b></span>
              {status.by && <span>By <b className="font-medium text-ink">{status.by}</b></span>}
            </p>
          )}
        </div>
        <span className="flex flex-wrap gap-1.5">
          {counts.map(([t, n]) => <span key={t} className={`rounded-full px-2.5 py-0.5 text-xs font-semibold ${PROBLEM_TONE[t].chip}`}>{n} {PROBLEM_TONE[t].word}</span>)}
        </span>
      </header>
      <p className="border-b border-neutral-100 bg-subtle/50 px-5 py-2 text-xs text-ink-muted sm:px-6">
        Each item is checked again by the next Sync from JDSN. Drawings and photos prepared after the sync do not change this list.
      </p>
      <ul className="divide-y divide-neutral-100">
        {problems.map((p) => (
          <li key={p.key} className="flex gap-3 px-5 py-4 sm:px-6">
            <span className={`mt-0.5 flex h-7 w-7 shrink-0 items-center justify-center rounded-full ${PROBLEM_TONE[p.tone].icon}`}><AlertIcon size={14} /></span>
            <span className="min-w-0 flex-1">
              <span className="flex flex-wrap items-center gap-2">
                <span className="text-sm font-semibold text-ink">{p.title}</span>
                <span className={`rounded-full px-2 py-0.5 text-2xs font-semibold ${PROBLEM_TONE[p.tone].chip}`}>{PROBLEM_TONE[p.tone].label}</span>
              </span>
              {p.what || p.todo ? (
                <dl className="mt-2 grid max-w-4xl gap-x-4 gap-y-1.5 text-sm sm:grid-cols-[8rem_1fr]">
                  {p.what && <><dt className="text-ink-faint">What happened</dt><dd className="leading-relaxed text-ink">{p.what}</dd></>}
                  {p.todo && <><dt className="text-ink-faint">What to do</dt><dd className="leading-relaxed text-ink">{p.todo}</dd></>}
                  {p.checked && <><dt className="text-ink-faint">Last checked</dt><dd className="text-ink-muted">{p.checked}</dd></>}
                </dl>
              ) : p.message && <span className="mt-1 block max-w-4xl text-sm leading-relaxed text-ink-muted">{p.message}</span>}
            </span>
          </li>
        ))}
      </ul>
    </section>
  );
}
const PROBLEM_TONE = {
  error: { word: "to fix", label: "Needs fixing", chip: "bg-dec-bg text-dec", icon: "bg-dec-bg text-dec" },
  warning: { word: "to watch", label: "Waiting on Deere", chip: "bg-tint-amber text-tint-amber-ink", icon: "bg-tint-amber text-tint-amber-ink" },
  info: { word: "for info", label: "For info", chip: "bg-subtle text-ink-muted", icon: "bg-subtle text-ink-muted" },
} as const;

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
  // The sync the line is about (its end); "none" while no sync has finished (the items are RFQs not read yet), so the
  // line can be closed then too, and comes back once a sync finishes with items.
  const syncId = status ? status.finished_at ?? "none" : null;
  const problemsShown = !!status && !busy && problems > 0 && !(syncId && dismissed === syncId);
  const expired = !!status?.session_expired_at && !busy && !status.otp;
  if (!status || !(busy || status.otp || problemsShown || expired)) return null;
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
      {expired && (
        <p className="flex flex-wrap items-center gap-x-2 gap-y-1 text-sm text-ink">
          <AlertIcon size={15} className="text-dec" />
          <b className="font-semibold">The JDSN sign-in has expired</b>
          <span className="text-ink-muted">(since {formatDateTime(status.session_expired_at)}). Click <b className="font-semibold text-ink">Sync from JDSN</b>.</span>
        </p>
      )}
      {problemsShown && (
        <div className="flex items-start gap-2">
          <p className="flex min-w-0 flex-1 flex-wrap items-center gap-x-2 gap-y-1 text-sm text-ink">
            <AlertIcon size={15} className="text-dec" />
            {status.state === "failed" ? "The last JDSN sync failed" : status.finished_at ? "The last JDSN sync finished, with items to look at" : "RFQs to look at"}
            <span className="text-ink-muted">({formatCount(problems)} item{problems === 1 ? "" : "s"}{status.finished_at ? `, ${formatDateTime(status.finished_at)}` : ""})</span>
            <button type="button" onClick={onShowProblems} className="font-medium text-accent hover:underline">See sync problems</button>
          </p>
          {syncId && (
            <button type="button" onClick={dismiss} aria-label="Close" title="Hide until the next sync has items to look at"
                    className="-my-1 shrink-0 rounded-md p-1 text-ink-muted transition-colors hover:bg-subtle hover:text-ink">
              <CloseIcon size={15} />
            </button>
          )}
        </div>
      )}
    </section>
  );
}

// Deere's SMS code, asked for while the RFQ sync waits for it: this page's own JDSN window (the same look as the John
// Deere sync window, but a separate JDSN sign-in: never that window), and after "Later" a small box in the sync line
// under the title. Once Deere takes the code the JDSN sign-in is saved, so the next syncs need no code until it expires.
function OtpBox({ otp, onSent }: { otp: NonNullable<RfqSyncStatus["otp"]>; onSent: () => void }) {
  const notify = useToast();
  const [code, setCode] = useState("");
  const [busy, setBusy] = useState(false);
  const [later, setLater] = useState<string | null>(null); // the request the window was closed for
  // Sends the code; returns the error message, or null when it was sent.
  async function submit(value: string): Promise<string | null> {
    setBusy(true);
    try {
      await api.post("/api/rfqs/sync/otp", { code: value });
      notify("Code sent to Deere.");
      setCode("");
      onSent();
      return null;
    } catch (err) {
      onSent();
      return err instanceof ApiError ? err.message : "Could not send the code.";
    } finally {
      setBusy(false);
    }
  }
  async function sendInline() {
    const error = await submit(code.trim());
    if (error) notify(error, "error");
  }
  if (otp.status === "submitted") return <p className="flex items-center gap-2 text-sm text-ink"><Spinner className="h-4 w-4" />Checking the code with Deere…</p>;
  const message = otp.message || "Deere sent an SMS code. Enter it to continue the sync.";
  return (<>
    <form onSubmit={(e) => { e.preventDefault(); void sendInline(); }} className="flex flex-wrap items-center gap-2">
      <AlertIcon size={15} className="shrink-0 text-warn" />
      <span className="text-sm text-ink">{message}</span>
      <input value={code} onChange={(e) => setCode(e.target.value)} inputMode="numeric" autoComplete="one-time-code" maxLength={20}
             placeholder="SMS code" aria-label="SMS code"
             className="h-9 w-36 rounded-md border border-line-strong bg-white px-3 text-sm tracking-widest text-ink outline-none focus:border-accent" />
      <Button type="submit" variant="primary" size="sm" disabled={busy || !code.trim()}>{busy ? "Sending…" : "Submit OTP"}</Button>
    </form>
    {later !== otp.requested_at && <JdsnOtpWindow otp={otp} onSubmit={submit} onClose={() => setLater(otp.requested_at)} />}
  </>);
}

// The JDSN SMS code window, on the page's <body> so no part of the page can move or clip it.
function JdsnOtpWindow({ otp, onSubmit, onClose }: {
  otp: NonNullable<RfqSyncStatus["otp"]>; onSubmit: (code: string) => Promise<string | null>; onClose: () => void;
}) {
  // Escape closes it wherever the focus is (caught first, so a panel underneath stays open).
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== "Escape") return;
      e.stopPropagation();
      onClose();
    };
    window.addEventListener("keydown", onKey, true);
    return () => window.removeEventListener("keydown", onKey, true);
  }, [onClose]);
  return createPortal(
    <div data-floating className="fixed inset-0 z-[60] flex animate-fade-in items-center justify-center bg-neutral-950/30 p-4 backdrop-blur-sm">
      <div role="dialog" aria-modal="true" aria-labelledby="jdsn-otp-title"
           className="flex max-h-[calc(100vh-2rem)] w-full max-w-lg flex-col overflow-hidden rounded-lg border border-line bg-white shadow-2xl">
        <header className="flex items-start gap-3.5 border-b border-line px-6 py-5">
          <span aria-hidden className="flex h-10 w-10 shrink-0 items-center justify-center rounded-lg bg-tint-violet text-tint-violet-ink">
            <KeyIcon size={18} />
          </span>
          <div className="min-w-0 flex-1">
            <h2 id="jdsn-otp-title" className="text-lg font-semibold text-ink">JDSN RFQ sync</h2>
            <p className="mt-0.5 text-sm text-ink-muted">Reads the RFQ lists, quote lines and drawings from JDSN. Its own sign-in, separate from the John Deere order sync.</p>
          </div>
          <button type="button" onClick={onClose} aria-label="Close" className="rounded-md p-1 text-ink-muted hover:bg-neutral-100 hover:text-ink">
            <CloseIcon size={18} />
          </button>
        </header>
        <div className="space-y-3 overflow-y-auto px-6 py-5">
          <SmsOtpBox otp={otp} onSubmit={onSubmit} again="Sync from JDSN" />
          <p className="text-xs text-ink-muted">Once Deere takes the code, the JDSN sign-in is saved: the next syncs need no code until it expires.</p>
        </div>
        <footer className="flex justify-end gap-2 border-t border-line bg-neutral-50 px-6 py-3">
          <Button variant="ghost" onClick={onClose}>Later</Button>
        </footer>
      </div>
    </div>,
    document.body,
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
function RfqPanel({ rfq, sync, onClose, onSave, onSaved, onChanged }: {
  rfq: Rfq; sync: RfqSyncState; onClose: () => void; onSave: (rfq: Rfq, body: object, done: string) => void; onSaved: (rfq: Rfq) => void; onChanged: () => void;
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
  const undecided = (detail?.lines ?? []).filter((l) => l.decision === null).length;
  const pack = useSupplierPack(rfq.id);
  const [section, setSection] = useState<"parts" | "drawings" | "details" | "log">("details");
  const columns = useTableColumns("rfq_lines", LINE_COLUMNS);
  // Other RFQs, its own column right after Part, only when some part is also on another RFQ (not in Columns: it shows
  // whenever it has something to say).
  const lineColumns = detail?.lines.some((l) => l.other_rfqs?.length)
    ? columns.shown.flatMap((c) => c.key === "part" ? [c, OTHER_RFQS_COLUMN] : [c]) : columns.shown;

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
        : `Confirmed for ${res.queued} part${res.queued === 1 ? "" : "s"}: another Deere run is going, so the comment is posted as soon as it ends.`);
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
    <Sheet open wide maxWidth="md:max-w-[1180px]" onClose={onClose} title={`RFQ ${rfq.rfq_number}`} description={rfq.description ?? undefined} icon={<FileSearchIcon size={18} />}
           footer={<>
             {/* The bottom bar: on the left the Working sheet, then every download in one menu (opening upwards); on the
                 right reading JDSN again. */}
             <span className="mr-auto flex flex-wrap items-center gap-2">
             {detail && detail.lines.length > 0 && (
               <Link href={`/rfqs/${rfq.id}`} className="inline-flex h-9 items-center gap-2 rounded-md bg-accent px-4 text-base font-medium text-white shadow-[0_1px_2px_rgba(0,0,0,0.12)] transition-colors hover:bg-accent-hover">
                 <TableIcon size={15} />Open working sheet
               </Link>
             )}
               <Dropdown up alignLeft width="w-80" label={<><DownloadIcon size={15} className="text-ink-muted" />{pack.checking ? "Checking…" : "Download"}</>}>
                 {(close) => (
                   <div className="py-1">
                     <button role="menuitem" type="button" className={menuItem} onClick={() => { close(); void pack.start(); }}>
                       <DownloadIcon size={16} className="mt-0.5 shrink-0 text-ink-muted" />
                       <span><span className="block font-medium">Supplier pack (.zip)</span><span className="block text-xs text-inc">May go to a supplier: only the sanitised drawings</span></span>
                     </button>
                     <a role="menuitem" href={`/api/rfqs/${rfq.id}/pack`} download onClick={close} className={menuItem}>
                       <DownloadIcon size={16} className="mt-0.5 shrink-0 text-ink-muted" />
                       <span><span className="block font-medium">RFQ pack (.zip)</span><span className="block text-xs text-dec">Internal only, never to a supplier: Deere originals inside</span></span>
                     </a>
                     {detail?.line_items_file && (
                       <a role="menuitem" href={`/api/rfqs/${rfq.id}/line_items`} onClick={close} className={menuItem}>
                         <DownloadIcon size={16} className="mt-0.5 shrink-0 text-ink-muted" />
                         <span><span className="block font-medium">Quote Line Items (.xlsx)</span><span className="block text-xs text-ink-muted">Deere&apos;s quote lines of this RFQ, as read from JDSN</span></span>
                       </a>
                     )}
                   </div>
                 )}
               </Dropdown>
             </span>
             <Button onClick={getDetails} disabled={!!busy || sync.busy} title={sync.busy ? "A JDSN sync is running" : "Read this RFQ's parts and drawings from JDSN now"}>
               <RefreshIcon size={15} className={sync.busy ? "animate-spin text-ink-muted" : "text-ink-muted"} />
               {sync.busy ? "JDSN sync running…" : detail?.details_synced_at ? "Read again from JDSN" : "Get details from JDSN"}
             </Button>
           </>}>
      <div className="space-y-4">
        {pack.dialogs}
        <RfqSummary rfq={rfq} lines={detail?.lines} />
        {detail && <SashPnWarnings rfqId={rfq.id} lines={detail.lines} onChanged={reload} />}
        {/* The panel as tabs: the RFQ's own details first (opens on it, with the raw dump row under them), its parts, their drawings and the log. */}
        <div className="border-b border-line">
          <Tabs active={section} onChange={setSection} tabs={[
            { key: "details", label: "RFQ details", icon: <FileSearchIcon size={15} /> },
            { key: "parts", label: "Parts", icon: <TableIcon size={15} />, count: detail?.lines.length ?? null },
            { key: "drawings", label: "Drawings", icon: <FileIcon size={15} />, count: detail ? detail.lines.reduce((n, l) => n + l.drawings.length, 0) : null },
            { key: "log", label: "Log", icon: <HistoryIcon size={15} /> },
          ]} />
        </div>
        {section === "details" && (rfq.new || rfq.due_changed) && (
          <Alert tone="info" title={rfq.new ? "New in the latest dump" : "Due date changed in the latest dump"}>
            {rfq.new ? "JDSN listed this RFQ for the first time (or again) in the last download." : `The Quote Due Date moved from ${formatDate(rfq.previous_due_date)} to ${formatDate(rfq.due_date)}.`}
          </Alert>
        )}
        {section === "details" && <section className="overflow-hidden rounded-lg border border-line bg-white shadow-card">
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
              <dt className="text-ink-muted">Quote submitted</dt><dd><QuoteSubmittedSwitch rfq={rfq} onSaved={onSaved} /></dd>
            </div>
          </dl>
        </section>}

        {section === "parts" && <section className="overflow-hidden rounded-lg border border-line bg-white shadow-card">
          {/* The tab already names it: the header keeps only when JDSN was read and the column menu. */}
          <header className="flex flex-wrap items-center justify-between gap-2 border-b border-neutral-100 px-5 py-2">
            <span className="text-xs text-ink-muted">
              {detail?.details_synced_at ? `Read from JDSN ${formatDateTime(detail.details_synced_at)}` : detail ? "Not read from JDSN yet" : ""}
            </span>
            {detail && detail.lines.length > 0 && <span className="flex items-center gap-1"><ColumnsMenu {...columns.menu} /></span>}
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
                <table className="w-full min-w-[880px] text-sm">
                  <thead>
                    <tr className="border-b border-neutral-100 text-left text-xs font-semibold uppercase tracking-wider text-ink-muted">
                      {lineColumns.map((c, i) => {
                        const th = <th key={c.key} className={`px-3 py-2 ${c.align === "right" ? "text-right" : ""} ${i === 0 ? "pl-5" : ""} ${i === lineColumns.length - 1 ? "pr-5" : ""}`}>{c.label}</th>;
                        return c === OTHER_RFQS_COLUMN ? th : columns.head(c, th); // not in Columns: never dragged
                      })}
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-neutral-100">
                    {detail.lines.map((l) => {
                      return (
                        <tr key={l.id}>
                          {lineColumns.map((c, i) => {
                            const last = `${i === 0 ? "pl-5" : ""} ${i === lineColumns.length - 1 ? "pr-5" : ""}`;
                            switch (c.key) {
                              case "part": return (
                                <td key={c.key} className={`px-3 py-2.5 align-top ${last}`}>
                                  <span className="block whitespace-nowrap font-semibold text-ink">{l.part_number ? <RelatedLink kind="part" value={l.part_number} /> : dash}</span>
                                  <span className="block whitespace-nowrap text-xs text-ink-faint">{l.revision && <>Rev {l.revision} · </>}Quote # {l.quote_number}</span>
                                </td>
                              );
                              case "other_rfqs": return (
                                <td key={c.key} className={`px-3 py-2.5 align-top ${last}`}>{l.other_rfqs?.length ? <OtherRfqs line={l} column /> : dash}</td>
                              );
                              case "description": return <td key={c.key} className={`px-3 py-2.5 align-top text-ink ${last}`}>{l.description ?? dash}</td>;
                              case "eau": return <td key={c.key} className={`tabular px-3 py-2.5 text-right align-top ${last}`}>{l.eau ? formatQty(l.eau) : dash}</td>;
                              case "moq": return <td key={c.key} className={`tabular px-3 py-2.5 text-right align-top ${last}`}>{l.moq ? formatQty(l.moq) : dash}</td>;
                              case "decision": return <td key={c.key} className={`px-3 py-2.5 align-top ${last}`}><PartDecision rfqId={rfq.id} line={l} onSaved={() => { reload(); onChanged(); }} /></td>;
                              default: return <td key={c.key} className={`px-3 py-2.5 align-top ${last}`}><DrawingStatus line={l} onOpen={() => setSection("drawings")} /></td>;
                            }
                          })}
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
              {/* Under the parts: the Quote / NQ decisions still to make, with the buttons for all of them. */}
              {undecided > 0 && (
                <div className="flex flex-wrap items-center justify-between gap-3 border-t border-neutral-100 bg-subtle/50 px-5 py-3">
                  <p className="text-xs text-ink-muted">{formatCount(undecided)} part{undecided === 1 ? "" : "s"} without a Quote / NQ decision: after the due date they become NQ by themselves.</p>
                  <div className="flex flex-wrap items-center gap-2"><DecideRestButtons rfqId={rfq.id} lines={detail.lines} onSaved={() => { reload(); onChanged(); }} /></div>
                </div>
              )}
            </>)}
        </section>}

        {section === "drawings" && <section className="overflow-hidden rounded-lg border border-line bg-white shadow-card">
          <header className="border-b border-neutral-100 px-5 py-2 text-xs text-ink-muted">
            Each part&apos;s Deere drawing: only its sanitised copy (named by SASH PN) may go to a supplier.
          </header>
          {!detail ? <p className="px-5 py-3 text-sm text-ink-muted">Loading…</p>
            : detail.lines.length === 0 ? <p className="px-5 py-3 text-sm text-ink-muted">No parts read from JDSN yet: Read again from JDSN to get the drawings.</p>
            : (
              <div className="overflow-x-auto">
                <table className="w-full min-w-[980px] text-sm">
                  <thead>
                    <tr className="border-b border-neutral-100 text-left text-xs font-semibold uppercase tracking-wider text-ink-muted">
                      <th className="w-48 px-3 py-2 pl-5">Part</th>
                      <th className="w-28 px-3 py-2">SASH PN</th>
                      <th className="px-3 py-2">Drawing</th>
                      <th className="w-40 px-3 py-2">JD standards</th>
                      <th className="w-px whitespace-nowrap px-3 py-2 pr-5 text-right">Open</th>
                    </tr>
                  </thead>
                  {detail.lines.map((l) => {
                    const can = requestable.includes(l);
                    const drawings = l.drawing_status === "found" ? l.drawings : [];
                    const span = Math.max(drawings.length, 1);
                    const part = (
                      <>
                        <td rowSpan={span} className="px-3 py-3 pl-5 align-top">
                          <span className="block whitespace-nowrap font-semibold text-ink">{l.part_number ? <RelatedLink kind="part" value={l.part_number} /> : dash}</span>
                          <span className="block whitespace-nowrap text-xs text-ink-faint">{l.revision && <>Rev {l.revision} · </>}Quote # {l.quote_number}</span>
                          <span className="mt-0.5 block text-xs text-ink-muted">{l.description}</span>
                        </td>
                        <td rowSpan={span} className="whitespace-nowrap px-3 py-3 align-top font-semibold text-ink">{l.sash_pn ?? <span className="font-normal text-dec">None yet</span>}</td>
                      </>
                    );
                    // One tbody per part, so its rows (one per drawing) share the part's tint and the line between parts.
                    return (
                      <tbody key={l.id} className={`border-b border-neutral-100 last:border-b-0 ${l.drawing_status === "none" && l.comment_status !== "posted" ? "bg-dec-bg/30" : ""}`}>
                        {drawings.length === 0 ? (
                          <tr>
                            {part}
                            <td colSpan={3} className="px-3 py-3 pr-5 align-top">
                              <DrawingCell line={l} onTakeBack={() => takeBack(l)}
                                           pick={can ? { checked: picked.includes(l.id), onToggle: () => setPicked((p) => p.includes(l.id) ? p.filter((x) => x !== l.id) : [...p, l.id]) } : undefined} />
                            </td>
                          </tr>
                        ) : drawings.map((d, i) => (
                          <tr key={d.id} className={i > 0 ? "border-t border-dashed border-neutral-100" : ""}>
                            {i === 0 && part}
                            <DrawingRow rfqId={rfq.id} partNumber={l.part_number} sashPn={l.sash_pn} drawing={d} onChanged={reload} />
                          </tr>
                        ))}
                      </tbody>
                    );
                  })}
                </table>
              </div>
            )}
          {requestable.length > 0 && (
            <div className="flex flex-wrap items-center justify-between gap-3 border-t border-neutral-100 bg-subtle/50 px-5 py-3">
              <p className="flex flex-wrap items-center gap-x-3 text-xs text-ink-muted">
                <span>
                  {formatCount(requestable.length)} part{requestable.length === 1 ? "" : "s"} without drawing
                  {chosen.length ? `: ${formatCount(chosen.length)} ticked to ask Deere for it.` : ": tick “Ask Deere for the drawing” on the part to ask for it."}
                </span>
                {requestable.length > 1 && (
                  <button type="button" className="font-medium text-accent hover:underline"
                          onClick={() => setPicked(chosen.length === requestable.length ? [] : requestable.map((l) => l.id))}>
                    {chosen.length === requestable.length ? "Untick all" : `Tick all ${formatCount(requestable.length)}`}
                  </button>
                )}
              </p>
              <Button size="sm" variant={chosen.length ? "primary" : "secondary"} disabled={chosen.length === 0 || !!busy} onClick={() => { setConfirmError(null); setConfirming(true); }}
                      title={chosen.length ? undefined : "Tick “Ask Deere for the drawing” on a part first"}>
                {chosen.length ? `Request drawing (${chosen.length})…` : "Request drawing…"}
              </Button>
            </div>
          )}
        </section>}

        {section === "log" && <section className="overflow-hidden rounded-lg border border-line bg-white shadow-card"><RfqLog rfqId={rfq.id} /></section>}

        {/* RFQ details also shows Deere's own row of the RFQ list file, as it came (to check the details above against). */}
        {section === "details" && <section className="overflow-hidden rounded-lg border border-line bg-white shadow-card">
          <h3 className="border-b border-neutral-100 px-5 py-3 text-xs font-semibold uppercase tracking-wider text-ink-muted">
            Row in the JDSN dump <span className="ml-1 font-normal normal-case tracking-normal text-ink-faint">as Deere sent it</span>
          </h3>
          <dl className="divide-y divide-neutral-100">
            {Object.entries(rfq.row_data).map(([k, v]) => (
              <div key={k} className="grid gap-1 px-5 py-2 text-sm sm:grid-cols-[10rem_1fr] sm:gap-4">
                <dt className="text-ink-muted">{k}</dt>
                <dd className="whitespace-pre-line break-words text-ink">
                  {/* Deere's cell runs the part numbers together ("JXA1JXA2More Exist"): the ones read from it, one by one. */}
                  {k === "Part Number(s)" && rfq.part_numbers.length > 0 ? <>{rfq.part_numbers.join(", ")}{rfq.parts_cut_short && <span className="text-ink-muted"> (more exist)</span>}</> : v ?? dash}
                </dd>
              </div>
            ))}
          </dl>
        </section>}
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

// The RFQ panel's first line: how long until it is due, and where its parts stand (SASH PN, drawings, Quote / NQ).
function RfqSummary({ rfq, lines }: { rfq: Rfq; lines?: RfqLine[] }) {
  const today = todayDeere();
  const days = rfq.due_date ? Math.round((Date.parse(rfq.due_date) - Date.parse(today)) / 86_400_000) : null;
  const due = days === null ? "No due date" : days < 0 ? `${formatCount(-days)} day${days === -1 ? "" : "s"} past due` : days === 0 ? "Due today" : `Due in ${formatCount(days)} day${days === 1 ? "" : "s"}`;
  const drawings = (lines ?? []).flatMap((l) => l.drawings);
  const clean = drawings.filter((d) => d.sanitise_status === "ready" || d.sanitise_status === "approved").length;
  const facts: { label: string; value: string; tone: "ok" | "warn" | "plain" }[] = [
    { label: formatDate(rfq.due_date), value: due, tone: days !== null && days < 0 ? "warn" : days !== null && days <= 7 ? "warn" : "plain" },
  ];
  if (lines && lines.length > 0) {
    const numbered = lines.filter((l) => l.sash_pn).length;
    const decided = lines.filter((l) => l.decision).length;
    facts.push(
      { label: "SASH PN", value: `${numbered} of ${lines.length}`, tone: numbered === lines.length ? "ok" : "warn" },
      { label: "Drawings sanitised", value: `${clean} of ${drawings.length}`, tone: drawings.length > 0 && clean === drawings.length ? "ok" : "warn" },
      { label: "Quote / NQ decided", value: `${decided} of ${lines.length}`, tone: decided === lines.length ? "ok" : "warn" },
    );
  }
  const tones = { ok: "text-inc", warn: "text-tint-amber-ink", plain: "text-ink" };
  return (
    <div className="grid grid-cols-2 overflow-hidden rounded-lg border border-line bg-white shadow-card sm:grid-cols-4">
      {facts.map((f) => (
        <div key={f.label} className="border-b border-r border-neutral-100 px-4 py-2.5 last:border-r-0">
          <span className="block text-2xs font-medium uppercase tracking-wider text-ink-muted">{f.label}</span>
          <span className={`block text-sm font-semibold ${tones[f.tone]}`}>{f.value}</span>
        </div>
      ))}
    </div>
  );
}

// How many parts the RFQ has: the quote lines read from JDSN once its details are read (exact), otherwise the part
// numbers of the dump row, with "+" when JDSN cut that list short ("More Exist").
// The Parts cell of the RFQ list: the count (with Quote / NQ so far), then short status pills on one line: what is still
// to decide, and where the drawings stand (the hover says it in full).
function PartsSummary({ rfq }: { rfq: Rfq }) {
  const { lines, quote = 0, nq = 0, without_drawing: missing, not_downloaded: notDownloaded = 0, not_checked: notChecked = 0, requested } = rfq.line_counts;
  const read = Boolean(rfq.details_synced_at) && lines > 0;
  const open = lines - quote - nq;
  return (
    <div className="space-y-1.5">
      <div className="flex items-baseline gap-2">
        <PartCount rfq={rfq} />
        {read && quote + nq > 0 && <span className="tabular text-xs text-ink-muted" title="Quote / NQ decided so far">Q {formatCount(quote)} · NQ {formatCount(nq)}</span>}
      </div>
      <div className="flex gap-1">
        {read && (open > 0
          ? <Pill tone="amber" title={`Quote / NQ not decided on ${formatCount(open)} part${open === 1 ? "" : "s"} (Quote ${formatCount(quote)} · NQ ${formatCount(nq)})`}>{formatCount(open)} Q/NQ pending</Pill>
          : <Pill tone="green" title="Quote / NQ decided on every part">Q/NQ done</Pill>)}
        {/* "Drawings OK" only when every part's drawing file is in the app. */}
        {!rfq.details_synced_at ? <Pill title={rfq.no_quote ? undefined : "Drawings not checked yet: Get details from JDSN"}>{rfq.no_quote ? "No Quote" : "Not read yet"}</Pill>
          : missing + notDownloaded + notChecked === 0 ? <Pill tone="green" title="Every part's drawing is in the app">Drawings OK</Pill> : (<>
            {missing > 0 && <Pill tone="red" title={`No drawing in JDSN${requested ? ` (${formatCount(requested)} asked from Deere)` : ""}`}>{formatCount(missing)} no drawing</Pill>}
            {notDownloaded > 0 && <Pill tone="amber" title="JDSN has the drawing, but its file is not in the app yet: Read again from JDSN">{formatCount(notDownloaded)} not downloaded</Pill>}
            {notChecked > 0 && <Pill title="Drawing not checked yet in JDSN">{formatCount(notChecked)} not checked</Pill>}
          </>)}
      </div>
    </div>
  );
}

function Pill({ tone = "grey", title, children }: { tone?: "grey" | "green" | "amber" | "red"; title?: string; children: ReactNode }) {
  const style = { grey: "bg-neutral-100 text-ink-muted", green: "bg-status-ok-bg text-status-ok", amber: "bg-status-busy-bg text-status-busy", red: "bg-status-fail-bg text-status-fail" }[tone];
  const dot = { grey: "bg-neutral-400", green: "bg-status-ok", amber: "bg-status-busy", red: "bg-status-fail" }[tone];
  return (
    <span title={title} className={`inline-flex items-center gap-1.5 whitespace-nowrap rounded-full px-2 py-0.5 text-[11px] font-medium ${style}`}>
      <span aria-hidden className={`h-1.5 w-1.5 rounded-full ${dot}`} />{children}
    </span>
  );
}

function PartCount({ rfq }: { rfq: Rfq }) {
  const read = Boolean(rfq.details_synced_at) && rfq.line_counts.lines > 0;
  const count = read ? rfq.line_counts.lines : rfq.part_numbers.length;
  const more = !read && rfq.parts_cut_short;
  return (
    <span className="font-semibold text-ink" title={more ? "The RFQ list shows only the first parts: Get details from JDSN for the full count." : undefined}>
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
  // Three cells of the Drawings table: the file (name, status, warnings), the standards it references, the buttons.
  const status = isZip ? { text: "Zip file", hint: "The drawing PDFs inside it are given to their parts and sanitised there.", tone: "plain" as const }
    : !isPdf ? { text: "Not a PDF", hint: "A small picture, too small to read or clean: ask Deere for the PDF.", tone: "bad" as const }
    : sanitised ? { text: "Sanitised", hint: drawing.sanitised_at ? formatDateTime(drawing.sanitised_at) : "", tone: "ok" as const }
    : notClean ? { text: "Not clean", hint: "Kept out of the packs: see why below.", tone: "bad" as const }
    : !sashPn ? { text: "Needs SASH PN", hint: "Choose the commodity letter on the Working sheet, then it is sanitised.", tone: "warn" as const }
    : { text: "Waiting", hint: "Sanitised automatically after the sync, or press Sanitise.", tone: "plain" as const };
  const pill = { ok: "bg-inc-bg text-inc", warn: "bg-tint-amber text-tint-amber-ink", bad: "bg-dec-bg text-dec", plain: "bg-subtle text-ink-muted" }[status.tone];
  // Small real buttons, all the same size; the sanitised copy is the one filled button.
  const btn = "inline-flex h-7 items-center gap-1 rounded-md border border-neutral-300 bg-white px-2 text-xs font-semibold text-ink shadow-xs transition-colors hover:border-neutral-400 hover:bg-neutral-50 disabled:opacity-40";
  const primaryBtn = "inline-flex h-7 items-center gap-1 rounded-md border border-accent bg-accent px-2 text-xs font-semibold text-white shadow-xs transition-colors hover:bg-accent-hover";

  return (<>
    <td className="px-3 py-3 align-top">
      <div className="flex min-w-0 items-center gap-2">
        <FileIcon size={14} className="shrink-0 text-ink-faint" />
        <span className="truncate font-semibold text-ink" title={sanitised ? drawing.sanitised_filename ?? undefined : drawing.filename}>
          {sanitised ? drawing.sanitised_filename ?? "Sanitised drawing" : "Deere drawing"}
        </span>
      </div>
      <p className="mt-1 flex flex-wrap items-center gap-x-2 gap-y-0.5 pl-[22px] text-2xs text-ink-muted">
        <span className={`rounded-full px-2 py-0.5 font-semibold ${pill}`}>{status.text}</span>{status.hint}
      </p>
      {outdated && (
        <p className="mt-1.5 flex gap-1 rounded-md bg-dec-bg px-2 py-1 text-2xs font-medium text-dec">
          <AlertIcon size={12} className="mt-px shrink-0" />
          {sashPn ? `Shows the old SASH PN (${drawing.sanitised_filename ?? "another number"}); the part is now ${sashPn}: press Sanitise again.`
            : "Sanitised under an old SASH PN and the part has none now: give it a SASH PN, then Sanitise again."}
        </p>
      )}
      {drawing.sanitise_warnings.length > 0 && (sanitised || notClean) && (
        <ul className="mt-1.5 space-y-0.5 rounded-md bg-tint-amber/50 px-2 py-1 text-2xs text-tint-amber-ink">
          {drawing.sanitise_warnings.map((w, i) => <li key={i} className="flex gap-1"><AlertIcon size={12} className="mt-px shrink-0" />{w}</li>)}
        </ul>
      )}
    </td>
    <td className="px-3 py-3 align-top">
      {standards.length > 0 ? (
        <div className="flex flex-wrap gap-1.5">
          {standards.map((st) => (
            <button key={st.id} type="button" title={`Open the standard ${st.reference}`}
                    className="inline-flex h-7 items-center gap-1 whitespace-nowrap rounded-md border border-line bg-subtle px-2 text-xs font-semibold text-ink hover:border-neutral-400 hover:bg-white"
                    onClick={() => setViewing({
                      url: `/api/rfqs/${rfqId}/standards/${st.id}?inline=1`, downloadUrl: `/api/rfqs/${rfqId}/standards/${st.id}`,
                      title: `Standard · ${partNumber ?? "Drawing"} · ${st.reference}`,
                    })}>
              <FileIcon size={12} />{st.reference}
            </button>
          ))}
        </div>
      ) : <span className="text-xs text-ink-faint">{drawing.standards.length > 0 ? "Not downloaded yet" : "None"}</span>}
    </td>
    <td className="px-3 py-3 pr-5 align-top">
      <div className="flex justify-end gap-1.5 whitespace-nowrap">
        {sanitised && (
          <button type="button" className={primaryBtn}
                  onClick={() => setViewing({ url: `${sanitisedUrl}?inline=1`, downloadUrl: sanitisedUrl, title: `Sanitised · ${partNumber ?? "Drawing"} · ${drawing.sanitised_filename ?? ""}` })}>
            <EyeIcon size={13} />View sanitised
          </button>
        )}
        <button type="button" className={btn}
                onClick={() => isPdf ? setViewing({ url: `${originalUrl}?inline=1`, downloadUrl: originalUrl, title: `Original · ${partNumber ?? "Drawing"} · ${drawing.filename}` }) : window.open(originalUrl, "_blank")}>
          {isPdf ? "Original" : "Download original"}
        </button>
        {isPdf && (
          <button type="button" onClick={sanitise} disabled={sanitising} title="Sanitise this drawing now, with the part's current SASH PN" className={btn}>
            <RefreshIcon size={13} className={sanitising ? "animate-spin" : ""} />{sanitising ? "Sanitising…" : sanitised ? "Sanitise again" : "Sanitise"}
          </button>
        )}
      </div>
      {viewing && <PdfViewer url={viewing.url} title={viewing.title} downloadUrl={viewing.downloadUrl} onClose={() => setViewing(null)} />}
    </td>
  </>);
}

// The Parts tab's Drawing column: one coloured word for where the part's drawing stands; a click opens the Drawings tab.
function DrawingStatus({ line, onOpen }: { line: RfqLine; onOpen: () => void }) {
  const clean = (d: RfqLine["drawings"][number]) => d.sanitise_status === "ready" || d.sanitise_status === "approved";
  const bare = (v: string | null) => (v ?? "").toUpperCase().replace(/[^A-Z0-9]/g, "");
  const current = (d: RfqLine["drawings"][number]) => clean(d) && !!line.sash_pn && bare(d.sanitised_filename).startsWith(bare(line.sash_pn));
  const [text, tone] = line.drawing_status === "unknown" ? ["Not read yet", "plain"]
    : line.drawing_status === "none" ? (line.comment_status === "posted" ? ["Requested from Deere", "plain"] : line.comment_status === "queued" ? ["Request confirmed", "warn"] : ["No drawing", "bad"])
    : line.drawings.length === 0 ? ["Not downloaded", "warn"]
    : line.drawings.every(current) ? ["Sanitised", "ok"]
    : !line.sash_pn ? ["Needs SASH PN", "warn"] : ["To sanitise", "warn"];
  const style = { ok: "bg-inc-bg text-inc", warn: "bg-tint-amber text-tint-amber-ink", bad: "bg-dec-bg text-dec", plain: "bg-subtle text-ink-muted" }[tone];
  return (
    <button type="button" onClick={onOpen} title="Open the Drawings tab" className={`inline-flex items-center gap-1 rounded-full px-2.5 py-0.5 text-xs font-semibold hover:ring-2 hover:ring-neutral-200 ${style}`}>
      {text}{line.drawings.length > 1 ? ` (${line.drawings.length})` : ""}<span aria-hidden>›</span>
    </button>
  );
}

// A part with no drawing row in the Drawings table: not read yet, not downloaded, or where the "no drawing" comment stands.
// `pick`: a part without drawing that may get the "no drawing" comment: its tick sits here, beside "No drawing" (not in a
// column of its own that would stay empty for every part with a drawing).
function DrawingCell({ line, onTakeBack, pick }: {
  line: RfqLine; onTakeBack: () => void; pick?: { checked: boolean; onToggle: () => void };
}) {
  const tick = pick && (
    <label className={`mt-2 flex w-fit cursor-pointer items-center gap-2 rounded-md border px-2.5 py-1 text-xs font-semibold transition-colors ${
      pick.checked ? "border-accent bg-accent/5 text-accent" : "border-neutral-300 bg-white text-ink hover:border-neutral-400 hover:bg-neutral-50"}`}>
      <input type="checkbox" checked={pick.checked} onChange={pick.onToggle} className="h-3.5 w-3.5 accent-[var(--color-accent)]"
             aria-label={`Ask Deere for the drawing of ${line.part_number ?? `Quote # ${line.quote_number}`}`} />
      Ask Deere for the drawing
    </label>
  );
  if (line.drawing_status === "unknown") return <span className="text-ink-faint">Not read yet</span>;
  if (line.drawing_status === "found") return <span className="text-xs text-tint-amber-ink">Listed in JDSN, not downloaded yet: Read again from JDSN to get it.</span>;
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
          {tick}
        </span>
      );
    default:
      return <div><Badge tone="down">No drawing</Badge>{tick}</div>;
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
