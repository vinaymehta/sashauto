"use client";

import { useState } from "react";
import type { MoqAlert, Paginated } from "@/lib/types";
import { formatCount, formatDate, formatQty } from "@/lib/format";
import { CheckIcon, DownloadIcon } from "./icons";
import { RelatedLink } from "./orders/related-popover";
import { useApi, useDebounced } from "./use-api";
import { useListQuery } from "./use-list-query";
import { Alert } from "./ui/feedback";
import { ListToolbar } from "./ui/list-toolbar";
import { SearchInput } from "./ui/search-input";
import { TableSkeleton } from "./ui/skeleton";
import { Pagination, Table, Td, Th } from "./ui/table";
import { ColumnsMenu } from "./ui/columns-menu";
import { useTableColumns, type ColumnDef } from "./use-table-columns";
import { ExportButton, fetchAllRows } from "./ui/export-button";

// The columns of the MOQ alerts table (Columns chooses and orders them per user).
const MOQ_COLUMNS: ColumnDef[] = [
  { key: "po", label: "PO Number" },
  { key: "part_number", label: "Part Number" },
  { key: "part_description", label: "Part Description" },
  { key: "type", label: "Type" },
  { key: "ship_date", label: "Ship Date" },
  { key: "qty", label: "Quantity", align: "right" },
  { key: "moq", label: "MOQ", align: "right" },
];

// MOQ alerts of an upload: parts whose Qty still to order (Firm less PO issued) is below the Part Number's MOQ.
// `manual`: also list alerts of manual orders created/edited since this (latest) upload.
export function MoqAlertsTable({ uploadId, manual = false }: { uploadId: number; manual?: boolean }) {
  const columns = useTableColumns("moq_alerts", MOQ_COLUMNS);
  const list = useListQuery();
  const [search, setSearch] = useState("");
  const q = useDebounced(search.trim());
  const { data, error, loading } = useApi<Paginated<MoqAlert>>(`/api/uploads/${uploadId}/moq_alerts`, {
    q, page: list.page, per_page: list.perPage, manual: manual ? 1 : undefined,
  });

  return (
    <div>
      <ListToolbar summary={data ? `${formatCount(data.meta.total)} MOQ alert${data.meta.total === 1 ? "" : "s"}` : ""}>
        <SearchInput label="Search MOQ alerts" placeholder="Search PO or part number" value={search}
                     onSearch={(v) => { setSearch(v); list.resetPage(); }} className="w-full sm:w-72" />
        {/* Every MOQ alert with its full order row (all columns of the order file), as an Excel file. */}
        {data && data.meta.total > 0 && (
          <a href={`/api/uploads/${uploadId}/moq_alerts/export${manual ? "?manual=1" : ""}`} download
             className="inline-flex h-9 shrink-0 items-center gap-1.5 rounded-md border border-neutral-300 bg-white px-3 text-sm font-medium text-ink transition-colors hover:border-neutral-400 hover:bg-subtle">
            <DownloadIcon size={15} className="text-ink-muted" />
            Export
          </a>
        )}
        <ColumnsMenu {...columns.menu} />
        <ExportButton<MoqAlert> filename="moq-alerts" columns={columns.shown}
          load={() => fetchAllRows<MoqAlert>(`/api/uploads/${uploadId}/moq_alerts`, { q, manual: manual ? 1 : undefined })}
          value={(c, key) => key === "po" ? c.po_number : key === "part_number" ? c.part_number : key === "part_description" ? c.part_description
            : key === "type" ? c.order_type : key === "ship_date" ? formatDate(c.ship_date) : key === "qty" ? c.qty : c.moq} />
      </ListToolbar>
      {error ? (
        <div className="p-4"><Alert title="Could not load MOQ alerts">{error.message}</Alert></div>
      ) : loading && !data ? (
        <TableSkeleton rows={6} columns={7} />
      ) : data && data.data.length === 0 ? (
        <div className="flex flex-col items-center justify-center px-4 py-16 text-center">
          <CheckIcon size={32} className="mb-3 text-neutral-300" />
          <p className="text-sm font-semibold text-neutral-900">{q ? "No MOQ alerts match" : "No MOQ alerts"}</p>
          {!q && <p className="mt-1 max-w-xs text-xs text-neutral-400">No part has a Quantity to order below its MOQ in this upload.</p>}
        </div>
      ) : data ? (
        <div className={`transition-opacity duration-200 ${loading ? "opacity-50" : ""}`}>
          <Table dense stickyHeader>
            <thead>
              <tr>
                {columns.shown.map((c) => columns.head(c, <Th key={c.key} align={c.align}>{c.label}</Th>))}
              </tr>
            </thead>
            <tbody>
              {data.data.map((c) => (
                <tr key={c.id} className="transition-colors hover:bg-canvas">
                  {columns.shown.map((col) => {
                    switch (col.key) {
                      case "po": return <Td key={col.key}><RelatedLink kind="po" value={c.po_number} uploadId={manual ? undefined : uploadId} /></Td>;
                      case "part_number": return <Td key={col.key}><RelatedLink kind="part" value={c.part_number} uploadId={manual ? undefined : uploadId} /></Td>;
                      case "part_description": return <Td key={col.key}><span className="block w-72 whitespace-normal break-words py-1 leading-snug">{c.part_description || "—"}</span></Td>;
                      case "type": return <Td key={col.key}>{c.order_type}</Td>;
                      case "ship_date": return <Td key={col.key} className="tabular">{formatDate(c.ship_date)}</Td>;
                      case "qty": return <Td key={col.key} align="right" className="tabular font-semibold text-down">{formatQty(c.qty)}</Td>;
                      default: return <Td key={col.key} align="right" className="tabular">{formatQty(c.moq)}</Td>;
                    }
                  })}
                </tr>
              ))}
            </tbody>
          </Table>
          <Pagination meta={data.meta} onPage={list.setPage} onPerPage={list.setPerPage} noun="MOQ alerts" />
        </div>
      ) : null}
    </div>
  );
}
