"use client";

import { Fragment, useState } from "react";
import { formatCount, formatDateTime } from "@/lib/format";
import type { RfqLogEntry, RfqLogPage } from "@/lib/types";
import { useApi, useDebounced } from "@/components/use-api";
import { Badge } from "@/components/ui/badge";
import { FilterChips, FilterMenu, type FilterGroup, type FilterValues } from "@/components/ui/filter-menu";
import { ListToolbar } from "@/components/ui/list-toolbar";
import { SearchInput } from "@/components/ui/search-input";
import { Alert } from "@/components/ui/feedback";
import { TableSkeleton } from "@/components/ui/skeleton";
import { Pagination, Table, Td, Th } from "@/components/ui/table";

const dash = <span className="text-ink-faint">—</span>;

// An RFQ's Log (client feedback 24 Dec 2026, point 1): part-wise what changed, when and by whom, latest first. People's
// changes on the working sheet and the RFQ, and what the JDSN sync changed (parts added or removed, EAU, due date, new
// or revised drawings: recorded from 24 Dec 2026 on). Search by part (Deere PN, SASH PN or quote #, part of one is
// enough) and the Filter panel (Who, Type, Date), as on the other lists. Filtered and paged by the server (GET /api/rfqs/:id/log).
// Part-wise by default: a heading per part (Deere PN, SASH PN, quote #, its number of changes) with its changes under it,
// latest first, in the working sheet's order, the whole RFQ's changes last; Filter → Show → "Latest first" lists every
// change by time.
export function RfqLog({ rfqId }: { rfqId: number }) {
  const [part, setPart] = useState("");
  const [filters, setFilters] = useState<FilterValues>({});
  const [page, setPage] = useState(1);
  const [perPage, setPerPage] = useState(50);
  const partTerm = useDebounced(part.trim());
  const { who = "", type = "", at_from: from = "", at_to: to = "", order = "part" } = filters;
  const { data, error, loading } = useApi<RfqLogPage>(`/api/rfqs/${rfqId}/log`, { part: partTerm, who, type, from, to, order, page, per_page: perPage });
  const byPart = order === "part";
  const options = data?.options;
  const filtered = !!(partTerm || who || type || from || to);
  // The Filter panel's groups, as on the other lists: Show (by part or latest first), Who and Type (several at once), and the days.
  const groups: FilterGroup[] = [
    { key: "order", label: "Show", defaultValue: "part", options: [{ value: "part", label: "By part" }, { value: "time", label: "Latest first" }] },
    { key: "who", label: "Who", options: (options?.who ?? []).map((w) => ({ value: w.key, label: w.name })) },
    { key: "type", label: "Type of change", options: (options?.types ?? []).map((t) => ({ value: t.key, label: t.label })) },
    { key: "at", label: "Date", type: "date-range", options: [] },
  ];
  // Any filter change starts again at page 1.
  const setFilter = (key: string, value: string) => { setFilters((f) => ({ ...f, [key]: value })); setPage(1); };
  const clearFilters = () => { setFilters({}); setPage(1); };
  const setPartTo = (v: string) => { setPart(v); setPage(1); };

  return (
    <div>
      <ListToolbar summary={data ? `${formatCount(data.meta.total)} change${data.meta.total === 1 ? "" : "s"}` : ""}>
        <SearchInput label="Search the log by part" placeholder="Search Deere PN, SASH PN or quote #" value={part}
                     onSearch={setPartTo} className="w-full sm:w-72" />
        <FilterMenu groups={groups} values={filters} onChange={setFilter} onClear={clearFilters} />
      </ListToolbar>
      <FilterChips groups={groups} values={filters} onChange={setFilter} onClear={clearFilters} />
      {error ? <div className="p-4 sm:px-6"><Alert title="Could not load the log">{error.message}</Alert></div>
        : !data && loading ? <TableSkeleton rows={6} columns={5} />
        : data && data.data.length === 0 ? (
          <p className="px-4 py-6 text-sm text-ink-muted sm:px-6">
            {filtered ? "No change matches these filters." : "Nothing recorded on this RFQ yet."}{" "}
            Changes made by the JDSN sync are recorded from 24 Dec 2026 on.
          </p>
        ) : data ? (<>
          <Table dense minWidth="min-w-[860px]">
            <thead>
              <tr>
                <Th className="w-40">When (IST)</Th>
                <Th className="w-36">Who</Th>
                {!byPart && <Th className="w-44">Part</Th>}
                <Th className="w-40">Type</Th>
                <Th>What changed</Th>
              </tr>
            </thead>
            <tbody>
              {data.data.map((e, i) => (
                <Fragment key={e.id}>
                {byPart && e.group !== data.data[i - 1]?.group && (
                  <tr className={`border-t border-line bg-subtle ${loading ? "opacity-60" : ""}`}>
                    <td colSpan={4} className="px-4 py-2 sm:px-6">
                      <PartHeading entry={e} count={data.group_counts?.[e.group] ?? 0} continued={i === 0 && data.meta.page > 1}
                                   onPick={partTerm ? undefined : () => setPartTo(e.part_number ?? e.quote_number ?? "")} />
                    </td>
                  </tr>
                )}
                <tr className={`text-sm hover:bg-neutral-50 ${loading ? "opacity-60" : ""}`}>
                  <Td className="tabular py-2.5 align-top whitespace-nowrap text-ink-muted">{formatDateTime(e.at)}</Td>
                  <Td className="py-2.5 align-top">
                    {e.who_key.startsWith("u") ? <span className="font-medium text-ink">{e.who}</span> : <Badge tone={e.who_key === "sync" ? "warn" : "neutral"}>{e.who}</Badge>}
                  </Td>
                  {!byPart && <Td className="py-2.5 align-top">
                    {e.part_number || e.quote_number ? (
                      <button type="button" onClick={() => setPartTo(e.part_number ?? e.quote_number ?? "")} title="Show only this part's changes" className="block text-left">
                        <span className="block font-semibold text-ink hover:text-accent">{e.part_number ?? `Quote # ${e.quote_number}`}</span>
                        <span className="block text-xs text-ink-muted">{e.sash_pn ?? "No SASH PN"}</span>
                      </button>
                    ) : <span className="text-xs text-ink-faint">Whole RFQ</span>}
                  </Td>}
                  <Td className="py-2.5 align-top text-ink-muted">{e.type_label || dash}</Td>
                  <Td className="whitespace-normal! break-words py-2.5 align-top text-ink">{e.text}</Td>
                </tr>
                </Fragment>
              ))}
            </tbody>
          </Table>
          <Pagination meta={data.meta} onPage={setPage} onPerPage={(n) => { setPerPage(n); setPage(1); }} noun="changes" />
        </>) : null}
    </div>
  );
}

// The heading of one part's changes in the part-wise Log: Deere PN, SASH PN and quote #, with its number of changes
// (all pages); "continued" when the page starts part-way through it. A click shows only that part (onPick).
function PartHeading({ entry, count, continued, onPick }: { entry: RfqLogEntry; count: number; continued: boolean; onPick?: () => void }) {
  const whole = !entry.part_number && !entry.quote_number;
  const name = whole ? "Whole RFQ" : entry.part_number ?? `Quote # ${entry.quote_number}`;
  const label = (
    <span className={`font-semibold text-ink ${onPick ? "group-hover:text-accent" : ""}`}>{name}</span>
  );
  return (
    <div className="flex flex-wrap items-baseline gap-x-3 gap-y-0.5 text-sm">
      {onPick ? <button type="button" onClick={onPick} title="Show only this part's changes" className="group text-left">{label}</button> : label}
      {whole ? <span className="text-xs text-ink-muted">Due date, RFQ details, parts added or removed</span> : (<>
        <span className="text-ink-muted">{entry.sash_pn ?? "No SASH PN"}</span>
        {entry.quote_number && entry.part_number && <span className="tabular text-xs text-ink-muted">Quote # {entry.quote_number}</span>}
      </>)}
      <span className="ml-auto text-xs text-ink-muted">{formatCount(count)} change{count === 1 ? "" : "s"}{continued ? " · continued" : ""}</span>
    </div>
  );
}
