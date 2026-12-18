"use client";

import { useLayoutEffect, useMemo, useRef, useState } from "react";
import type { UploadSheet } from "@/lib/types";
import { useApi } from "../use-api";
import { Alert } from "./feedback";
import { Skeleton } from "./skeleton";
import { SheetPage } from "./sheet-page";
import { ViewerWindow } from "./viewer-window";

const ROW_H = 26;
const LETTERS_H = 24;
const NUMBER_W = 56; // the row number column
const OVERSCAN = 12;

// Excel's column name: 0 → A, 26 → AA.
function columnName(i: number): string {
  return i < 26 ? String.fromCharCode(65 + i) : columnName(Math.floor(i / 26) - 1) + String.fromCharCode(65 + (i % 26));
}

// In-app Excel viewer, in the same window as the PDF viewer: an upload's original sheet with Excel's column letters and
// row numbers, opened at `highlight` (Excel row numbers), which are coloured; each has a button with its ship date and Qty
// to go to it. A sheet with its layout (an .xlsx invoice) is drawn as the page it is (SheetPage). `url`: another sheet than an upload's (`downloadUrl`: its file, if any), whose `highlight` it may give itself.
export function ExcelViewer({ uploadId, url, downloadUrl, title, highlight, onClose }: {
  uploadId?: number; url?: string; downloadUrl?: string; title: string; highlight?: number[]; onClose: () => void;
}) {
  const { data, error } = useApi<{ data: UploadSheet }>(url ?? `/api/uploads/${uploadId}/sheet`);
  return (
    <ViewerWindow title={title} sizeKey="excel-viewer-size" defaultWidth={1280} downloadUrl={url ? downloadUrl : `/api/uploads/${uploadId}/download`} onClose={onClose}>
      {error ? <div className="p-5"><Alert title="Could not open the file">{error.message}</Alert></div>
        : !data ? <div className="space-y-2 p-5" role="status" aria-label="Opening the file">{[0, 1, 2, 3, 4, 5].map((i) => <Skeleton key={i} className="h-6 w-full" />)}</div>
        : data.data.layout ? <SheetPage sheet={data.data} />
        : <SheetGrid sheet={data.data} highlight={highlight ?? data.data.highlight ?? []} />}
    </ViewerWindow>
  );
}

// Only the rows in view are drawn (a file has about 1,000 rows of 50+ columns), so every row has the same height and
// each column a fixed width, from its longest value.
function SheetGrid({ sheet, highlight }: { sheet: UploadSheet; highlight: number[] }) {
  const box = useRef<HTMLDivElement>(null);
  const [top, setTop] = useState(0);
  const { head, body, widths } = useMemo(() => {
    const isHead = (n: number) => sheet.header_row !== null && n <= sheet.header_row;
    const count = sheet.rows.reduce((max, [, cells]) => Math.max(max, cells.length), 0);
    const longest = new Array<number>(count).fill(4);
    for (const [, cells] of sheet.rows) cells.forEach((c, i) => { if (c !== null) longest[i] = Math.max(longest[i], String(c).length); });
    return {
      head: sheet.rows.filter(([n]) => isHead(n)),
      body: sheet.rows.filter(([n]) => !isHead(n)),
      widths: longest.map((chars) => Math.min(Math.round(chars * 7.8) + 20, 280)),
    };
  }, [sheet]);
  const marked = new Set(highlight);
  // The columns to check an order by (the first of each name: SASH's copies add their own further right).
  const headers = head[head.length - 1]?.[1].map((h) => String(h ?? "").trim().toLowerCase()) ?? [];
  const [shipCol, dueCol, qtyCol, previousCol] = [["ship date"], ["due date"], ["qty", "quantity"], ["previous qty"]]
    .map((names) => headers.findIndex((h) => names.includes(h)));

  // "28 Sep 2026 · Qty blank (was 15)" of a highlighted row.
  function describe(number: number) {
    const cells = sheet.rows.find(([n]) => n === number)?.[1];
    if (!cells || qtyCol < 0) return "";
    const previous = cells[previousCol] ?? null;
    return ` · ${cells[shipCol] ?? cells[dueCol] ?? ""} · Quantity ${cells[qtyCol] ?? "blank"}${previous === null ? "" : ` (was ${previous})`}`;
  }

  function goTo(row: number) {
    const el = box.current;
    const index = body.findIndex(([n]) => n === row);
    if (!el || index < 0) return;
    el.scrollTop = LETTERS_H + (head.length + index) * ROW_H - el.clientHeight / 2;
  }

  // Opened at the first highlighted row.
  const first = highlight[0];
  useLayoutEffect(() => {
    if (first !== undefined) goTo(first);
    // Scrolled sideways as far as needed to see Qty and Previous Qty.
    const el = box.current;
    const last = Math.max(qtyCol, previousCol);
    if (el && last >= 0) el.scrollLeft = NUMBER_W + widths.slice(0, last + 1).reduce((sum, w) => sum + w, 0) + 24 - el.clientWidth;
    // Once per file shown: later scrolling is the user's.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [sheet, first]);

  const start = Math.min(Math.max(Math.floor(top / ROW_H) - head.length - OVERSCAN, 0), body.length);
  const end = Math.min(start + Math.ceil(window.innerHeight / ROW_H) + OVERSCAN * 2, body.length);
  const line = "border-b border-r border-neutral-200";

  function row(number: number, cells: (string | number | null)[], header = false) {
    const on = marked.has(number);
    const bg = on ? "bg-yellow-200" : header ? "bg-neutral-100" : "bg-white";
    const stick = header ? "sticky z-10" : "";
    return (
      <tr key={number} style={{ height: ROW_H }} aria-selected={on || undefined}>
        <th scope="row" style={header ? { top: LETTERS_H } : undefined}
            className={`sticky left-0 px-2 text-right font-normal tabular ${line} ${header ? "z-20" : "z-[5]"} ${on ? "bg-yellow-400 font-semibold text-ink" : "bg-neutral-100 text-ink-muted"}`}>
          {number}
        </th>
        {widths.map((_, i) => {
          const value = cells[i] ?? null;
          return (
            <td key={i} style={header ? { top: LETTERS_H } : undefined} title={value === null ? undefined : String(value)}
                className={`truncate px-2 ${line} ${stick} ${header || on ? "font-semibold" : ""} ${on && (i === qtyCol || i === previousCol) ? "bg-yellow-400" : bg} ${typeof value === "number" ? "text-right tabular" : ""}`}>
              {value}
            </td>
          );
        })}
      </tr>
    );
  }

  return (
    <>
      <div className="flex flex-wrap items-center gap-2 border-b border-line px-5 py-2 text-xs text-ink-muted">
        <span>Sheet: {sheet.sheet_name}</span>
        {highlight.length > 0 && <span>· This order&apos;s {highlight.length === 1 ? "row" : "rows"}:</span>}
        {highlight.map((n) => (
          <button key={n} type="button" onClick={() => goTo(n)} title={`Go to row ${n}`}
                  className="rounded bg-yellow-200 px-2 py-0.5 font-semibold text-ink hover:bg-yellow-300">Row {n}{describe(n)}</button>
        ))}
      </div>
      <div ref={box} onScroll={(e) => setTop(e.currentTarget.scrollTop)} className="min-h-0 flex-1 overflow-auto bg-neutral-50">
        <table className="table-fixed border-separate border-spacing-0 text-xs text-ink" style={{ width: NUMBER_W + widths.reduce((sum, w) => sum + w, 0) }}>
          <colgroup>
            <col style={{ width: NUMBER_W }} />
            {widths.map((w, i) => <col key={i} style={{ width: w }} />)}
          </colgroup>
          <thead>
            <tr style={{ height: LETTERS_H }}>
              <th className={`sticky left-0 top-0 z-30 bg-neutral-200 ${line}`} />
              {widths.map((_, i) => <th key={i} className={`sticky top-0 z-10 bg-neutral-200 font-medium text-ink-muted ${line}`}>{columnName(i)}</th>)}
            </tr>
            {head.map(([n, cells]) => row(n, cells, n === sheet.header_row))}
          </thead>
          <tbody>
            {start > 0 && <tr aria-hidden><td colSpan={widths.length + 1} style={{ height: start * ROW_H, padding: 0 }} /></tr>}
            {body.slice(start, end).map(([n, cells]) => row(n, cells))}
            {end < body.length && <tr aria-hidden><td colSpan={widths.length + 1} style={{ height: (body.length - end) * ROW_H, padding: 0 }} /></tr>}
          </tbody>
        </table>
      </div>
    </>
  );
}
