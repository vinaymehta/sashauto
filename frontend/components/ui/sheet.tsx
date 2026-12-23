"use client";

import { useEffect, useRef, type ReactNode } from "react";
import { CloseIcon } from "../icons";
import { useDismiss } from "../use-dismiss";

// Side panel that slides in from the right, from right below the 56px navbar to the bottom of the window:
// 40% of the window on larger screens, full width on phones. Closes on backdrop click, the close button or
// Escape. The body is light gray so white section cards stand out; `footer` stays pinned at the bottom.
// `wide` is for panels holding wide tables (75% of the window on larger screens).
// `overlay={false}` keeps the page behind usable: no dim/blur backdrop, the page still scrolls and can be
// clicked, and only the close button or Escape closes the panel. Text styles are reset (left-aligned, wrapping), so
// a panel opened from a table cell does not inherit the cell's alignment or no-wrap. `floating`: the panel is opened
// over another one (rendered on <body>); clicks in it then do not close the panel below.
// Open overlay panels, and the body style to restore when the last one closes.
let locks = 0;
let saved = { overflow: "", paddingRight: "" };

function lockScroll() {
  const { body, documentElement } = document;
  if (locks++ > 0) return;
  saved = { overflow: body.style.overflow, paddingRight: body.style.paddingRight };
  const scrollbar = window.innerWidth - documentElement.clientWidth;
  body.style.overflow = "hidden";
  if (scrollbar > 0) body.style.paddingRight = `${scrollbar}px`;
}

function unlockScroll() {
  if (--locks > 0) return;
  locks = 0;
  document.body.style.overflow = saved.overflow;
  document.body.style.paddingRight = saved.paddingRight;
}

export function Sheet({ open, title, description, icon, onClose, children, footer, wide = false, overlay = true, floating = false, maxWidth = "" }: {
  open: boolean; title: ReactNode; description?: ReactNode; icon?: ReactNode; onClose: () => void; children: ReactNode; footer?: ReactNode;
  wide?: boolean; overlay?: boolean; floating?: boolean;
  maxWidth?: string; // a cap on wide screens (e.g. "md:max-w-[1180px]"), so a panel of text and cards is not stretched
}) {
  const panel = useRef<HTMLDivElement>(null);
  useDismiss(panel, open && overlay, onClose);

  useEffect(() => {
    if (!open || overlay) return;
    const onKey = (e: KeyboardEvent) => { if (e.key === "Escape") onClose(); };
    document.addEventListener("keydown", onKey);
    return () => document.removeEventListener("keydown", onKey);
  }, [open, overlay, onClose]);

  // The page behind the panel must not scroll. The scrollbar's width is replaced with padding so
  // the layout does not shift sideways and the panel reaches the window edge.
  // Panels can be stacked (an order opened from a Dashboard list) and close in any order: the first one to open
  // locks the page and the last one to close unlocks it (a count, not each panel's saved style, which would leave
  // the page locked when the lower panel closes first).
  useEffect(() => {
    if (!open || !overlay) return;
    lockScroll();
    return unlockScroll;
  }, [open, overlay]);

  if (!open) return null;

  return (
    <>
      {/* Dimming backdrop behind the drawer, below the navbar and right of the sidebar, open or folded (both stay sharp). */}
      {overlay && <div aria-hidden className="fixed inset-x-0 top-14 bottom-0 z-40 lg:left-[var(--sidebar-width,15rem)] animate-fade-in bg-neutral-950/20 backdrop-blur-sm" />}
      <div ref={panel} role="dialog" aria-modal={overlay} aria-labelledby="sheet-title" data-floating={floating || undefined}
           className={`fixed top-14 bottom-0 right-0 z-50 flex w-full animate-slide-in-right flex-col whitespace-normal border-l border-neutral-200 bg-neutral-100 text-left font-normal shadow-2xl ${wide ? "md:w-[75vw]" : "md:w-[40vw]"} md:min-w-110 ${maxWidth}`}>
        <header className="flex items-start justify-between gap-4 border-b border-line bg-white px-4 py-4 sm:px-6 sm:py-5">
          <div className="flex min-w-0 items-start gap-3.5">
            {icon && (
              <span aria-hidden className="flex h-10 w-10 shrink-0 items-center justify-center rounded-lg bg-tint-violet text-tint-violet-ink ring-1 ring-tint-violet-ink/15">
                {icon}
              </span>
            )}
            <div className="min-w-0">
              <h2 id="sheet-title" className="truncate text-lg font-semibold text-ink">{title}</h2>
              {description && <p className="mt-0.5 text-sm text-ink-muted">{description}</p>}
            </div>
          </div>
          <button type="button" onClick={onClose} aria-label="Close panel"
                  className="-mr-1.5 rounded-md p-1.5 text-ink-muted transition-colors hover:bg-subtle hover:text-ink">
            <CloseIcon size={18} />
          </button>
        </header>
        <div className="flex-1 overflow-y-auto px-4 py-5 sm:px-6 sm:py-6">{children}</div>
        {footer && <footer className="flex flex-wrap justify-end gap-2 border-t border-line bg-white px-4 py-3 sm:px-6 sm:py-4">{footer}</footer>}
      </div>
    </>
  );
}
