"use client";

import { useState } from "react";
import { formatCount, formatDateTime } from "@/lib/format";
import type { RfqLogPage } from "@/lib/types";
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
export function RfqLog({ rfqId }: { rfqId: number }) {
  const [part, setPart] = useState("");
  const [filters, setFilters] = useState<FilterValues>({});
  const [page, setPage] = useState(1);
  const [perPage, setPerPage] = useState(50);
  const partTerm = useDebounced(part.trim());
  const { who = "", type = "", at_from: from = "", at_to: to = "" } = filters;
  const { data, error, loading } = useApi<RfqLogPage>(`/api/rfqs/${rfqId}/log`, { part: partTerm, who, type, from, to, page, per_page: perPage });
  const options = data?.options;
  const filtered = !!(partTerm || who || type || from || to);
  // The Filter panel's groups, as on the other lists: Who and Type (several at once), and the days.
  const groups: FilterGroup[] = [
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
                <Th className="w-44">Part</Th>
                <Th className="w-40">Type</Th>
                <Th>What changed</Th>
              </tr>
            </thead>
            <tbody>
              {data.data.map((e) => (
                <tr key={e.id} className={`text-sm hover:bg-neutral-50 ${loading ? "opacity-60" : ""}`}>
                  <Td className="tabular py-2.5 align-top whitespace-nowrap text-ink-muted">{formatDateTime(e.at)}</Td>
                  <Td className="py-2.5 align-top">
                    {e.who_key.startsWith("u") ? <span className="font-medium text-ink">{e.who}</span> : <Badge tone={e.who_key === "sync" ? "warn" : "neutral"}>{e.who}</Badge>}
                  </Td>
                  <Td className="py-2.5 align-top">
                    {e.part_number || e.quote_number ? (
                      <button type="button" onClick={() => setPartTo(e.part_number ?? e.quote_number ?? "")} title="Show only this part's changes" className="block text-left">
                        <span className="block font-semibold text-ink hover:text-accent">{e.part_number ?? `Quote # ${e.quote_number}`}</span>
                        <span className="block text-xs text-ink-muted">{e.sash_pn ?? "No SASH PN"}</span>
                      </button>
                    ) : <span className="text-xs text-ink-faint">Whole RFQ</span>}
                  </Td>
                  <Td className="py-2.5 align-top text-ink-muted">{e.type_label || dash}</Td>
                  <Td className="whitespace-normal! break-words py-2.5 align-top text-ink">{e.text}</Td>
                </tr>
              ))}
            </tbody>
          </Table>
          <Pagination meta={data.meta} onPage={setPage} onPerPage={(n) => { setPerPage(n); setPage(1); }} noun="changes" />
        </>) : null}
    </div>
  );
}
