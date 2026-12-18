"use client";

import type { CSSProperties } from "react";
import type { SheetCellStyle, UploadSheet } from "@/lib/types";

const NUMBER_W = 44; // the row number column
const LETTERS_H = 22;

// Excel's column name: 0 → A, 26 → AA.
function columnName(i: number): string {
  return i < 26 ? String.fromCharCode(65 + i) : columnName(Math.floor(i / 26) - 1) + String.fromCharCode(65 + (i % 26));
}

// A border side; none: Excel's faint gridline, dotted so that a drawn border of the cell next to it wins (collapsed
// borders: solid over dotted).
const side = (b?: [number, string]) => (b ? `${b[0]}px ${b[1]} #1f2937` : "1px dotted #e5e7eb");

// A cell's look from its Excel style: font, alignment (Excel puts text at the bottom by default), wrap, fill, borders.
function cellCss(s: SheetCellStyle | undefined, numeric: boolean, clip: boolean): CSSProperties {
  const align = s?.h === "centerContinuous" ? "center" : s?.h === "justify" ? "justify" : s?.h ?? (numeric ? "right" : "left");
  return {
    fontWeight: s?.b ? 700 : undefined,
    fontStyle: s?.i ? "italic" : undefined,
    textDecoration: s?.u ? "underline" : undefined,
    fontSize: s?.size ? `${s.size}pt` : undefined,
    color: s?.color,
    background: s?.fill,
    textAlign: align,
    verticalAlign: s?.v === "top" ? "top" : s?.v === "center" ? "middle" : "bottom",
    whiteSpace: s?.wrap ? "pre-wrap" : "pre",
    overflow: s?.wrap || clip ? "hidden" : "visible",
    borderLeft: side(s?.border?.l),
    borderRight: side(s?.border?.r),
    borderTop: side(s?.border?.t),
    borderBottom: side(s?.border?.b),
  };
}

// An Excel sheet laid out as a page (an .xlsx invoice), as Excel shows it: its column widths and row heights, merged
// cells as one cell, blank rows kept, fonts, alignment, fills and borders, with Excel's column letters and row numbers.
// Text that does not wrap runs on over the empty cells to its right, as in Excel. Every row is drawn (a page is small).
export function SheetPage({ sheet }: { sheet: UploadSheet }) {
  const l = sheet.layout!;
  const hidden = new Set(l.hidden_rows);
  // Merged cells: the top-left one spans the others, which are not drawn.
  const span = new Map<string, { rows: number; cols: number }>();
  const covered = new Set<string>();
  for (const [r1, c1, r2, c2] of l.merges) {
    span.set(`${r1}:${c1}`, { rows: r2 - r1 + 1, cols: c2 - c1 + 1 });
    for (let r = r1; r <= r2; r++) for (let c = c1; c <= c2; c++) if (r !== r1 || c !== c1) covered.add(`${r}:${c}`);
  }
  const width = NUMBER_W + l.columns.reduce((sum, w) => sum + w, 0);
  const line = "border-b border-r border-neutral-200";

  return (
    <>
      <div className="border-b border-line px-5 py-2 text-xs text-ink-muted">Sheet: {sheet.sheet_name}</div>
      <div className="min-h-0 flex-1 overflow-auto bg-neutral-100">
        <table className="table-fixed border-collapse bg-white text-[8pt] leading-tight text-black shadow-sm" style={{ width, fontFamily: "Arial, Helvetica, sans-serif" }}>
          <colgroup>
            <col style={{ width: NUMBER_W }} />
            {l.columns.map((w, i) => <col key={i} style={{ width: w }} />)}
          </colgroup>
          <thead>
            <tr style={{ height: LETTERS_H }}>
              <th className={`sticky left-0 top-0 z-30 bg-neutral-200 ${line}`} />
              {l.columns.map((w, i) => (
                <th key={i} className={`sticky top-0 z-10 bg-neutral-200 text-2xs font-medium text-ink-muted ${line}`}>{w > 0 ? columnName(i) : ""}</th>
              ))}
            </tr>
          </thead>
          <tbody>
            {sheet.rows.filter(([n]) => !hidden.has(n)).map(([n, cells]) => {
              const styles = l.cell_styles[n] ?? [];
              return (
                <tr key={n} style={{ height: l.heights[n] ?? l.default_height }}>
                  <th scope="row" className={`sticky left-0 z-[5] bg-neutral-100 px-1 text-right text-2xs font-normal tabular text-ink-muted ${line}`}>{n}</th>
                  {l.columns.map((w, c) => {
                    if (covered.has(`${n}:${c}`)) return null;
                    const value = cells[c] ?? null;
                    const merge = span.get(`${n}:${c}`);
                    const index = styles[c];
                    const style = index == null ? undefined : l.styles[index];
                    // Text that does not fit is cut where the next cell has a value (Excel does the same).
                    const clip = !!merge || cells[c + 1] != null || typeof value === "number";
                    return (
                      <td key={c} rowSpan={merge?.rows} colSpan={merge?.cols} title={value === null ? undefined : String(value)}
                          className="max-w-0 px-0.5 py-0"
                          style={{ ...cellCss(style, typeof value === "number", clip), display: w === 0 && !merge ? "none" : undefined }}>
                        {value}
                      </td>
                    );
                  })}
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
    </>
  );
}
