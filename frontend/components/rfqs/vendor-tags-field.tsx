"use client";

import { useState } from "react";
import { CloseIcon } from "@/components/icons";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/field";
import { useApi } from "@/components/use-api";

export type VendorTags = { data: { commodities: { letter: string; name: string }[]; processes: string[] } };
const COMMON_PROCESSES = ["Machining", "Casting", "Forging", "Stamping", "Fabrication", "Welding", "Heat treatment", "Rubber moulding", "Plastic moulding"];

// A vendor's supplier tags (client feedback 22 Dec 2026, point 11), in the vendor form: the RFQ commodity letters it
// supplies (H = Hardware, …: an RFQ part with that letter suggests it) and free process words (Machining, Casting, …:
// a word found in the part's description ranks it higher).
export function VendorTagsField({ commodity, process, onChange }: {
  commodity: string[]; process: string[]; onChange: (tags: { commodity_tags: string[]; process_tags: string[] }) => void;
}) {
  const { data, error } = useApi<VendorTags>("/api/vendors/tags");
  const [typed, setTyped] = useState("");
  const commodities = data?.data.commodities ?? [];
  const suggestions = [...new Set([...COMMON_PROCESSES, ...(data?.data.processes ?? [])])]
    .filter((p) => !process.some((t) => t.toLowerCase() === p.toLowerCase()));

  function toggle(letter: string) {
    const next = commodity.includes(letter) ? commodity.filter((l) => l !== letter) : [...commodity, letter].sort();
    onChange({ commodity_tags: next, process_tags: process });
  }
  function add() {
    const word = typed.replace(/\s+/g, " ").trim();
    if (!word || process.some((t) => t.toLowerCase() === word.toLowerCase())) return setTyped("");
    onChange({ commodity_tags: commodity, process_tags: [...process, word] });
    setTyped("");
  }

  return (
    <div className="space-y-5">
      <div className="space-y-2">
        <p className="text-sm font-medium text-ink">Commodities supplied</p>
        <p className="text-xs text-ink-muted">RFQ parts with one of these commodity letters suggest this vendor (RFQs → working sheet → Send to suppliers).</p>
        {error && <p className="text-sm text-dec">{error.message}</p>}
        {!data && !error && <p className="text-sm text-ink-muted">Loading…</p>}
        {data && commodities.length === 0 && <p className="text-sm text-ink-muted">No commodity letters yet: they are kept on the RFQs page (Commodity letters).</p>}
        <div className="grid gap-1.5 @md:grid-cols-2">
          {commodities.map((c) => (
            <label key={c.letter} className="flex cursor-pointer items-center gap-2 text-sm text-ink">
              <input type="checkbox" checked={commodity.includes(c.letter)} onChange={() => toggle(c.letter)} className="h-4 w-4 accent-[var(--color-accent)]" />
              <span className="font-semibold">{c.letter}</span> {c.name}
            </label>
          ))}
          {commodity.filter((l) => data && !commodities.some((c) => c.letter === l)).map((l) => (
            <label key={l} className="flex cursor-pointer items-center gap-2 text-sm text-ink-muted">
              <input type="checkbox" checked onChange={() => toggle(l)} className="h-4 w-4 accent-[var(--color-accent)]" />
              <span className="font-semibold">{l}</span> (letter no longer kept)
            </label>
          ))}
        </div>
      </div>
      <div className="space-y-2">
        <p className="text-sm font-medium text-ink">Processes</p>
        <p className="text-xs text-ink-muted">A process word found in an RFQ part&apos;s description ranks this vendor higher for that part.</p>
        {process.length > 0 && (
          <div className="flex flex-wrap gap-1.5">
            {process.map((t) => (
              <span key={t} className="inline-flex items-center gap-1 rounded border border-neutral-300 bg-white py-1 pl-2.5 pr-1 text-xs font-medium text-ink">
                {t}
                <button type="button" aria-label={`Remove ${t}`} onClick={() => onChange({ commodity_tags: commodity, process_tags: process.filter((p) => p !== t) })}
                        className="rounded p-0.5 text-ink-faint hover:bg-neutral-100 hover:text-ink"><CloseIcon size={12} /></button>
              </span>
            ))}
          </div>
        )}
        <div className="flex gap-2">
          <Input aria-label="Add a process" list="vendor-process-list" maxLength={40} placeholder="e.g. Machining" value={typed}
                 onChange={(e) => setTyped(e.target.value)} onKeyDown={(e) => { if (e.key === "Enter") { e.preventDefault(); add(); } }} className="w-60" />
          <Button size="sm" type="button" onClick={add} disabled={!typed.trim()}>Add</Button>
          <datalist id="vendor-process-list">{suggestions.map((p) => <option key={p} value={p} />)}</datalist>
        </div>
      </div>
    </div>
  );
}

// The tags as text for the vendor's Details tab (read-only): commodity letters with their names, the processes.
export function useVendorTagLabels(commodity: string[], process: string[]) {
  const { data } = useApi<VendorTags>(commodity.length ? "/api/vendors/tags" : null);
  const names = new Map((data?.data.commodities ?? []).map((c) => [c.letter, c.name]));
  return {
    commodities: commodity.length ? commodity.map((l) => (names.get(l) ? `${l} · ${names.get(l)}` : l)).join(", ") : null,
    processes: process.length ? process.join(", ") : null,
  };
}
