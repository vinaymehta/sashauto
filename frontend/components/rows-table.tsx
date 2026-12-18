"use client";

import { useState } from "react";
import type { SnapshotRowsPage } from "@/lib/types";
import { formatCount, formatDate, formatQty } from "@/lib/format";
import { AGE_FILTER, AgeLegend, ageRowProps, todayParam } from "./age";
import { RelatedLink } from "./orders/related-popover";
import { useApi, useDebounced } from "./use-api";
import { useListQuery } from "./use-list-query";
import { Badge } from "./ui/badge";
import { Button } from "./ui/button";
import { ListToolbar } from "./ui/list-toolbar";
import { SearchInput } from "./ui/search-input";
import { Alert, EmptyState } from "./ui/feedback";
import { FilterChips, FilterMenu, type FilterGroup } from "./ui/filter-menu";
import { TableSkeleton } from "./ui/skeleton";
import { SortTh } from "./ui/sort-header";
import { Pagination, Table, Td } from "./ui/table";
import { ColumnsMenu } from "./ui/columns-menu";
import { useTableColumns, type ColumnDef } from "./use-table-columns";
import { ExportButton, fetchAllRows } from "./ui/export-button";

// The columns of the order rows table (Columns chooses and orders them per user).
const ROW_COLUMNS: ColumnDef[] = [
  { key: "excel_row", label: "Excel Row", align: "right" },
  { key: "type", label: "Type" },
  { key: "po", label: "PO / Line" },
  { key: "part_number", label: "Part Number" },
  { key: "commodity_type", label: "Commodity Type" },
  { key: "ship_date", label: "Ship Date" },
  { key: "ship_to", label: "Ship To" },
  { key: "qty", label: "Quantity", align: "right" },
  { key: "previous_qty", label: "Previous Quantity", align: "right" },
  { key: "effective_qty", label: "Compared Quantity", align: "right" },
];

// The stored order rows of one version: what the uploaded workbook contained after
// normalization (one row per order key; merged duplicates list all their Excel rows).
export function RowsTable({ uploadId }: { uploadId: number }) {
  const list = useListQuery({}, 100, { key: "excel_row", direction: "asc" });
  const [search, setSearch] = useState("");
  const [shipTos, setShipTos] = useState<string[]>([]);
  const q = useDebounced(search.trim());

  const { data, error, loading } = useApi<SnapshotRowsPage>(`/api/uploads/${uploadId}/rows`, {
    q, ...list.filters, today: todayParam(), sort: list.sort, direction: list.direction, page: list.page, per_page: list.perPage,
  });
  if (data && data.ship_to_locations.join() !== shipTos.join()) setShipTos(data.ship_to_locations);

  const filters: FilterGroup[] = [
    { key: "type", label: "Type", options: [{ value: "Order", label: "Order" }, { value: "Firm", label: "Firm" }, { value: "Forecast", label: "Forecast" }] },
    { key: "quantity", label: "Quantity taken from", options: [
      { value: "qty", label: "Quantity" }, { value: "previous_qty", label: "Previous Quantity (Quantity blank)" }, { value: "unknown", label: "Unknown (both blank)" },
    ] },
    ...(shipTos.length > 1 ? [{ key: "ship_to", label: "Ship To Location", options: shipTos.map((s) => ({ value: s, label: s })) }] : []),
    AGE_FILTER,
  ];
  const filtered = q !== "" || Object.values(list.filters).some(Boolean);
  const columns = useTableColumns("snapshot_rows", ROW_COLUMNS);
  const sortProps = { sort: list.sort, direction: list.direction, onSort: list.toggleSort };
  const [today] = useState(() => new Date());

  return (
    <div>
      <ListToolbar summary={data ? `${formatCount(data.meta.total)} row${data.meta.total === 1 ? "" : "s"}` : ""}>
        <SearchInput label="Search rows" placeholder="Search PO, part number or commodity" value={search}
                     onSearch={(v) => { setSearch(v); list.resetPage(); }} className="w-full sm:w-72" />
        <FilterMenu groups={filters} values={list.filters} onChange={list.setFilter} onClear={list.clearFilters} />
        <ColumnsMenu {...columns.menu} />
        <ExportButton<SnapshotRowsPage["data"][number]> filename="order-rows" columns={columns.shown}
          load={() => fetchAllRows(`/api/uploads/${uploadId}/rows`, { q, ...list.filters, today: todayParam(), sort: list.sort, direction: list.direction })}
          value={(r, key) => {
            switch (key) {
              case "excel_row": return r.source_row_numbers.join(", ");
              case "type": return r.order_type;
              case "po": return `${r.po_number} / ${r.po_line_number}`;
              case "part_number": return r.part_number;
              case "commodity_type": return r.commodity_type;
              case "ship_date": return formatDate(r.ship_date);
              case "ship_to": return r.ship_to_location;
              case "qty": return r.qty;
              case "previous_qty": return r.previous_qty;
              default: return r.quantity_source === "unknown" ? "Unknown" : r.effective_qty;
            }
          }} />
      </ListToolbar>
      <FilterChips groups={filters} values={list.filters} onChange={list.setFilter} onClear={list.clearFilters} />
      <AgeLegend value={list.filters.age} onChange={(v) => list.setFilter("age", v)} />

      {error ? (
        <div className="p-4"><Alert title="Could not load the rows">{error.message}</Alert></div>
      ) : loading && !data ? (
        <TableSkeleton rows={10} columns={9} />
      ) : data && data.data.length === 0 ? (
        <EmptyState title={filtered ? "No rows match" : "No rows"} description={filtered ? "Clear the search or filters to see all rows." : undefined}
                    action={filtered ? <Button size="sm" onClick={() => { list.clearFilters(); setSearch(""); }}>Clear search and filters</Button> : undefined} />
      ) : data ? (
        <div className={`transition-opacity duration-200 ${loading ? "opacity-50" : ""}`}>
          <Table dense>
            <thead>
              <tr>
                {columns.shown.map((c) => columns.head(c, <SortTh key={c.key} label={c.label} sortKey={c.key} align={c.align} {...sortProps} />))}
              </tr>
            </thead>
            <tbody>
              {data.data.map((r) => (
                <tr key={r.id} {...ageRowProps(r.firm_date, today)}>
                  {columns.shown.map((c) => {
                    switch (c.key) {
                      case "excel_row": return (
                        <Td key={c.key} align="right" className="text-ink-muted" title={r.source_row_numbers.length > 1 ? "Duplicate rows merged into one order row" : undefined}>
                          {r.source_row_numbers.join(", ")}
                        </Td>
                      );
                      case "type": return <Td key={c.key}>{r.order_type}</Td>;
                      case "po": return <Td key={c.key}><span className="font-medium">{r.po_number}</span><span className="text-ink-faint"> / {r.po_line_number}</span></Td>;
                      case "part_number": return <Td key={c.key}><RelatedLink kind="part" value={r.part_number} uploadId={uploadId} /></Td>;
                      case "commodity_type": return <Td key={c.key} className="text-ink-muted">{r.commodity_type ?? "—"}</Td>;
                      case "ship_date": return <Td key={c.key} className="tabular">{formatDate(r.ship_date)}</Td>;
                      case "ship_to": return <Td key={c.key} className="text-ink-muted">{r.ship_to_location}</Td>;
                      case "qty": return <Td key={c.key} align="right">{formatQty(r.qty)}</Td>;
                      case "previous_qty": return <Td key={c.key} align="right" className="text-ink-muted">{formatQty(r.previous_qty)}</Td>;
                      default: return (
                        <Td key={c.key} align="right">
                          {r.quantity_source === "unknown"
                            ? <Badge tone="neutral">Unknown</Badge>
                            : <span className="inline-flex items-center gap-1.5">
                                {r.quantity_source === "previous_qty" && (
                                  <span title="Quantity is blank, so Previous Quantity is used" className="rounded border border-line bg-subtle px-1 text-2xs font-medium uppercase tracking-wide text-ink-muted">Prev</span>
                                )}
                                <span className="font-semibold">{formatQty(r.effective_qty)}</span>
                              </span>}
                        </Td>
                      );
                    }
                  })}
                </tr>
              ))}
            </tbody>
          </Table>
          <Pagination meta={data.meta} onPage={list.setPage} onPerPage={list.setPerPage} noun="rows" />
        </div>
      ) : null}
    </div>
  );
}
