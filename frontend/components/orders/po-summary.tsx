"use client";

import { QtyChangeTip } from "@/components/orders/qty-change-tip";
import { useState } from "react";
import type { PoSummary, PoSummaryLine } from "@/lib/types";
import { formatCount, formatDate, formatQty } from "@/lib/format";
import { useApi } from "../use-api";
import { formatCustomer } from "../vendors/price-format";
import { Alert } from "../ui/feedback";
import { Skeleton } from "../ui/skeleton";
import { SortTh, type SortDirection } from "../ui/sort-header";
import { StatusPill } from "./delivery-cell";
import { RelatedLink } from "./related-popover";
import { PoManageSection } from "./po-manage";
import { ColumnsMenu } from "../ui/columns-menu";
import { useTableColumns, type ColumnDef } from "../use-table-columns";

// The columns of the Order lines table (Columns chooses and orders them per user); `sort`: the key the header sorts by.
const LINE_COLUMNS: ColumnDef[] = [
  { key: "line", label: "Line", sort: "po_line_number" },
  { key: "part_number", label: "Part Number", sort: "part_number" },
  { key: "type", label: "Type", sort: "order_type" },
  { key: "ship_date", label: "Ship date", sort: "ship_date" },
  { key: "status", label: "Status", sort: "status" },
  { key: "ordered", label: "Ordered", sort: "ordered", align: "right" },
  { key: "pending", label: "Pending", sort: "pending", align: "right" },
  { key: "dispatched", label: "Dispatched", sort: "dispatched", align: "right" },
  { key: "delivered", label: "Delivered", sort: "delivered", align: "right" },
  { key: "revenue", label: "Revenue", sort: "revenue", align: "right" },
  { key: "file", label: "File", sort: "file" },
];
// The Qty columns sit closer together.
const NARROW = new Set(["ordered", "pending", "dispatched", "delivered"]);
// A cell's side padding: the first and last columns line up with the card's title.
const edgePad = (key: string, n: number, count: number) => (n === 0 || n === count - 1 ? "px-5" : NARROW.has(key) ? "px-2" : "px-3");

// PO summary (opened from a PO Number link): for the PO's Firm / Order lines in the shown order data (`uploadId`;
// undefined = the current data) what was ordered, dispatched from India, was delivered to Deere and is
// still to dispatch, with the revenue (Deere prices), then each line with its status. A Part Number opens its Product
// summary in the same panel.
export function PoSummaryPanel({ po, uploadId }: { po: string; uploadId?: number }) {
  const { data, error, reload } = useApi<{ data: PoSummary }>("/api/orders/po_summary", { po, upload_id: uploadId });
  const [lineSort, setLineSort] = useState<string>("po_line_number");
  const [lineDir, setLineDir] = useState<SortDirection>("asc");
  const columns = useTableColumns("po_summary_lines", LINE_COLUMNS);

  const toggleSort = (key: string) => {
    if (lineSort === key) setLineDir((d) => (d === "asc" ? "desc" : "asc"));
    else {
      setLineSort(key);
      setLineDir(key === "ordered" || key === "pending" || key === "dispatched" || key === "delivered" || key === "revenue" ? "desc" : "asc");
    }
  };

  const s = data?.data;
  const sortedLines = (() => {
    if (!s?.lines) return [];
    return [...s.lines].sort((a, b) => {
      let cmp = 0;
      if (lineSort === "po_line_number") cmp = a.po_line_number.localeCompare(b.po_line_number, undefined, { numeric: true });
      else if (lineSort === "part_number") cmp = a.part_number.localeCompare(b.part_number);
      else if (lineSort === "order_type") cmp = a.order_type.localeCompare(b.order_type);
      else if (lineSort === "file") cmp = String(a.file_day || (a.manual ? "manual" : "latest")).localeCompare(String(b.file_day || (b.manual ? "manual" : "latest")));
      else if (lineSort === "ship_date") cmp = a.ship_date.localeCompare(b.ship_date);
      else if (lineSort === "status") cmp = (a.status || "").localeCompare(b.status || "");
      else if (lineSort === "ordered") cmp = Number(a.ordered) - Number(b.ordered);
      else if (lineSort === "pending") cmp = Number(a.pending) - Number(b.pending);
      else if (lineSort === "dispatched") cmp = Number(a.dispatched) - Number(b.dispatched);
      else if (lineSort === "delivered") cmp = Number(a.delivered) - Number(b.delivered);
      else if (lineSort === "revenue") cmp = Number(a.revenue_ordered) - Number(b.revenue_ordered);
      return lineDir === "desc" ? -cmp : cmp;
    });
  })();

  if (error) return <Alert title="Could not load the PO summary">{error.message}</Alert>;
  if (!data || !s) return <Skeleton className="h-96 w-full" />;
  const t = s.totals;
  const ordered = Number(t.ordered);
  const pct = (v: string) => (ordered > 0 ? Math.min((Number(v) / ordered) * 100, 100) : 0);
  const money = (v: string) => (s.currency ? formatCustomer(v, s.currency, 2) : Number(v).toLocaleString("en-US", { maximumFractionDigits: 2 }));
  const tiles: { label: string; value: string; tone: string; dot: string }[] = [
    { label: "Total ordered", value: t.ordered, tone: "text-ink", dot: "bg-neutral-400" },
    { label: "Delivered to Deere", value: t.delivered, tone: "text-green-700", dot: "bg-green-600" },
    { label: "In transit", value: t.in_transit, tone: "text-violet-700", dot: "bg-violet-500" },
    { label: "Dispatched", value: t.dispatched, tone: "text-violet-700", dot: "bg-violet-500" },
    { label: "Pending as per DTP", value: t.pending_dtp, tone: Number(t.pending_dtp) > 0 ? "text-amber-700" : "text-ink-faint", dot: "bg-neutral-300" },
    { label: "Pending to dispatch", value: t.pending, tone: Number(t.pending) > 0 ? "text-amber-700" : "text-ink-faint", dot: "bg-neutral-300" },
  ];

  return (
    <div className="space-y-4">
      <section className="rounded-lg border border-line bg-gradient-to-br from-tint-violet/70 via-white to-white px-5 py-4 shadow-card">
        <h3 className="text-xl font-semibold tracking-tight text-ink">PO {s.po_number}</h3>
        <div className="mt-3 flex flex-wrap gap-2 text-xs">
          {([["Parts", formatCount(t.parts)], ["Orders", `${formatCount(t.orders)} (${formatCount(t.open_orders)} open)`],
             ["Forecast", t.forecast_rows ? `${formatQty(t.forecast)} (${formatCount(t.forecast_rows)} rows)` : "—"],
             ["Revenue (ordered)", money(t.revenue_ordered)], ["Revenue (dispatched)", money(t.revenue_dispatched ?? "0")],
             ["Revenue (delivered to Deere)", money(t.revenue_delivered)]] as [string, string][]).map(([label, value]) => (
            <span key={label} className="max-w-full truncate rounded-md bg-white px-2 py-1 text-ink-muted ring-1 ring-line" title={value}>
              {label} <span className="font-semibold text-ink">{value}</span>
            </span>
          ))}
        </div>
      </section>

      <section className="space-y-3 rounded-lg border border-line bg-white px-5 py-4 shadow-card">
        <div className="grid grid-cols-2 gap-2 sm:grid-cols-3 lg:grid-cols-6">
          {tiles.map((tile) => (
            <div key={tile.label} className="rounded-md bg-neutral-50 px-3 py-2 ring-1 ring-line">
              <span className="flex items-center gap-1.5 text-xs text-ink-muted"><span className={`h-2 w-2 rounded-full ${tile.dot}`} />{tile.label}</span>
              <span className={`block text-xl font-semibold tabular ${tile.tone}`}>{formatQty(tile.value)}</span>
            </div>
          ))}
        </div>
        <div className="flex h-2.5 overflow-hidden rounded-full bg-neutral-200" role="img"
             aria-label={`${t.dispatched} dispatched (${t.delivered} delivered to Deere), ${t.pending} still to dispatch of ${t.ordered}`}>
          <span className="bg-green-600" style={{ width: `${pct(t.delivered)}%` }} />
          {/* Dispatched: the part delivered to Deere in green, the rest in the Dispatched colour. */}
          <span className="bg-violet-500" style={{ width: `${pct(t.in_transit)}%` }} />
        </div>
        {t.unpriced > 0 && <p className="text-xs text-amber-700">{formatCount(t.unpriced)} order{t.unpriced === 1 ? "" : "s"} without a Deere price, left out of the revenue.</p>}
      </section>

      <PoManageSection po={s.po_number} uploadId={uploadId} onChanged={reload} />

      <section className="overflow-hidden rounded-lg border border-line bg-white shadow-card">
        <div className="flex items-center justify-between border-b border-neutral-100 px-5 py-3">
          <h3 className="text-sm font-semibold text-ink">Order lines</h3>
          <span className="flex items-center gap-1 text-xs text-ink-muted">
            {formatCount(s.lines.length)} line{s.lines.length === 1 ? "" : "s"} · Firm and Order
            {s.lines.length > 0 && <ColumnsMenu {...columns.menu} />}
          </span>
        </div>
        {s.lines.length === 0 ? (
          <p className="px-5 py-4 text-sm text-ink-muted">No Firm or Order rows of this PO in the shown order data.</p>
        ) : (
          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <thead>
                <tr className="text-left text-2xs font-semibold uppercase tracking-wider text-ink-faint">
                  {columns.shown.map((c, n) => columns.head(c, (
                    <SortTh key={c.key} label={c.label} sortKey={c.sort!} align={c.align} sort={lineSort} direction={lineDir} onSort={toggleSort}
                            className={`${edgePad(c.key, n, columns.shown.length)} py-2 font-semibold ${c.align === "right" ? "text-right" : ""}`} />
                  )))}
                </tr>
              </thead>
              <tbody className="divide-y divide-neutral-100">
                {sortedLines.map((l) => (
                  <tr key={`${l.po_line_number}|${l.part_number}|${l.ship_date}|${l.order_type}`} className="hover:bg-neutral-50">
                    {columns.shown.map((c, n) => {
                      const pad = `${edgePad(c.key, n, columns.shown.length)} py-2`;
                      switch (c.key) {
                        case "line": return <td key={c.key} className={`${pad} tabular text-ink-muted`}>{l.po_line_number}</td>;
                        case "part_number": return (
                          <td key={c.key} className={pad}>
                            <RelatedLink kind="part" value={l.part_number} uploadId={uploadId} />
                            {l.description && <span className="block max-w-48 truncate text-xs text-ink-muted" title={l.description}>{l.description}</span>}
                          </td>
                        );
                        case "type": return <td key={c.key} className={`${pad} text-ink`}>{l.order_type}</td>;
                        case "ship_date": return <td key={c.key} className={`whitespace-nowrap ${pad} text-ink`}>{formatDate(l.ship_date)}</td>;
                        case "status": return <td key={c.key} className={pad}><StatusPill kind={l.status} /></td>;
                        case "ordered": return <td key={c.key} className={`${pad} text-right tabular text-ink`}>{formatQty(l.ordered)}<QtyChangeTip change={l.qty_change} field="ordered" /></td>;
                        case "pending": return <td key={c.key} className={`${pad} text-right tabular font-semibold ${Number(l.pending) > 0 ? "text-amber-700" : "text-ink-faint"}`}>{formatQty(l.pending)}</td>;
                        case "dispatched": return <td key={c.key} className={`${pad} text-right tabular text-violet-700`}>{formatQty(l.dispatched)}<QtyChangeTip change={l.qty_change} field="dispatched" /></td>;
                        case "delivered": return <td key={c.key} className={`${pad} text-right tabular text-green-700`}>{formatQty(l.delivered)}</td>;
                        case "revenue": return <td key={c.key} className={`${pad} text-right tabular text-ink`}>{l.unpriced ? <span className="text-ink-faint">—</span> : money(l.revenue_ordered)}</td>;
                        default: return <td key={c.key} className={`whitespace-nowrap ${pad}`}><FileCell line={l} /></td>;
                      }
                    })}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
    </div>
  );
}

function FileCell({ line }: { line: PoSummaryLine }) {
  if (line.manual) return <span className="text-ink-muted">Manual</span>;
  return line.kept ? (
    <span className="whitespace-nowrap font-medium text-age-yellow-ink" title="Not in Deere's latest file: kept for its shipments, invoices or vendor POs">
      Old file{line.file_day ? ` · ${formatDate(line.file_day)}` : ""}
    </span>
  ) : (
    <span className="text-inc">Latest</span>
  );
}
