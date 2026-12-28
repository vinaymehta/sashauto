"use client";

import Link from "next/link";
import { useEffect, useRef, useState } from "react";
import { api, ApiError } from "@/lib/api";
import { formatCount, formatDateOnly } from "@/lib/format";
import { CheckIcon, CloseIcon, PlusIcon, SearchIcon, SendIcon } from "@/components/icons";
import { useToast } from "@/components/toast";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Sheet } from "@/components/ui/sheet";
import { SupplierReview, type SupplierPick, type SupplierReviewData } from "./supplier-review";

export type SupplierVendor = { id: number; name: string; code: string | null; has_email: boolean; commodity_tags: string[]; process_tags: string[] };
type SupplierLine = {
  id: number; blocked: string[]; quote_number: string; part_number: string | null; sash_pn: string | null; decision: "quote" | "nq" | null;
  commodity_letter: string | null; commodity_name: string | null; tagged: number;
  suggestions: { vendor_id: number; reasons: string[] }[];
  sends: { vendor_id: number; vendor_name: string; sent_at: string; sent_by: string | null; files: string[] }[];
};
export type SuppliersData = { data: { lines: SupplierLine[]; vendors: SupplierVendor[] } };

// Send to suppliers (client feedback 22 Dec 2026, point 11): per part, its top 3 suggested suppliers (vendors tagged
// with the part's commodity letter; the tooltip says why), ticked, with any vendor added or removed. "Review and send"
// opens every email as it goes (SupplierReview: subject and text, CC and attachments can be changed there); Send queues
// ONE email per supplier with only its parts: SASH PN, category, EAU and the sanitised drawings. The server refuses
// when a part's SASH PN is missing or a Deere number, a drawing is not sanitised or stale, or a text carries Deere data.
export function SupplierSender({ rfqId, onSent, primary = false }: { rfqId: number; onSent: () => void; primary?: boolean }) {
  const notify = useToast();
  const [data, setData] = useState<SuppliersData["data"] | null>(null);
  const [loading, setLoading] = useState(false);
  const [picks, setPicks] = useState<Record<number, number[]>>({}); // line id => vendor ids
  const [review, setReview] = useState<{ picks: SupplierPick[]; data: SupplierReviewData } | null>(null);
  const [busy, setBusy] = useState(false);

  async function open() {
    setLoading(true);
    try {
      const res = await api.get<SuppliersData>(`/api/rfqs/${rfqId}/suppliers`);
      const emailed = new Set(res.data.vendors.filter((v) => v.has_email).map((v) => v.id));
      // Suggested suppliers ticked: not for an NQ part or one that cannot go yet (no SASH PN, no sanitised drawing), a
      // vendor without email or one the part already went to.
      setPicks(Object.fromEntries(res.data.lines.map((l) => [l.id, l.decision === "nq" || l.blocked.length > 0 ? [] : l.suggestions
        .map((s) => s.vendor_id).filter((id) => emailed.has(id) && !l.sends.some((s) => s.vendor_id === id))])));
      setData(res.data);
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not load the suppliers.", "error");
    } finally {
      setLoading(false);
    }
  }

  // { vendor_id, line_ids } per supplier, from the ticks per part.
  function payload() {
    const byVendor = new Map<number, number[]>();
    for (const [line, vendors] of Object.entries(picks)) {
      for (const v of vendors) byVendor.set(v, [...(byVendor.get(v) ?? []), Number(line)]);
    }
    return [...byVendor].map(([vendor_id, line_ids]) => ({ vendor_id, line_ids }));
  }

  // Every email rendered by the server, nothing sent; the review window takes it from there.
  async function openReview() {
    setBusy(true);
    try {
      const chosenPicks = payload();
      const res = await api.post<{ data: SupplierReviewData }>(`/api/rfqs/${rfqId}/suppliers/preview`, { picks: chosenPicks });
      setReview({ picks: chosenPicks, data: res.data });
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not check what would be sent.", "error");
    } finally {
      setBusy(false);
    }
  }

  const set = (line: number, vendors: number[]) => setPicks((p) => ({ ...p, [line]: vendors }));
  const chosen = payload();
  const partCount = new Set(chosen.flatMap((c) => c.line_ids)).size;
  const vendorsById = new Map((data?.vendors ?? []).map((v) => [v.id, v]));

  return (
    <>
      <Button variant={primary ? "primary" : undefined} onClick={open} disabled={loading} title="Suggested suppliers per part, then one email per supplier with only the SASH PN and the sanitised drawings">
        <SendIcon size={15} className={primary ? "" : "text-ink-muted"} />{loading ? "Loading…" : "Send to suppliers"}
      </Button>
      {data && (
        <Sheet open wide onClose={() => { if (!busy && !review) setData(null); }} title="Send to suppliers" icon={<SendIcon size={18} />}
               description="Per part, the top 3 vendors tagged with its commodity are ticked. Add or remove any vendor, then review what each supplier gets."
               footer={<>
                 <span className="mr-auto self-center text-sm text-ink-muted">
                   {formatCount(chosen.length)} email{chosen.length === 1 ? "" : "s"} · {formatCount(partCount)} part{partCount === 1 ? "" : "s"}
                 </span>
                 <Button variant="ghost" onClick={() => setData(null)} disabled={busy}>Cancel</Button>
                 <Button variant="primary" onClick={openReview} disabled={busy || chosen.length === 0}>{busy ? "Checking…" : "Review and send"}</Button>
               </>}>
          <div className="space-y-3">
            {data.lines.length === 0 && <p className="text-sm text-ink-muted">No parts read from JDSN yet.</p>}
            <BlockedNotice lines={data.lines} />
            <UntaggedNotice lines={data.lines} />
            {data.lines.map((l) => (
              <PartSuppliers key={l.id} line={l} vendors={data.vendors} vendorsById={vendorsById} picked={picks[l.id] ?? []} onChange={(v) => set(l.id, v)} />
            ))}
          </div>
        </Sheet>
      )}
      {review && (
        <SupplierReview rfqId={rfqId} picks={review.picks} initial={review.data} onClose={() => setReview(null)}
                        onSent={() => { setReview(null); setData(null); onSent(); }} />
      )}
    </>
  );
}

// "U · Drive parts (couplings, …)" => "U · Drive parts" (the full name is the tooltip).
const shortName = (name: string | null) => (name ?? "").replace(/\s*\(.*\)\s*$/, "");

// Once, above the parts: how many parts cannot go yet (each card says why); they are left out of the emails.
function BlockedNotice({ lines }: { lines: SupplierLine[] }) {
  const blocked = lines.filter((l) => l.decision !== "nq" && l.blocked.length > 0).length;
  if (blocked === 0) return null;
  const all = blocked === lines.filter((l) => l.decision !== "nq").length;
  return (
    <div className="rounded-lg border border-status-fail/20 bg-status-fail-bg px-4 py-3 text-sm text-ink">
      <p className="font-medium text-status-fail">
        {all ? `No part can be sent yet` : `${formatCount(blocked)} part${blocked === 1 ? "" : "s"} cannot be sent yet`}
      </p>
      <p className="mt-0.5 text-xs text-ink-muted">
        Each red card says what is missing. Close this, fix it on the working sheet (SASH PN, or Drawings → Sanitise), then open Send to suppliers again.
        {!all && " The other parts can go now."}
      </p>
    </div>
  );
}

// Once, above the parts: the commodities no vendor is tagged with yet (their parts get no suggestion).
function UntaggedNotice({ lines }: { lines: SupplierLine[] }) {
  const byLetter = new Map<string, { name: string | null; parts: number }>();
  for (const l of lines) {
    if (!l.commodity_letter || l.suggestions.length > 0 || l.decision === "nq") continue;
    const at = byLetter.get(l.commodity_letter) ?? { name: l.commodity_name, parts: 0 };
    byLetter.set(l.commodity_letter, { ...at, parts: at.parts + 1 });
  }
  if (byLetter.size === 0) return null;
  const list = [...byLetter].map(([letter, v]) => `${letter} · ${shortName(v.name)} (${v.parts} part${v.parts === 1 ? "" : "s"})`).join(", ");
  return (
    <div className="rounded-lg border border-tint-amber-ink/20 bg-tint-amber/40 px-4 py-3 text-sm text-ink">
      <p className="font-medium">No supplier suggested for {list}</p>
      <p className="mt-0.5 text-xs text-ink-muted">
        No vendor is tagged with {byLetter.size === 1 ? "this commodity" : "these commodities"} yet. Add a supplier by hand below, or tag vendors on{" "}
        <Link href="/vendors" className="font-medium text-accent hover:underline">Vendors</Link> (Edit vendor → Commodity).
      </p>
    </div>
  );
}

// A supplier as a chip: ticked (it gets the email) or not; a vendor without email cannot be ticked.
function SupplierChip({ vendor, on, note, title, onToggle, removable }: {
  vendor: SupplierVendor; on: boolean; note?: string; title?: string; onToggle: () => void; removable?: boolean;
}) {
  const off = !vendor.has_email;
  return (
    <span title={title} className={`inline-flex items-center rounded-full border text-sm transition-colors ${
      off ? "border-line bg-neutral-50 text-ink-faint" : on ? "border-accent/40 bg-accent/10 text-ink" : "border-line bg-white text-ink-muted hover:border-neutral-400"}`}>
      <button type="button" onClick={onToggle} disabled={off} aria-pressed={on}
              className="inline-flex items-center gap-1.5 py-1 pl-2.5 pr-2.5 disabled:cursor-not-allowed">
        <span className={`flex h-4 w-4 items-center justify-center rounded-full border ${on ? "border-accent bg-accent text-white" : "border-neutral-300 bg-white"}`}>
          {on && <CheckIcon size={10} />}
        </span>
        <span className="font-medium">{vendor.name}</span>
        {note && <span className="text-xs text-ink-faint">{note}</span>}
        {off && <span className="text-xs text-dec">no email</span>}
      </button>
      {removable && (
        <button type="button" aria-label={`Remove ${vendor.name}`} onClick={onToggle} className="mr-1.5 rounded-full p-0.5 text-ink-faint hover:bg-neutral-200 hover:text-ink">
          <CloseIcon size={11} />
        </button>
      )}
    </span>
  );
}

// "+ Add supplier": a searchable list of the other vendors (by name or code); Escape or a click outside closes it.
function AddSupplier({ vendors, onAdd }: { vendors: SupplierVendor[]; onAdd: (id: number) => void }) {
  const [open, setOpen] = useState(false);
  const [q, setQ] = useState("");
  const box = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) return;
    const onPointer = (e: PointerEvent) => { if (box.current && !box.current.contains(e.target as Node)) setOpen(false); };
    const onKey = (e: KeyboardEvent) => { if (e.key === "Escape") { e.stopPropagation(); setOpen(false); } };
    document.addEventListener("pointerdown", onPointer);
    window.addEventListener("keydown", onKey, true);
    return () => { document.removeEventListener("pointerdown", onPointer); window.removeEventListener("keydown", onKey, true); };
  }, [open]);
  const term = q.trim().toLowerCase();
  const shown = vendors.filter((v) => !term || v.name.toLowerCase().includes(term) || (v.code ?? "").toLowerCase().includes(term));
  return (
    <div ref={box} className="relative inline-block">
      <button type="button" onClick={() => { setOpen((o) => !o); setQ(""); }}
              className="inline-flex items-center gap-1 rounded-full border border-dashed border-neutral-300 px-2.5 py-1 text-sm font-medium text-ink-muted hover:border-accent hover:text-accent">
        <PlusIcon size={13} />Add supplier
      </button>
      {open && (
        <div className="absolute left-0 top-full z-20 mt-1 w-80 overflow-hidden rounded-lg border border-line bg-white shadow-xl">
          <div className="flex items-center gap-2 border-b border-neutral-100 px-3">
            <SearchIcon size={14} className="text-ink-faint" />
            <input autoFocus value={q} onChange={(e) => setQ(e.target.value)} placeholder="Search vendor or code"
                   className="h-9 w-full bg-transparent text-sm outline-none placeholder:text-ink-faint" />
          </div>
          <ul className="max-h-64 overflow-y-auto py-1">
            {shown.length === 0 && <li className="px-3 py-2 text-sm text-ink-faint">No vendor found</li>}
            {shown.map((v) => (
              <li key={v.id}>
                <button type="button" disabled={!v.has_email} onClick={() => { onAdd(v.id); setOpen(false); }}
                        className="flex w-full items-center justify-between gap-3 px-3 py-1.5 text-left text-sm text-ink hover:bg-neutral-50 disabled:cursor-not-allowed disabled:text-ink-faint">
                  <span className="truncate">{v.name}</span>
                  <span className="shrink-0 text-xs text-ink-faint">{v.has_email ? v.code ?? "" : "no email"}</span>
                </button>
              </li>
            ))}
          </ul>
        </div>
      )}
    </div>
  );
}

// One part: where it went before, its suggested suppliers (ticked) and any vendor added.
function PartSuppliers({ line, vendors, vendorsById, picked, onChange }: {
  line: SupplierLine; vendors: SupplierVendor[]; vendorsById: Map<number, SupplierVendor>; picked: number[]; onChange: (vendors: number[]) => void;
}) {
  const suggested = line.suggestions.map((s) => s.vendor_id);
  const added = picked.filter((id) => !suggested.includes(id));
  const others = vendors.filter((v) => !suggested.includes(v.id) && !picked.includes(v.id));
  const toggle = (id: number) => onChange(picked.includes(id) ? picked.filter((v) => v !== id) : [...picked, id]);
  const nq = line.decision === "nq";
  const blocked = !nq && line.blocked.length > 0;
  return (
    <section className={`rounded-lg border bg-white px-4 py-3 shadow-card ${nq ? "border-line opacity-60" : blocked ? "border-status-fail/30" : "border-line"}`}>
      <div className="flex flex-wrap items-center gap-x-2.5 gap-y-1">
        <span className="text-[15px] font-semibold tabular text-ink">{line.sash_pn ?? <span className="text-dec">No SASH PN</span>}</span>
        {line.commodity_letter
          ? <span title={line.commodity_name ?? undefined} className="rounded bg-neutral-100 px-1.5 py-0.5 text-xs font-medium text-ink-muted">{line.commodity_letter} · {shortName(line.commodity_name)}</span>
          : <Badge tone="warn">No commodity letter</Badge>}
        {nq && <Badge tone="down">NQ</Badge>}
        <span className="ml-auto text-xs text-ink-faint" title="For you only: never in the supplier's email">Quote {line.quote_number} · {line.part_number}</span>
      </div>
      {line.sends.length > 0 && (
        <p className="mt-1 text-xs text-ink-muted">
          Sent before: {line.sends.map((s) => `${s.vendor_name} on ${formatDateOnly(s.sent_at)}${s.sent_by ? ` by ${s.sent_by}` : ""}`).join("; ")}
        </p>
      )}
      {blocked ? (
        <p className="mt-2 flex flex-wrap items-center gap-1.5 text-sm text-status-fail">
          <span className="font-medium">Cannot send yet:</span>
          {line.blocked.map((why) => <span key={why} className="rounded bg-status-fail-bg px-1.5 py-0.5 text-xs font-medium">{why}</span>)}
        </p>
      ) : (
      <div className="mt-2.5 flex flex-wrap items-center gap-2">
        {line.suggestions.map((s, i) => {
          const v = vendorsById.get(s.vendor_id);
          return v ? <SupplierChip key={v.id} vendor={v} on={picked.includes(v.id)} note={`#${i + 1}`} title={`Suggested #${i + 1}:\n${s.reasons.join("\n")}`} onToggle={() => toggle(v.id)} /> : null;
        })}
        {added.map((id) => {
          const v = vendorsById.get(id);
          return v ? <SupplierChip key={id} vendor={v} on note="added" onToggle={() => toggle(id)} removable /> : null;
        })}
        {nq ? <span className="text-xs text-ink-muted">NQ: not sent to suppliers</span> : <AddSupplier vendors={others} onAdd={(id) => onChange([...picked, id])} />}
      </div>
      )}
    </section>
  );
}
