"use client";

import { useEffect, useRef, useState, type PointerEvent as ReactPointerEvent } from "react";
import { createPortal } from "react-dom";
import { CloseIcon, DownloadIcon, MaximizeIcon, MinimizeIcon, PrintIcon } from "../icons";

const SIZE_KEY = "pdf-viewer-size";
const MIN_W = 420;
const MIN_H = 320;
const DEFAULT_SIZE = { w: 896, h: 0 }; // h 0: 92% of the window's height

type Size = { w: number; h: number };

function savedSize(): Size {
  try {
    const raw = window.localStorage.getItem(SIZE_KEY);
    const s = raw ? (JSON.parse(raw) as Partial<Size>) : null;
    if (s && typeof s.w === "number" && typeof s.h === "number") return { w: s.w, h: s.h };
  } catch {
    // storage blocked or the saved value unreadable: the default size
  }
  return DEFAULT_SIZE;
}

// The size fitted into the window now (a size saved on a bigger screen still fits a smaller one).
function fitted({ w, h }: Size): { width: number; height: number } {
  const maxW = window.innerWidth - 32;
  const maxH = window.innerHeight - 32;
  return {
    width: Math.max(Math.min(w, maxW), Math.min(MIN_W, maxW)),
    height: Math.max(Math.min(h || Math.round(window.innerHeight * 0.92), maxH), Math.min(MIN_H, maxH)),
  };
}

// In-app PDF viewer: the document on a white page in a large window over the app (not a new browser tab).
// Closes on ✕, Escape (only the viewer, not a panel underneath) or a click outside. Print opens the browser's print
// dialog for the document; `downloadUrl` adds a Download button. Its size is the viewer's own: drag the bottom-right
// corner to resize it, or Full screen / Restore; the size chosen is remembered in this browser for the next document.
export function PdfViewer({ url, title, downloadUrl, onClose }: { url: string; title: string; downloadUrl?: string; onClose: () => void }) {
  const box = useRef<HTMLDivElement>(null);
  const frame = useRef<HTMLIFrameElement>(null);
  const [size, setSize] = useState<Size>(savedSize);
  const [full, setFull] = useState(false);
  const [dragging, setDragging] = useState(false);
  const [, setViewport] = useState(0); // re-fits the size when the window is resized

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== "Escape") return;
      e.stopPropagation();
      onClose();
    };
    const onResize = () => setViewport((n) => n + 1);
    window.addEventListener("keydown", onKey, true);
    window.addEventListener("resize", onResize);
    return () => {
      window.removeEventListener("keydown", onKey, true);
      window.removeEventListener("resize", onResize);
    };
  }, [onClose]);

  // Dragging the corner: the window grows from its centre, so the corner moves by half of the change on each side.
  function startResize(e: ReactPointerEvent<HTMLDivElement>) {
    e.preventDefault();
    e.currentTarget.setPointerCapture(e.pointerId);
    const start = { x: e.clientX, y: e.clientY, ...fitted(size) };
    setDragging(true);
    let last = size;
    const move = (ev: PointerEvent) => {
      last = { w: Math.round(start.width + (ev.clientX - start.x) * 2), h: Math.round(start.height + (ev.clientY - start.y) * 2) };
      setSize(last);
    };
    const up = () => {
      window.removeEventListener("pointermove", move);
      window.removeEventListener("pointerup", up);
      setDragging(false);
      const kept = fitted(last);
      setSize({ w: kept.width, h: kept.height });
      try {
        window.localStorage.setItem(SIZE_KEY, JSON.stringify({ w: kept.width, h: kept.height }));
      } catch {
        // storage blocked: the size is kept for this document only
      }
    };
    window.addEventListener("pointermove", move);
    window.addEventListener("pointerup", up);
  }

  // The browser's own PDF toolbar and side panel are hidden so only the page shows.
  const src = `${url}${url.includes("#") ? "&" : "#"}toolbar=0&navpanes=0&view=FitH`;
  const style = full ? { width: "calc(100vw - 1rem)", height: "calc(100dvh - 1rem)" } : fitted(size);

  return createPortal(
    <div data-floating className={`fixed inset-0 z-[80] flex items-center justify-center bg-neutral-950/50 animate-fade-in ${full ? "p-2" : "p-4"} ${
           dragging ? "cursor-nwse-resize select-none" : ""}`}
         onPointerDown={(e) => { if (box.current && !box.current.contains(e.target as Node)) onClose(); }}>
      <div ref={box} role="dialog" aria-modal aria-label={title} style={style}
           className="relative flex flex-col overflow-hidden rounded-xl bg-white shadow-2xl">
        <div className="flex items-center justify-between gap-3 border-b border-line px-5 py-3">
          <p className="truncate text-sm font-semibold text-ink">{title}</p>
          <div className="flex shrink-0 items-center gap-1">
            <button type="button" onClick={() => { frame.current?.contentWindow?.focus(); frame.current?.contentWindow?.print(); }}
                    className="inline-flex h-8 items-center gap-1.5 rounded-md px-2.5 text-sm font-medium text-ink-muted hover:bg-subtle hover:text-ink">
              <PrintIcon size={15} />Print
            </button>
            {downloadUrl && (
              <a href={downloadUrl} className="inline-flex h-8 items-center gap-1.5 rounded-md px-2.5 text-sm font-medium text-ink-muted hover:bg-subtle hover:text-ink">
                <DownloadIcon size={15} />Download
              </a>
            )}
            <button type="button" onClick={() => setFull((v) => !v)} aria-label={full ? "Restore size" : "Full screen"} title={full ? "Restore size" : "Full screen"}
                    className="rounded-md p-1.5 text-ink-muted hover:bg-subtle hover:text-ink">
              {full ? <MinimizeIcon size={17} /> : <MaximizeIcon size={17} />}
            </button>
            <button type="button" onClick={onClose} aria-label="Close" className="rounded-md p-1.5 text-ink-muted hover:bg-subtle hover:text-ink">
              <CloseIcon size={18} />
            </button>
          </div>
        </div>
        {/* While resizing, the document must not swallow the pointer (an iframe takes the moves that cross it). */}
        <iframe ref={frame} src={src} title={title} className={`min-h-0 w-full flex-1 bg-neutral-100 ${dragging ? "pointer-events-none" : ""}`} />
        {!full && (
          <div role="separator" aria-label="Drag to resize" title="Drag to resize" onPointerDown={startResize}
               className="absolute bottom-0 right-0 flex h-5 w-5 cursor-nwse-resize items-end justify-end p-1 text-ink-faint hover:text-ink-muted">
            <svg width="10" height="10" viewBox="0 0 10 10" aria-hidden><path d="M9 1 1 9M9 5 5 9" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" /></svg>
          </div>
        )}
      </div>
    </div>,
    document.body,
  );
}
