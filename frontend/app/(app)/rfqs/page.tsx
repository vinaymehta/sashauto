"use client";

import { useEffect, useRef, useState, type ReactNode } from "react";
import { api, ApiError } from "@/lib/api";
import { formatCount, formatDate, formatDateOnly, formatDateTime, formatQty, todayIst } from "@/lib/format";
import type { Rfq, RfqCommodity, RfqDetail, RfqDumpInfo, RfqEntity, RfqLine, RfqsPage, RfqSyncStatus } from "@/lib/types";
import Link from "next/link";
import { AlertIcon, CalendarIcon, CheckIcon, DownloadIcon, FileIcon, FileSearchIcon, PlusIcon, RefreshIcon, SparkIcon, TableIcon, TrashIcon, UploadIcon } from "@/components/icons";
import { ConfirmDialog } from "@/components/ui/confirm-dialog";
import { Kpi } from "@/components/upload-summary";
import { useToast } from "@/components/toast";
import { useApi, useDebounced } from "@/components/use-api";
import { useListQuery } from "@/components/use-list-query";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Alert, EmptyState, Spinner } from "@/components/ui/feedback";
import { Select } from "@/components/ui/field";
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
const FLAG_LABEL: Record<string, string> = {
  new: "New in the latest dump", due_changed: "Due date changed", due_soon: "Due in 7 days, not submitted", not_submitted: "Quote not submitted",
  no_drawing: "A part without drawing", no_details: "Parts not read from JDSN yet",
};
const dash = <span className="text-ink-faint">—</span>;
const SYNC_POLL_MS = 5000;

// RFQs (SOP "JDSN RFQ Download, RFQ Preparation and Drawing Sanitisation", Part A and the tracker of Part C): every open
// John Deere RFQ of SASH India and SASH Inc from the JDSN RFQ dumps, with Entity, RFQ No., Part Category, Due Date and
// Quote Submitted. RFQs new in the latest dump and changed due dates are highlighted. Sync from JDSN downloads both
// dumps (the RFQ sync, run by hand for now); Upload RFQ dump reads one downloaded by hand. Only users with RFQ access
// see this page (the menu hides it and the server refuses everyone else).
export default function RfqsPage() {
  const notify = useToast();
  const list = useListQuery({}, 100, { key: "due_date", direction: "asc" });
  const [search, setSearch] = useState("");
  const q = useDebounced(search.trim());
  const entity = list.filters.entity ?? "";
  const status = list.filters.status ?? "open";
  const flag = list.filters.flag ?? "";
  const { data, error, loading, reload } = useApi<RfqsPage>("/api/rfqs", {
    entity, status, flag, q, sort: list.sort, direction: list.direction, page: list.page, per_page: list.perPage, today: todayIst(),
  });
  const [uploading, setUploading] = useState(false);
  const [letters, setLetters] = useState(false);
  const [viewing, setViewing] = useState<Rfq | null>(null);
  const sync = useRfqSync(reload);
  // The RFQ list, or what went wrong in the last JDSN sync (its own tab, so the list is not pushed down).
  const [tab, setTab] = useState<"rfqs" | "problems">("rfqs");
  const problems = syncProblems(sync);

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
  // Which chip of the status bar matches the filters now (it is highlighted).
  const barKind: BarKind | null = status === "closed" && !flag ? "closed" : status !== "open" ? null
    : flag === "new" || flag === "due_changed" ? flag : !flag && !q ? "all" : null;
  const filtered = !!(q || flag || entity || status !== "open");
  return (
    <>
      <PageHeader title="RFQs" description="Open John Deere RFQs of SASH India and SASH Inc, from the JDSN RFQ list."
                  actions={<>
                    <Button onClick={() => setLetters(true)} title="The letters new SASH part numbers are built with">Commodity letters</Button>
                    <Button onClick={() => setUploading(true)}><UploadIcon size={15} className="text-ink-muted" />Upload RFQ dump</Button>
                    <SyncButton sync={sync} />
                  </>} />
      <SyncBar dumps={data?.dumps} sync={sync} problems={problems.length} onShowProblems={() => setTab("problems")}
               picked={{ entity, kind: barKind }} onPick={(e, kind) => {
        // A count in the bar shows those RFQs: the entity's open list, its new ones, its moved due dates, or its closed ones.
        list.setFilter("entity", e);
        list.setFilter("status", kind === "closed" ? "closed" : "open");
        list.setFilter("flag", kind === "new" || kind === "due_changed" ? kind : "");
        setSearch("");
        setTab("rfqs");
      }} />
      <div className="mb-4 border-b border-line">
        <Tabs active={tab} onChange={setTab} tabs={[
          { key: "rfqs", label: "RFQs", icon: <FileSearchIcon size={15} />, count: counts?.open ?? null },
          { key: "problems", label: "Sync problems", icon: <AlertIcon size={15} />, count: problems.length || null },
        ]} />
      </div>
      {tab === "problems" ? <SyncProblems problems={problems} sync={sync} /> : <>
      {counts && (
        <dl className="mb-5 grid grid-cols-2 gap-4 sm:grid-cols-3 xl:grid-cols-5">
          <Kpi label="Open RFQs" value={formatCount(counts.open)} hint={entity ? SHORT[entity as RfqEntity] : "Both entities"} icon={<FileSearchIcon size={16} />}
               tint="violet" onClick={() => { list.setFilter("flag", ""); list.setFilter("status", "open"); }} />
          <Kpi label="New in the latest dump" value={formatCount(counts.new)} hint="First listed in the last download" icon={<PlusIcon size={16} />}
               tint="inc" onClick={() => list.setFilter("flag", "new")} />
          <Kpi label="Due date changed" value={formatCount(counts.due_changed)} hint="Quote due date moved in the last download" icon={<CalendarIcon size={16} />}
               tint="amber" onClick={() => list.setFilter("flag", "due_changed")} />
          <Kpi label="Due in 7 days" value={formatCount(counts.due_soon)} hint="Quote not submitted yet" icon={<AlertIcon size={16} />}
               tint="dec" onClick={() => list.setFilter("flag", "due_soon")} />
          <Kpi label="RFQs with parts without drawing" value={formatCount(counts.no_drawing)} hint={`${formatCount(counts.no_details)} not read from JDSN yet`} icon={<FileIcon size={16} />}
               tint="aqua" onClick={() => list.setFilter("flag", "no_drawing")} />
        </dl>
      )}
      <Panel flush>
        <ListToolbar wrap summary={data ? <>
          {formatCount(data.meta.total)} RFQ{data.meta.total === 1 ? "" : "s"}
          {flag && <> · {FLAG_LABEL[flag]} <button type="button" onClick={() => list.setFilter("flag", "")} className="ml-1 font-medium text-accent hover:underline">Clear</button></>}
        </> : ""}>
          <div role="radiogroup" aria-label="Entity" className="inline-flex rounded-md border border-line bg-subtle p-0.5">
            {[{ key: "", short: "Both" }, ...ENTITIES].map((e) => (
              <button key={e.key} type="button" role="radio" aria-checked={entity === e.key} onClick={() => list.setFilter("entity", e.key)}
                      className={`rounded px-3 py-1 text-sm font-medium transition-colors ${entity === e.key ? "bg-white text-ink shadow-sm" : "text-ink-muted hover:text-ink"}`}>
                {e.key ? SHORT[e.key as RfqEntity] : e.short}
              </button>
            ))}
          </div>
          <Select aria-label="Status" value={status} onChange={(e) => list.setFilter("status", e.target.value)} className="h-9 w-48 text-sm">
            <option value="open">Open in JDSN</option>
            <option value="closed">No longer listed{counts ? ` (${formatCount(counts.closed)})` : ""}</option>
            <option value="all">All</option>
          </Select>
          <SearchInput label="Search RFQs" placeholder="Search RFQ, description, part or category" value={search}
                       onSearch={(v) => { setSearch(v); list.resetPage(); }} className="w-full sm:w-72" />
        </ListToolbar>
        {error ? (
          <div className="p-4"><Alert title="Could not load the RFQs">{error.message}</Alert></div>
        ) : loading && !data ? (
          <TableSkeleton rows={8} columns={7} />
        ) : data && data.data.length === 0 ? (
          <EmptyState title={filtered ? "No RFQs match" : "No RFQs yet"}
                      description={filtered ? "Try a different search or filter." : "Sync from JDSN, or upload the RFQ list downloaded from JDSN (Quote Search → By RFQ → Table Options → Excel Download)."} />
        ) : data ? (
          <div className={`transition-opacity duration-200 ${loading ? "opacity-50" : ""}`}>
            {/* Fits a 1440px screen with the menu open; narrower screens scroll the table sideways inside its card. */}
            <Table fixed minWidth="min-w-[1140px]" stickyHeader>
              <colgroup>
                <col className="w-32" /><col className="w-32" /><col /><col className="w-36" /><col className="w-44" /><col className="w-36" /><col className="w-44" />
              </colgroup>
              <thead>
                <tr>
                  <SortTh label="Entity" sortKey="entity" sort={list.sort} direction={list.direction} onSort={list.toggleSort} />
                  <SortTh label="RFQ No." sortKey="rfq_number" sort={list.sort} direction={list.direction} onSort={list.toggleSort} />
                  <Th>Description</Th>
                  <Th>Parts</Th>
                  <SortTh label="Part category" sortKey="part_category" sort={list.sort} direction={list.direction} onSort={list.toggleSort} />
                  <SortTh label="Due date" sortKey="due_date" sort={list.sort} direction={list.direction} onSort={list.toggleSort} />
                  <Th>Quote submitted</Th>
                </tr>
              </thead>
              <tbody>
                {data.data.map((rfq) => (
                  <Row key={rfq.id} rfq={rfq} onOpen={() => setViewing(rfq)} onSave={save} />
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

// One RFQ. New in the latest dump: green; due date changed: amber (the old date struck through). Part category is typed
// in place (saved when the box is left); Quote submitted is a Y / N switch. Clicking elsewhere on the row opens its panel.
function Row({ rfq, onOpen, onSave }: { rfq: Rfq; onOpen: () => void; onSave: (rfq: Rfq, body: object, done: string) => void }) {
  const today = todayIst();
  const overdue = !!rfq.due_date && rfq.due_date < today && !rfq.quote_submitted && rfq.open;
  const tint = !rfq.open ? "opacity-60" : rfq.new ? "bg-inc-bg/40" : rfq.due_changed ? "bg-tint-amber/40" : "";
  return (
    <tr onClick={onOpen} aria-haspopup="dialog" className={`cursor-pointer text-sm transition-colors hover:bg-neutral-50 ${tint}`}>
      <Td className="py-3 align-top">
        <span className="block font-medium text-ink">{SHORT[rfq.entity]}</span>
        <span className="block text-xs text-ink-faint">{ENTITIES.find((e) => e.key === rfq.entity)?.code}</span>
      </Td>
      <Td className="py-3 align-top">
        <span className="block font-semibold text-ink">{rfq.rfq_number}</span>
        <span className="mt-1 flex flex-wrap gap-1">
          {rfq.new && <Badge tone="up">New</Badge>}
          {!rfq.open && <Badge>No longer listed</Badge>}
        </span>
      </Td>
      <Td className="whitespace-normal! py-3 align-top">
        <span className="line-clamp-2 break-words text-ink" title={rfq.description ?? undefined}>{rfq.description || dash}</span>
        {rfq.program && <span className="block truncate text-xs text-ink-muted">{rfq.program}</span>}
      </Td>
      <Td className="py-3 align-top">
        <span className="block font-medium">{formatCount(rfq.part_numbers.length)} part{rfq.part_numbers.length === 1 ? "" : "s"}</span>
        {!rfq.details_synced_at ? <span className="block text-xs text-ink-faint">Drawings not read yet</span>
          : rfq.line_counts.without_drawing > 0 ? (
            <span className="block text-xs font-medium text-dec">
              {formatCount(rfq.line_counts.without_drawing)} without drawing{rfq.line_counts.requested ? ` · ${formatCount(rfq.line_counts.requested)} requested` : ""}
            </span>
          ) : <span className="block text-xs text-inc">All drawings in</span>}
      </Td>
      <Td className="py-2 align-top" onClick={(e) => e.stopPropagation()}>
        <CategoryInput key={rfq.part_category ?? ""} rfq={rfq} onSave={onSave} />
      </Td>
      <Td className="py-3 align-top">
        <span className={`block font-medium ${overdue ? "text-dec" : "text-ink"}`}>{rfq.due_date ? formatDate(rfq.due_date) : dash}</span>
        {rfq.due_changed && rfq.previous_due_date && (
          <span className="mt-0.5 flex flex-wrap items-center gap-1 text-xs">
            <span className="text-ink-faint line-through">{formatDate(rfq.previous_due_date)}</span>
            <Badge tone="warn">Changed</Badge>
          </span>
        )}
        {overdue && <span className="block text-xs text-dec">Past due</span>}
      </Td>
      <Td className="py-2 align-top" onClick={(e) => e.stopPropagation()}>
        <SubmittedSwitch rfq={rfq} onSave={onSave} />
      </Td>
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

// Under the header: the last JDSN dump of each entity, the sync running (with the SMS OTP box when Deere asks for it)
// or why the last sync failed.
type BarKind = "all" | "new" | "due_changed" | "closed";
const CHIP_TONE: Record<BarKind, string> = {
  all: "border-line bg-white text-ink hover:border-neutral-300 hover:bg-subtle",
  new: "border-inc/25 bg-inc-bg text-inc hover:border-inc/50",
  due_changed: "border-tint-amber-ink/25 bg-tint-amber text-tint-amber-ink hover:border-tint-amber-ink/50",
  closed: "border-line bg-subtle text-ink-muted hover:border-neutral-300 hover:text-ink",
};

// What went wrong in the last JDSN sync (none while one runs): the sync itself, an entity's list, each RFQ not read.
type SyncProblem = { key: string; title: string; message?: string | null; tone: "error" | "info" };
function syncProblems({ status, busy }: RfqSyncState): SyncProblem[] {
  if (!status || busy) return [];
  const out: SyncProblem[] = [];
  if (status.state === "failed") out.push({ key: "sync", title: "The last JDSN sync failed", message: status.error, tone: "error" });
  status.results?.filter((r) => r.status === "failed").forEach((r) => out.push({ key: `list-${r.entity}`, title: `${SHORT[r.entity]}: RFQ list not downloaded`, message: r.message, tone: "error" }));
  status.details?.filter((d) => d.status !== "read").forEach((d) => out.push({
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

// One count of the bar as a chip: clicking it shows those RFQs (highlighted while shown); a 0 is a quiet, unclickable chip.
function Chip({ n, label, kind, active, onClick }: { n: number; label: string; kind: BarKind; active: boolean; onClick: () => void }) {
  if (!n) {
    return (
      <span className="inline-flex items-center gap-1 rounded-full border border-dashed border-line px-2.5 py-1 text-xs text-ink-faint">
        <span className="tabular font-semibold">0</span>{label}
      </span>
    );
  }
  return (
    <button type="button" onClick={onClick} aria-pressed={active} title={`Show ${active ? "" : "these "}${formatCount(n)} RFQ${n === 1 ? "" : "s"}`}
            className={`inline-flex items-center gap-1 rounded-full border px-2.5 py-1 text-xs font-medium transition-all ${CHIP_TONE[kind]} ${
              active ? "ring-2 ring-accent/40 ring-offset-1" : ""}`}>
      <span className="tabular font-semibold">{formatCount(n)}</span>{label}
    </button>
  );
}

function SyncBar({ dumps, sync, problems, onShowProblems, onPick, picked }: {
  dumps?: Record<RfqEntity, RfqDumpInfo | null>; sync: RfqSyncState; problems: number; onShowProblems: () => void;
  onPick: (entity: RfqEntity, kind: BarKind) => void; picked: { entity: string; kind: BarKind | null };
}) {
  const { status, busy, reload } = sync;
  return (
    <section className="mb-5 overflow-hidden rounded-xl border border-line bg-white shadow-card">
      <div className="grid gap-px bg-line sm:grid-cols-2">
        {ENTITIES.map((e) => {
          const d = dumps?.[e.key];
          return (
            <div key={e.key} className="bg-white px-4 py-3.5 sm:px-5">
              <div className="flex flex-wrap items-baseline justify-between gap-x-3 gap-y-0.5">
                <p className="text-sm font-semibold text-ink">{e.label} <span className="ml-1 text-xs font-normal text-ink-faint">{e.code}</span></p>
                {d && (
                  <p className="text-xs text-ink-muted" title={d.filename}>
                    Last list {formatDateTime(d.created_at)} · {d.source === "jdsn" ? "JDSN sync" : `uploaded by ${d.uploaded_by ?? "—"}`}
                  </p>
                )}
              </div>
              {d ? (
                <div className="mt-2.5 flex flex-wrap gap-1.5">
                  {([["all", d.rfqs, "open RFQs"], ["new", d.new, "new"], ["due_changed", d.due_changed, "due date changed"], ["closed", d.closed, "no longer listed"]] as const).map(([kind, n, label]) => (
                    <Chip key={kind} n={n} label={label} kind={kind} active={picked.entity === e.key && picked.kind === kind} onClick={() => onPick(e.key, kind)} />
                  ))}
                </div>
              ) : <p className="mt-1.5 text-sm text-ink-muted">No RFQ list yet: sync from JDSN or upload one.</p>}
            </div>
          );
        })}
      </div>
      {status && (busy || status.otp || problems > 0) && (
        <div className="border-t border-line px-4 py-3 sm:px-5">
          {busy && !status.otp && (
            <p className="flex items-center gap-2 text-sm text-ink"><Spinner className="h-4 w-4" />
              {status.state === "queued" ? "Sync queued…"
                : `${status.step ?? (status.scope === "details" ? "Reading RFQs from JDSN" : "Downloading the RFQ lists from JDSN")} (started ${formatDateTime(status.started_at)}${status.by ? ` by ${status.by}` : ""})…`}
            </p>
          )}
          {status.otp && <OtpBox otp={status.otp} onSent={reload} />}
          {!busy && problems > 0 && (
            <p className="flex flex-wrap items-center gap-x-2 gap-y-1 text-sm text-ink">
              <AlertIcon size={15} className="text-dec" />
              {status.state === "failed" ? "The last JDSN sync failed" : "The last JDSN sync had problems"}
              <span className="text-ink-muted">({formatCount(problems)} item{problems === 1 ? "" : "s"}, {formatDateTime(status.finished_at)})</span>
              <button type="button" onClick={onShowProblems} className="font-medium text-accent hover:underline">See sync problems</button>
            </p>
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
// JDSN (the only thing ever written there) and the part shows "Drawing requested on <date>".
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

        <section className="overflow-hidden rounded-lg border border-line bg-white shadow-card">
          <header className="flex flex-wrap items-center justify-between gap-2 border-b border-neutral-100 px-5 py-3">
            <h3 className="text-xs font-semibold uppercase tracking-wider text-ink-muted">
              Parts and drawings{detail?.lines.length ? <span className="ml-2 normal-case tracking-normal">{formatCount(detail.lines.length)}</span> : null}
            </h3>
            <span className="text-xs text-ink-muted">
              {detail?.details_synced_at ? `Read from JDSN ${formatDateTime(detail.details_synced_at)}` : detail ? "Not read from JDSN yet" : ""}
            </span>
          </header>
          {error && <div className="p-4"><Alert title="Could not load the parts">{error.message}</Alert></div>}
          {detail?.details_error && <div className="px-5 pt-3"><Alert tone="warning" title="The last read from JDSN had problems"><span className="whitespace-pre-line">{detail.details_error}</span></Alert></div>}
          {!detail ? <p className="px-5 py-3 text-sm text-ink-muted">Loading…</p>
            : detail.lines.length === 0 ? (
              <div className="px-5 py-3 text-sm text-ink-muted">
                <p>Parts in the RFQ list: <span className="font-medium text-ink">{rfq.part_numbers.join(", ") || "none"}</span>.</p>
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
                      <th className="px-3 py-2">Part</th><th className="px-3 py-2">Description</th><th className="px-3 py-2 text-right">EAU</th>
                      <th className="px-3 py-2 text-right">MOQ</th><th className="px-3 py-2 pr-5">Drawing</th>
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
                          <td className="px-3 py-2.5 align-top">
                            <span className="block font-semibold text-ink">{l.part_number ?? dash}{l.revision && <span className="ml-1 text-xs font-normal text-ink-muted">rev {l.revision}</span>}</span>
                            <span className="block text-xs text-ink-faint">Quote # {l.quote_number}</span>
                          </td>
                          <td className="px-3 py-2.5 align-top text-ink">{l.description ?? dash}</td>
                          <td className="tabular px-3 py-2.5 text-right align-top">{l.eau ? formatQty(l.eau) : dash}</td>
                          <td className="tabular px-3 py-2.5 text-right align-top">{l.moq ? formatQty(l.moq) : dash}</td>
                          <td className="px-3 py-2.5 pr-5 align-top"><DrawingCell rfqId={rfq.id} line={l} onTakeBack={() => takeBack(l)} onChanged={reload} /></td>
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

// A part's drawings (download / view) or, without one, where the "no drawing" comment stands.
// One drawing: the original (download / view), and the SOP Part F sanitise flow — Sanitise, then view the cleaned copy
// and Approve or Reject it. A person must approve before a supplier gets it. PDFs open in the app's own viewer.
function DrawingRow({ rfqId, partNumber, drawing, onChanged }: {
  rfqId: number; partNumber: string | null; drawing: RfqLine["drawings"][number]; onChanged: () => void;
}) {
  const notify = useToast();
  const [viewing, setViewing] = useState<"original" | "sanitised" | null>(null);
  const [busy, setBusy] = useState(false);
  const isPdf = drawing.filename.toLowerCase().endsWith(".pdf");
  const s = drawing.sanitise_status;
  const BADGE: Record<string, { label: string; cls: string }> = {
    none: { label: "Not sanitised", cls: "bg-neutral-100 text-ink-muted" },
    ready: { label: "Needs check", cls: "bg-tint-amber text-tint-amber-ink" },
    approved: { label: "Approved for supplier", cls: "bg-inc-bg text-inc" },
    rejected: { label: "Rejected", cls: "bg-dec-bg text-dec" },
  };
  const size = drawing.byte_size > 0 ? `${Math.max(1, Math.round(drawing.byte_size / 1024))} KB` : null;

  async function act(path: string, body: object, done: string) {
    setBusy(true);
    try {
      await api.post(`/api/rfqs/${rfqId}/drawings/${drawing.id}/${path}`, body);
      notify(done);
      onChanged();
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not do that.", "error");
    } finally {
      setBusy(false);
    }
  }
  // The requirement note is read from the downloaded standard automatically — nothing is typed here.
  const sanitise = (done: string) => act("sanitise", {}, done);
  const ghost = "rounded-md px-2 py-1 text-xs font-medium text-ink-muted transition-colors hover:bg-subtle hover:text-ink disabled:opacity-40";

  return (
    <div className="overflow-hidden rounded-lg border border-line bg-white shadow-sm">
      {/* File row */}
      <div className="flex items-center gap-2.5 border-b border-neutral-100 bg-subtle/40 px-3 py-2.5">
        <span aria-hidden className="flex h-8 w-8 shrink-0 items-center justify-center rounded-md bg-white text-ink-faint shadow-sm"><FileIcon size={16} /></span>
        <a href={`/api/rfqs/${rfqId}/drawings/${drawing.id}`} className="min-w-0 flex-1 truncate text-sm font-semibold text-ink hover:text-accent hover:underline" title={`Download ${drawing.filename}`}>
          {drawing.filename}
        </a>
        {size && <span className="shrink-0 rounded-full bg-white px-2 py-0.5 text-2xs font-medium text-ink-faint shadow-sm">{size}</span>}
        {isPdf && <button type="button" onClick={() => setViewing("original")} className={`${ghost} shrink-0`}>View</button>}
      </div>

      {isPdf && (
        <div className="space-y-2.5 px-3 py-2.5">
          {/* Status + actions */}
          <div className="flex flex-wrap items-center gap-2">
            <span className={`inline-flex items-center rounded-full px-2.5 py-0.5 text-2xs font-semibold ${BADGE[s].cls}`}>{BADGE[s].label}</span>
            {busy && <Spinner className="h-3.5 w-3.5" />}
            <span className="ml-auto flex flex-wrap items-center gap-1.5">
              {(s === "ready" || s === "approved") && <button type="button" onClick={() => setViewing("sanitised")} className={ghost}>View cleaned</button>}
              {(s === "none" || s === "rejected") && <button type="button" disabled={busy} onClick={() => sanitise("Drawing sanitised. Check it, then approve.")} className="inline-flex items-center gap-1 rounded-md bg-accent px-2.5 py-1 text-xs font-semibold text-white transition-colors hover:bg-accent/90 disabled:opacity-40"><SparkIcon size={13} />{s === "rejected" ? "Sanitise again" : "Sanitise"}</button>}
              {s === "ready" && <>
                <button type="button" disabled={busy} onClick={() => sanitise("Re-sanitised.")} className={ghost}>Re-sanitise</button>
                <button type="button" disabled={busy} onClick={() => act("sanitise_decision", { decision: "reject" }, "Rejected.")} className="rounded-md px-2 py-1 text-xs font-medium text-dec transition-colors hover:bg-dec-bg disabled:opacity-40">Reject</button>
                <button type="button" disabled={busy} onClick={() => act("sanitise_decision", { decision: "approve" }, "Approved for the supplier.")} className="inline-flex items-center gap-1 rounded-md bg-inc px-2.5 py-1 text-xs font-semibold text-white transition-colors hover:bg-inc/90 disabled:opacity-40"><CheckIcon size={13} />Approve</button>
              </>}
              {s === "approved" && <button type="button" disabled={busy} onClick={() => act("sanitise_decision", { decision: "reject" }, "Approval taken back.")} className={ghost}>Take back</button>}
            </span>
          </div>
          {drawing.sanitise_warnings.length > 0 && (
            <ul className="space-y-0.5 rounded-md border border-tint-amber bg-tint-amber/30 px-2.5 py-1.5 text-2xs text-tint-amber-ink">
              {drawing.sanitise_warnings.map((w, i) => <li key={i} className="flex gap-1"><AlertIcon size={12} className="mt-px shrink-0" />{w}</li>)}
            </ul>
          )}

          {/* Deere standards → requirement notes (filled automatically from the downloaded standard) */}
          {drawing.standards.length > 0 && (s === "none" || s === "ready" || s === "rejected") && (
            <div className="rounded-md border border-line bg-subtle/60 p-3">
              <p className="text-2xs font-semibold uppercase tracking-wider text-ink-muted">Deere standards referenced</p>
              <p className="mt-0.5 text-2xs text-ink-faint">The reference is removed from the drawing. The requirement note is filled from the standard (downloaded from JDSN) and added as a plain note — no Deere standard number. Check it and put in the exact requirement the drawing points to (SOP Part F, step 8).</p>
              <div className="mt-2.5 space-y-2">
                {drawing.standards.map((st) => <StandardNote key={st.id} rfqId={rfqId} standard={st} onChanged={onChanged} />)}
              </div>
            </div>
          )}
        </div>
      )}
      {viewing === "original" && (
        <PdfViewer url={`/api/rfqs/${rfqId}/drawings/${drawing.id}?inline=1`} title={`Original · ${partNumber ?? "Drawing"} · ${drawing.filename}`}
                   downloadUrl={`/api/rfqs/${rfqId}/drawings/${drawing.id}`} onClose={() => setViewing(null)} />
      )}
      {viewing === "sanitised" && (
        <PdfViewer url={`/api/rfqs/${rfqId}/drawings/${drawing.id}/sanitised?inline=1`} title={`Cleaned (for supplier) · ${drawing.sanitised_filename ?? ""}`}
                   downloadUrl={`/api/rfqs/${rfqId}/drawings/${drawing.id}/sanitised`} onClose={() => setViewing(null)} />
      )}
    </div>
  );
}

// Why a standard has no file to view.
const STANDARD_STATUS: Record<string, string> = {
  pending: "Not downloaded yet",
  failed: "Download failed: retried on the next run",
  not_found: "Not on JDSN: ask SASH",
  withdrawn: "Withdrawn on JDSN: ask SASH",
};

// One Deere standard reference on a drawing and its requirement note: filled from the downloaded standard, and editable
// so a person can put in the exact requirement the drawing points to. Saving it means the drawing is sanitised again.
function StandardNote({ rfqId, standard, onChanged }: {
  rfqId: number; standard: RfqLine["drawings"][number]["standards"][number]; onChanged: () => void;
}) {
  const notify = useToast();
  const [editing, setEditing] = useState(false);
  const [text, setText] = useState(standard.requirement ?? "");
  const [saving, setSaving] = useState(false);
  const points = (standard.requirement ?? "").split("\n").map((l) => l.trim()).filter(Boolean);

  async function save() {
    setSaving(true);
    try {
      await api.patch(`/api/rfqs/${rfqId}/standards/${standard.id}`, { requirement: text });
      notify("Note saved. Sanitise the drawing again to put it on.");
      setEditing(false);
      onChanged();
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not save the note.", "error");
    } finally {
      setSaving(false);
    }
  }

  return (
    <div className="rounded-md border border-line bg-white p-2.5">
      <div className="flex items-center justify-between gap-2">
        <span className="inline-flex items-center rounded bg-neutral-200/70 px-1.5 py-0.5 text-2xs font-semibold text-ink">{standard.reference}</span>
        <span className="flex items-center gap-3">
          {!editing && !standard.drawing_practice && <button type="button" onClick={() => { setText(standard.requirement ?? ""); setEditing(true); }} className="text-2xs font-medium text-accent hover:underline">Edit note</button>}
          {standard.has_file
            ? <a href={`/api/rfqs/${rfqId}/standards/${standard.id}?inline=1`} target="_blank" rel="noopener" className="text-2xs font-medium text-accent hover:underline" title="Open the downloaded standard PDF">View standard</a>
            : <span className="text-2xs text-ink-faint">{STANDARD_STATUS[standard.status ?? ""] ?? "Not downloaded yet"}</span>}
        </span>
      </div>
      {standard.drawing_practice ? (
        <p className="mt-1.5 text-xs text-ink-muted">Drawing-practice standard (title block): the reference is removed; it holds nothing a supplier makes, so no note is added (SOP Part F, step 8).</p>
      ) : editing ? (
        <div className="mt-1.5 space-y-1.5">
          <textarea value={text} onChange={(e) => setText(e.target.value)} rows={4}
                    placeholder="One requirement per line, e.g. Hardness 38-45 HRC"
                    className="w-full rounded-md border border-line px-2 py-1.5 text-xs text-ink focus:border-accent focus:outline-none" />
          <div className="flex justify-end gap-1.5">
            <button type="button" disabled={saving} onClick={() => setEditing(false)} className="rounded-md px-2 py-1 text-xs font-medium text-ink-muted hover:bg-subtle disabled:opacity-40">Cancel</button>
            <button type="button" disabled={saving} onClick={save} className="rounded-md bg-accent px-2.5 py-1 text-xs font-semibold text-white hover:bg-accent/90 disabled:opacity-40">Save note</button>
          </div>
        </div>
      ) : points.length > 0 ? (
        <ol className="mt-1.5 list-decimal space-y-0.5 pl-5 text-xs text-ink">
          {points.map((p, i) => <li key={i}>{p}</li>)}
        </ol>
      ) : (
        <p className="mt-1.5 text-xs italic text-ink-faint">No note yet: the standard is not downloaded, or nothing usable was found in it. Use Edit note.</p>
      )}
    </div>
  );
}

function DrawingCell({ rfqId, line, onTakeBack, onChanged }: { rfqId: number; line: RfqLine; onTakeBack: () => void; onChanged: () => void }) {
  if (line.drawing_status === "unknown") return <span className="text-ink-faint">Not read yet</span>;
  if (line.drawing_status === "found") {
    return (
      <ul className="space-y-1.5">
        {line.drawings.map((d) => <li key={d.id}><DrawingRow rfqId={rfqId} partNumber={line.part_number} drawing={d} onChanged={onChanged} /></li>)}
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
// RFQ's parts are numbered again after a change.
function CommoditySheet({ onClose }: { onClose: () => void }) {
  const notify = useToast();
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
      <div className="overflow-hidden rounded-lg border border-line">
        <table className="w-full text-sm">
          <thead><tr className="border-b border-line bg-subtle text-left text-xs font-semibold uppercase tracking-wider text-ink-muted">
            <th className="w-16 px-4 py-2">Letter</th><th className="px-3 py-2">Commodity</th><th className="px-3 py-2">Words in the description</th>
            <th className="w-24 px-3 py-2 text-right">Parts</th><th className="w-12 px-3 py-2" />
          </tr></thead>
          <tbody className="divide-y divide-line">
            {(data?.data ?? []).map((c) => (
              <tr key={c.id}>
                <td className="px-4 py-2 text-lg font-bold text-ink">{c.letter}</td>
                <td className="px-3 py-2"><input key={c.name} defaultValue={c.name} aria-label={`Commodity of ${c.letter}`} className={input}
                       onBlur={(e) => { if (e.target.value.trim() && e.target.value.trim() !== c.name) void change(c, { name: e.target.value }, `${c.letter}: name saved.`); }} /></td>
                <td className="px-3 py-2"><input key={c.keywords.join(",")} defaultValue={c.keywords.join(", ")} aria-label={`Words for ${c.letter}`} className={input}
                       onBlur={(e) => { if (e.target.value.trim() && e.target.value !== c.keywords.join(", ")) void change(c, { keywords: e.target.value }, `${c.letter}: words saved.`); }} /></td>
                <td className="tabular px-3 py-2 text-right text-ink-muted">{formatCount(c.used)}</td>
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
