"use client";

import { useState } from "react";
import { CheckIcon, CloseIcon, PlusIcon } from "@/components/icons";
import { useApi } from "@/components/use-api";

export type VendorTags = { data: { commodities: { letter: string; name: string }[]; processes: string[] } };
const COMMON_PROCESSES = ["Machining", "Casting", "Forging", "Stamping", "Fabrication", "Welding", "Heat treatment", "Rubber moulding", "Plastic moulding"];
const MAX_PROCESSES = 20; // as Vendor::MAX_PROCESS_TAGS
const AUTO_TITLE = "Found in this vendor's product descriptions";

// A vendor's supplier tags (client feedback 22 Dec 2026, point 11), in the vendor form: the RFQ commodity letters it
// supplies (H = Hardware, …: an RFQ part with that letter suggests it) and free process words (Machining, Casting, …:
// a word found in the part's description ranks it higher). Letters as toggle chips; `auto`: the letters the app found
// in the vendor's parts (Vendors::CommodityFill), marked "auto" (one taken off here is not added again).
export function VendorTagsField({ commodity, process, auto = [], onChange }: {
  commodity: string[]; process: string[]; auto?: string[]; onChange: (tags: { commodity_tags: string[]; process_tags: string[] }) => void;
}) {
  const { data, error } = useApi<VendorTags>("/api/vendors/tags");
  const [typed, setTyped] = useState("");
  const commodities = data?.data.commodities ?? [];
  const gone = data ? commodity.filter((l) => !commodities.some((c) => c.letter === l)) : [];
  const term = typed.trim().toLowerCase();
  const suggestions = [...new Set([...COMMON_PROCESSES, ...(data?.data.processes ?? [])])]
    .filter((p) => !process.some((t) => t.toLowerCase() === p.toLowerCase()) && (!term || p.toLowerCase().includes(term)))
    .slice(0, 12);
  const full = process.length >= MAX_PROCESSES;

  function toggle(letter: string) {
    const next = commodity.includes(letter) ? commodity.filter((l) => l !== letter) : [...commodity, letter].sort();
    onChange({ commodity_tags: next, process_tags: process });
  }
  function add(text: string) {
    const word = text.replace(/\s+/g, " ").trim();
    setTyped("");
    if (!word || full || process.some((t) => t.toLowerCase() === word.toLowerCase())) return;
    onChange({ commodity_tags: commodity, process_tags: [...process, word] });
  }

  return (
    <div className="space-y-4">
      <Card title="Commodities supplied" count={commodity.length ? `${commodity.length} selected` : "None selected"}
            hint="An RFQ part with one of these letters suggests this vendor in Send to suppliers.">
        {error && <p className="text-sm text-dec">{error.message}</p>}
        {!data && !error && <p className="text-sm text-ink-muted">Loading…</p>}
        {data && commodities.length === 0 && <p className="text-sm text-ink-muted">No commodity letters yet: they are kept on the RFQs page (Commodity letters).</p>}
        {(commodities.length > 0 || gone.length > 0) && (
          <div className="grid grid-cols-2 gap-2 @md:grid-cols-3">
            {commodities.map((c) => {
              const on = commodity.includes(c.letter);
              const found = on && auto.includes(c.letter);
              return (
                <LetterTile key={c.letter} letter={c.letter} name={c.name.split(" (")[0]} on={on} note={found ? "From its parts" : undefined}
                            title={found ? `${c.letter} · ${c.name}: ${AUTO_TITLE}` : `${c.letter} · ${c.name}`} onToggle={() => toggle(c.letter)} />
              );
            })}
            {gone.map((l) => (
              <LetterTile key={l} letter={l} name="Removed letter" note="Click to take off" on muted
                          title={`${l}: this commodity letter was removed. Click to take it off.`} onToggle={() => toggle(l)} />
            ))}
          </div>
        )}
        {auto.some((l) => commodity.includes(l)) && (
          <p className="text-xs text-ink-muted">&quot;From its parts&quot; = found in this vendor&apos;s product descriptions. A letter you untick is not added again.</p>
        )}
      </Card>

      <Card title="Processes" count={process.length ? `${process.length} added` : "None added"}
            hint="A process word found in an RFQ part's description ranks this vendor higher for that part.">
        <div className={`flex min-h-10 flex-wrap items-center gap-1.5 rounded-md border border-line-strong bg-white px-2 py-1.5 focus-within:border-accent focus-within:ring-2 focus-within:ring-accent/20 ${full ? "bg-neutral-50" : ""}`}>
          {process.map((t) => (
            <span key={t} className="inline-flex items-center gap-1 rounded-md bg-neutral-100 py-0.5 pl-2 pr-0.5 text-sm text-ink">
              {t}
              <button type="button" aria-label={`Remove ${t}`} onClick={() => onChange({ commodity_tags: commodity, process_tags: process.filter((p) => p !== t) })}
                      className="rounded p-0.5 text-ink-muted hover:bg-neutral-200 hover:text-ink"><CloseIcon size={12} /></button>
            </span>
          ))}
          <input aria-label="Add a process" maxLength={40} disabled={full} value={typed}
                 placeholder={full ? `At most ${MAX_PROCESSES} processes` : process.length ? "Add another…" : "Type a process and press Enter"}
                 onChange={(e) => setTyped(e.target.value)}
                 onKeyDown={(e) => {
                   if (e.key === "Enter" || e.key === ",") { e.preventDefault(); add(typed); }
                   if (e.key === "Backspace" && !typed && process.length) onChange({ commodity_tags: commodity, process_tags: process.slice(0, -1) });
                 }}
                 className="min-w-40 flex-1 bg-transparent px-1 py-0.5 text-sm text-ink outline-none placeholder:text-ink-faint" />
        </div>
        {suggestions.length > 0 && !full && (
          <div className="flex flex-wrap items-center gap-x-1 gap-y-1.5">
            <span className="mr-1 text-xs text-ink-muted">Common:</span>
            {suggestions.map((p) => (
              <button key={p} type="button" onClick={() => add(p)} title={`Add ${p}`}
                      className="inline-flex items-center gap-1 rounded-md px-2 py-0.5 text-xs text-ink-soft ring-1 ring-line transition-colors hover:bg-accent/5 hover:text-accent hover:ring-accent/40">
                <PlusIcon size={11} />{p}
              </button>
            ))}
          </div>
        )}
      </Card>
    </div>
  );
}

function Card({ title, count, hint, children }: { title: string; count: string; hint: string; children: React.ReactNode }) {
  return (
    <section className="space-y-3 rounded-lg border border-line bg-white p-4">
      <div>
        <div className="flex items-center justify-between gap-3">
          <h3 className="text-sm font-semibold text-ink">{title}</h3>
          <span className="tabular rounded-full bg-neutral-100 px-2 py-0.5 text-xs text-ink-muted">{count}</span>
        </div>
        <p className="mt-0.5 text-xs text-ink-muted">{hint}</p>
      </div>
      {children}
    </section>
  );
}

// One commodity letter as a tile: a checkbox square, the letter and name; `note` a small line under the name.
function LetterTile({ letter, name, on, note, muted, title, onToggle }: {
  letter: string; name: string; on: boolean; note?: string; muted?: boolean; title: string; onToggle: () => void;
}) {
  return (
    <button type="button" onClick={onToggle} aria-pressed={on} title={title}
            className={`flex items-center gap-2.5 rounded-md border px-3 py-2 text-left transition-colors ${
              muted ? "border-line bg-neutral-50" : on ? "border-accent bg-accent/5" : "border-line bg-white hover:border-line-strong hover:bg-neutral-50"}`}>
      <span className={`flex h-4 w-4 shrink-0 items-center justify-center rounded border ${
        muted ? "border-neutral-300 bg-neutral-200 text-ink-muted" : on ? "border-accent bg-accent text-white" : "border-line-strong bg-white"}`}>
        {on && <CheckIcon size={11} />}
      </span>
      <span className="min-w-0">
        <span className={`block truncate text-sm ${muted ? "text-ink-muted" : "text-ink"}`}>
          <span className="tabular mr-1.5 font-semibold">{letter}</span>{name}
        </span>
        {note && <span className="block text-[11px] leading-tight text-ink-muted">{note}</span>}
      </span>
    </button>
  );
}

// The tags as text for the vendor's Details tab (read-only): commodity letters with their names, the processes.
// `auto`: the letters found in the vendor's parts, marked "(auto)".
export function useVendorTagLabels(commodity: string[], process: string[], auto: string[] = []) {
  const { data } = useApi<VendorTags>(commodity.length ? "/api/vendors/tags" : null);
  const names = new Map((data?.data.commodities ?? []).map((c) => [c.letter, c.name]));
  return {
    commodities: commodity.length
      ? commodity.map((l) => `${names.get(l) ? `${l} · ${names.get(l)}` : l}${auto.includes(l) ? " (auto)" : ""}`).join(", ")
      : null,
    processes: process.length ? process.join(", ") : null,
  };
}
