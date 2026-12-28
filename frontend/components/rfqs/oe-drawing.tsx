"use client";

import { useEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import type { RfqLine } from "@/lib/types";
import { ChevronDownIcon, EyeIcon, FileIcon } from "@/components/icons";
import { PdfViewer } from "@/components/ui/pdf-viewer";

// The Deere original (OE) drawing of a part, from the working sheet (client feedback 25 Dec 2026, point 2b), so the
// sheet need not be left for the RFQ panel's Drawings tab. Internal only: the same route as the panel's "Original"
// (GET /api/rfqs/:id/drawings/:drawing_id, audited), opened in the app's own PDF viewer; a file that is not a PDF (a
// zip, a small picture) is downloaded. Several drawings open a small list in the cell; none = a greyed note.
// `icon`: an eye button only (the sheet's Action column); several drawings open a small list under it (on <body>).
export function OeDrawing({ rfqId, line, icon = false }: { rfqId: number; line: RfqLine; icon?: boolean }) {
  const [list, setList] = useState(false);
  const [viewing, setViewing] = useState<RfqLine["drawings"][number] | null>(null);
  const [at, setAt] = useState<{ left: number; top: number } | null>(null);
  const button = useRef<HTMLButtonElement>(null);
  const menu = useRef<HTMLSpanElement>(null);
  const drawings = line.drawings ?? [];
  const btn = "inline-flex max-w-full items-center gap-1 rounded text-xs font-medium text-accent hover:underline";

  // The icon's list closes on a click outside, Escape or a scroll.
  useEffect(() => {
    if (!at) return;
    const close = (e: Event) => { if (!menu.current?.contains(e.target as Node) && !button.current?.contains(e.target as Node)) setAt(null); };
    const key = (e: KeyboardEvent) => { if (e.key === "Escape") setAt(null); };
    document.addEventListener("pointerdown", close);
    window.addEventListener("scroll", close, true);
    window.addEventListener("keydown", key);
    return () => { document.removeEventListener("pointerdown", close); window.removeEventListener("scroll", close, true); window.removeEventListener("keydown", key); };
  }, [at]);

  const viewer = viewing && createPortal(
    <PdfViewer url={`/api/rfqs/${rfqId}/drawings/${viewing.id}?inline=1`} downloadUrl={`/api/rfqs/${rfqId}/drawings/${viewing.id}`}
               title={`Original (internal only) · ${line.part_number ?? "Drawing"} · ${viewing.filename}`} onClose={() => setViewing(null)} />,
    document.body,
  );
  const openFile = (d: RfqLine["drawings"][number]) => {
    if (d.filename.toLowerCase().endsWith(".pdf")) setViewing(d);
    else window.open(`/api/rfqs/${rfqId}/drawings/${d.id}`, "_blank");
  };

  if (icon) {
    const none = drawings.length === 0;
    const title = none ? (line.drawing_status === "none" ? "No OE drawing: Deere sent none for this part" : "No OE drawing: not read from JDSN yet")
      : drawings.length === 1 ? `See the Deere original drawing: ${drawings[0].filename} (internal only)` : `See the Deere original drawings (${drawings.length}, internal only)`;
    const click = () => {
      if (drawings.length === 1) { openFile(drawings[0]); return; }
      if (at || !button.current) { setAt(null); return; }
      const r = button.current.getBoundingClientRect();
      setAt({ left: Math.max(8, Math.min(r.right - 256, window.innerWidth - 264)), top: r.bottom + 4 });
    };
    return (<>
      <button ref={button} type="button" onClick={click} disabled={none} title={title} aria-label={title}
              className="relative inline-flex h-7 w-7 items-center justify-center rounded-md border border-line bg-white text-ink-muted hover:border-accent hover:text-accent disabled:cursor-not-allowed disabled:opacity-40 disabled:hover:border-line disabled:hover:text-ink-muted">
        <EyeIcon size={14} />
        {drawings.length > 1 && <span className="absolute -right-1 -top-1 rounded-full bg-accent px-1 text-2xs font-semibold leading-4 text-white">{drawings.length}</span>}
      </button>
      {at && createPortal(
        <span ref={menu} style={at} data-floating className="fixed z-[60] block w-64 rounded-lg border border-line bg-white py-1 shadow-xl">
          {drawings.map((d) => (
            <button key={d.id} type="button" onClick={() => { setAt(null); openFile(d); }} title={`Open ${d.filename}`}
                    className="block w-full truncate px-3 py-1.5 text-left text-xs font-medium text-ink hover:bg-neutral-50 hover:text-accent">{d.filename}</button>
          ))}
        </span>,
        document.body,
      )}
      {viewer}
    </>);
  }

  if (drawings.length === 0) {
    return (
      <span className="mt-1 inline-flex items-center gap-1 text-xs text-ink-faint"
            title={line.drawing_status === "none" ? "Deere sent no drawing for this part" : "The drawings are not read from JDSN yet"}>
        <FileIcon size={12} />No OE drawing
      </span>
    );
  }
  const open = (d: RfqLine["drawings"][number]) => {
    const url = `/api/rfqs/${rfqId}/drawings/${d.id}`;
    if (d.filename.toLowerCase().endsWith(".pdf")) setViewing(d);
    else window.open(url, "_blank");
  };
  return (
    <span className="mt-1 block">
      {drawings.length === 1 ? (
        <button type="button" onClick={() => open(drawings[0])} className={btn} title={`Open the Deere original: ${drawings[0].filename} (internal only)`}>
          <FileIcon size={12} className="shrink-0" />OE drawing
        </button>
      ) : (<>
        <button type="button" onClick={() => setList((l) => !l)} aria-expanded={list} className={btn} title="The Deere originals of this part (internal only)">
          <FileIcon size={12} className="shrink-0" />OE drawings ({drawings.length})
          <ChevronDownIcon size={11} className={`shrink-0 transition-transform ${list ? "rotate-180" : ""}`} />
        </button>
        {list && (
          <span className="mt-1 block space-y-0.5 rounded-md border border-line bg-subtle px-1.5 py-1">
            {drawings.map((d) => (
              <button key={d.id} type="button" onClick={() => open(d)} title={`Open ${d.filename}`}
                      className="block w-full truncate rounded px-1 py-0.5 text-left text-2xs font-medium text-ink hover:bg-white hover:text-accent">
                {d.filename}
              </button>
            ))}
          </span>
        )}
      </>)}
      {/* On <body>: the sheet's sticky first columns are stacking contexts that would cover a viewer opened inside them. */}
      {viewing && createPortal(
        <PdfViewer url={`/api/rfqs/${rfqId}/drawings/${viewing.id}?inline=1`} downloadUrl={`/api/rfqs/${rfqId}/drawings/${viewing.id}`}
                   title={`Original (internal only) · ${line.part_number ?? "Drawing"} · ${viewing.filename}`} onClose={() => setViewing(null)} />,
        document.body,
      )}
    </span>
  );
}
