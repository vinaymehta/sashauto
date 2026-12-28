"use client";

import { useEffect, useRef, useState, type ReactNode } from "react";
import { createPortal } from "react-dom";
import { SearchIcon } from "@/components/icons";

export type PickableVendor = { id: number; name: string; code: string | null };

// A button that opens a searchable list of our vendors (type the name or the code), used by "+ Add supplier" in Send to
// suppliers and by the quoted supplier under Price on the working sheet (client feedback 25 Dec 2026, point 2d). The
// list sits on <body> at the button's place, so a table that scrolls sideways (the working sheet) does not cut it off;
// it closes on Escape, a click outside, or when the page scrolls under it. `sections` give the list in groups ("Sent
// to" first); `unavailable` names why a vendor cannot be picked ("no email"), shown greyed; `onClear` adds a first
// row that empties the choice.
export function VendorPicker<V extends PickableVendor>({ trigger, triggerClassName, triggerId, title, ariaLabel, disabled, sections, unavailable, onPick, onClear, clearLabel = "None", selectedId }: {
  trigger: ReactNode; triggerClassName: string; triggerId?: string; title?: string; ariaLabel?: string; disabled?: boolean;
  sections: { label?: string; vendors: V[] }[]; unavailable?: (v: V) => string | undefined;
  onPick: (id: number) => void; onClear?: () => void; clearLabel?: string; selectedId?: number | null;
}) {
  const [open, setOpen] = useState(false);
  const [q, setQ] = useState("");
  const [at, setAt] = useState<{ left: number; top?: number; bottom?: number } | null>(null);
  const button = useRef<HTMLButtonElement>(null);
  const panel = useRef<HTMLDivElement>(null);

  useEffect(() => {
    if (!open) return;
    const outside = (t: EventTarget | null) => !panel.current?.contains(t as Node) && !button.current?.contains(t as Node);
    const onPointer = (e: PointerEvent) => { if (outside(e.target)) setOpen(false); };
    const onKey = (e: KeyboardEvent) => { if (e.key === "Escape") { e.stopPropagation(); setOpen(false); } };
    const onScroll = (e: Event) => { if (outside(e.target)) setOpen(false); };
    document.addEventListener("pointerdown", onPointer);
    window.addEventListener("keydown", onKey, true);
    window.addEventListener("scroll", onScroll, true);
    window.addEventListener("resize", onScroll);
    return () => {
      document.removeEventListener("pointerdown", onPointer);
      window.removeEventListener("keydown", onKey, true);
      window.removeEventListener("scroll", onScroll, true);
      window.removeEventListener("resize", onScroll);
    };
  }, [open]);

  const term = q.trim().toLowerCase();
  const match = (v: V) => !term || v.name.toLowerCase().includes(term) || (v.code ?? "").toLowerCase().includes(term);
  const shown = sections.map((s) => ({ ...s, vendors: s.vendors.filter(match) })).filter((s) => s.vendors.length > 0);
  const pick = (fn: () => void) => { fn(); setOpen(false); };
  // Under the button, kept inside the window (and above it when there is no room below).
  function toggle() {
    setQ("");
    if (open || !button.current) { setOpen(false); return; }
    const r = button.current.getBoundingClientRect();
    const width = 320, height = 320;
    const left = Math.max(8, Math.min(r.left, window.innerWidth - width - 8));
    const above = r.bottom + 4 + height > window.innerHeight && r.top - 4 - height > 0;
    setAt(above ? { left, bottom: window.innerHeight - r.top + 4 } : { left, top: r.bottom + 4 });
    setOpen(true);
  }

  return (
    <>
      <button ref={button} id={triggerId} type="button" disabled={disabled} title={title} aria-label={ariaLabel} aria-haspopup="listbox" aria-expanded={open}
              onClick={toggle} className={triggerClassName}>
        {trigger}
      </button>
      {open && at && createPortal(
        <div ref={panel} style={at} data-floating
             className="fixed z-[60] w-80 overflow-hidden whitespace-normal rounded-lg border border-line bg-white text-left font-normal shadow-xl">
          <div className="flex items-center gap-2 border-b border-neutral-100 px-3">
            <SearchIcon size={14} className="text-ink-faint" />
            <input autoFocus value={q} onChange={(e) => setQ(e.target.value)} placeholder="Search vendor or code" aria-label="Search vendor or code"
                   className="h-9 w-full bg-transparent text-sm outline-none placeholder:text-ink-faint" />
          </div>
          <ul role="listbox" className="max-h-64 overflow-y-auto py-1">
            {onClear && selectedId != null && !term && (
              <li>
                <button type="button" onClick={() => pick(onClear)} className="w-full px-3 py-1.5 text-left text-sm text-ink-muted hover:bg-neutral-50">{clearLabel}</button>
              </li>
            )}
            {shown.length === 0 && <li className="px-3 py-2 text-sm text-ink-faint">No vendor found</li>}
            {shown.map((s, i) => (
              <li key={s.label ?? i}>
                {s.label && <span className="block px-3 pb-0.5 pt-2 text-2xs font-semibold uppercase tracking-wider text-ink-faint">{s.label}</span>}
                <ul>
                  {s.vendors.map((v) => {
                    const why = unavailable?.(v);
                    return (
                      <li key={v.id}>
                        <button type="button" role="option" aria-selected={v.id === selectedId} disabled={!!why} onClick={() => pick(() => onPick(v.id))}
                                className={`flex w-full items-center justify-between gap-3 px-3 py-1.5 text-left text-sm hover:bg-neutral-50 disabled:cursor-not-allowed disabled:text-ink-faint ${
                                  v.id === selectedId ? "bg-accent/5 font-medium text-ink" : "text-ink"}`}>
                          <span className="truncate">{v.name}</span>
                          <span className="shrink-0 text-xs text-ink-faint">{why ?? v.code ?? ""}</span>
                        </button>
                      </li>
                    );
                  })}
                </ul>
              </li>
            ))}
          </ul>
        </div>,
        document.body,
      )}
    </>
  );
}
