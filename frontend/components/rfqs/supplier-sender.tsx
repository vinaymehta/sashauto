"use client";

import Link from "next/link";
import { useState } from "react";
import { api, ApiError } from "@/lib/api";
import { formatCount, formatDateOnly } from "@/lib/format";
import { CheckIcon, CloseIcon, PlusIcon, SendIcon } from "@/components/icons";
import { useToast } from "@/components/toast";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Sheet } from "@/components/ui/sheet";
import { Table, Td, Th } from "@/components/ui/table";
import { SupplierReview, type SupplierPick, type SupplierReviewData } from "./supplier-review";
import { VendorPicker } from "./vendor-picker";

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
// `lineIds` (the parts ticked on the working sheet, point 2c of 25 Dec 2026): only those parts are listed and sent;
// empty or left out = every part.
export function SupplierSender({ rfqId, onSent, primary = false, lineIds }: { rfqId: number; onSent: () => void; primary?: boolean; lineIds?: number[] }) {
  const notify = useToast();
  const [data, setData] = useState<SuppliersData["data"] | null>(null);
  const [loading, setLoading] = useState(false);
  const [picks, setPicks] = useState<Record<number, number[]>>({}); // line id => vendor ids
  const [review, setReview] = useState<{ picks: SupplierPick[]; data: SupplierReviewData } | null>(null);
  const [busy, setBusy] = useState(false);
  const selected = lineIds?.length ?? 0;

  async function open() {
    setLoading(true);
    try {
      const res = await api.get<SuppliersData>(`/api/rfqs/${rfqId}/suppliers`);
      if (selected > 0) res.data.lines = res.data.lines.filter((l) => lineIds?.includes(l.id));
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
        <SendIcon size={15} className={primary ? "" : "text-ink-muted"} />{loading ? "Loading…" : selected > 0 ? `Send ${formatCount(selected)} selected to suppliers` : "Send to suppliers"}
      </Button>
      {data && (
        <Sheet open wide onClose={() => { if (!busy && !review) setData(null); }} title={selected > 0 ? `Send to suppliers · ${formatCount(selected)} selected part${selected === 1 ? "" : "s"}` : "Send to suppliers"} icon={<SendIcon size={18} />}
               footer={<>
                 <span className="mr-auto self-center text-sm text-ink-muted">
                   {formatCount(chosen.length)} email{chosen.length === 1 ? "" : "s"} · {formatCount(partCount)} part{partCount === 1 ? "" : "s"}
                 </span>
                 <Button variant="ghost" onClick={() => setData(null)} disabled={busy}>Cancel</Button>
                 <Button variant="primary" onClick={openReview} disabled={busy || chosen.length === 0}>{busy ? "Checking…" : "Review and send"}</Button>
               </>}>
          <div className="space-y-3">
            {data.lines.length === 0 && <p className="text-sm text-ink-muted">No parts read from JDSN yet.</p>}
            {data.lines.length > 0 && <>
              <Summary lines={data.lines} />
              <div className="overflow-hidden rounded-lg border border-line bg-white shadow-card">
                <Table fixed dense minWidth="min-w-[960px]">
                  <colgroup><col className="w-40" /><col className="w-40" /><col className="w-44" /><col /><col className="w-72" /></colgroup>
                  <thead><tr><Th>Part</Th><Th>Commodity</Th><Th title="For you only: never in the supplier's email">Quote #</Th><Th>Suppliers</Th><Th>Status</Th></tr></thead>
                  <tbody>
                    {data.lines.map((l) => (
                      <PartRow key={l.id} line={l} vendors={data.vendors} vendorsById={vendorsById} picked={picks[l.id] ?? []} onChange={(v) => set(l.id, v)} />
                    ))}
                  </tbody>
                </Table>
              </div>
            </>}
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

// One line above the table: how many parts, how many cannot go yet (the Status column says why; they are left out of
// the emails) and the commodities no vendor is tagged with yet (their parts get no suggestion).
function Summary({ lines }: { lines: SupplierLine[] }) {
  const open = lines.filter((l) => l.decision !== "nq");
  const blocked = open.filter((l) => l.blocked.length > 0).length;
  const byLetter = new Map<string, { name: string | null; parts: number }>();
  for (const l of open) {
    if (!l.commodity_letter || l.suggestions.length > 0) continue;
    const at = byLetter.get(l.commodity_letter) ?? { name: l.commodity_name, parts: 0 };
    byLetter.set(l.commodity_letter, { ...at, parts: at.parts + 1 });
  }
  const untagged = [...byLetter].map(([letter, v]) => `${letter} · ${shortName(v.name)}`).join(", ");
  return (
    <p className="flex flex-wrap items-center gap-x-2 gap-y-1 rounded-lg border border-line bg-white px-4 py-2.5 text-sm text-ink-muted">
      <span className="font-medium text-ink">{formatCount(lines.length)} part{lines.length === 1 ? "" : "s"}</span>
      {blocked > 0 && <>
        <span aria-hidden>·</span>
        <span title="Fix it on the working sheet (SASH PN, or Drawings → Sanitise), then open Send to suppliers again">
          <span className="font-medium text-status-fail">{blocked === open.length ? "None can be sent yet" : `${formatCount(blocked)} cannot be sent yet`}</span>
          {" "}(fix on the working sheet)
        </span>
      </>}
      {untagged && <>
        <span aria-hidden>·</span>
        <span>
          <span className="font-medium text-tint-amber-ink">No vendor tagged for {untagged}</span>: add one by hand, or tag vendors on{" "}
          <Link href="/vendors" className="font-medium text-accent hover:underline">Vendors</Link>
        </span>
      </>}
    </p>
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

// "+ Add supplier": a searchable list of the other vendors (by name or code); a vendor without email is greyed.
function AddSupplier({ vendors, onAdd }: { vendors: SupplierVendor[]; onAdd: (id: number) => void }) {
  return (
    <VendorPicker sections={[{ vendors }]} unavailable={(v) => (v.has_email ? undefined : "no email")} onPick={onAdd}
                  triggerClassName="inline-flex items-center gap-1 rounded-full border border-dashed border-neutral-300 px-2.5 py-1 text-sm font-medium text-ink-muted hover:border-accent hover:text-accent"
                  trigger={<><PlusIcon size={13} />Add supplier</>} />
  );
}

// One part as a row: its suggested suppliers (ticked) and any vendor added; Status says why it cannot go yet, or where
// it went before.
function PartRow({ line, vendors, vendorsById, picked, onChange }: {
  line: SupplierLine; vendors: SupplierVendor[]; vendorsById: Map<number, SupplierVendor>; picked: number[]; onChange: (vendors: number[]) => void;
}) {
  const suggested = line.suggestions.map((s) => s.vendor_id);
  const added = picked.filter((id) => !suggested.includes(id));
  const others = vendors.filter((v) => !suggested.includes(v.id) && !picked.includes(v.id));
  const toggle = (id: number) => onChange(picked.includes(id) ? picked.filter((v) => v !== id) : [...picked, id]);
  const nq = line.decision === "nq";
  const blocked = !nq && line.blocked.length > 0;
  return (
    <tr className={`align-top ${nq ? "opacity-60" : blocked ? "bg-status-fail-bg/40" : ""}`}>
      <Td className="py-3 font-semibold tabular">{line.sash_pn ?? <span className="text-dec">No SASH PN</span>}</Td>
      <Td className="py-3">
        {line.commodity_letter
          ? <span title={line.commodity_name ?? undefined} className="inline-block max-w-full truncate rounded bg-neutral-100 px-1.5 py-0.5 text-xs font-medium text-ink-muted">{line.commodity_letter} · {shortName(line.commodity_name)}</span>
          : <Badge tone="warn">No commodity letter</Badge>}
      </Td>
      <Td className="py-3 text-sm" title="For you only: never in the supplier's email">
        <span className="block truncate tabular">{line.quote_number}</span>
        <span className="block truncate text-xs text-ink-faint">{line.part_number}</span>
      </Td>
      <Td className="!whitespace-normal py-2.5">
        {blocked ? <span className="text-sm text-ink-faint">—</span> : nq ? <span className="text-sm text-ink-muted">Not sent to suppliers</span> : (
          <div className="flex flex-wrap items-center gap-2">
            {line.suggestions.map((s, i) => {
              const v = vendorsById.get(s.vendor_id);
              return v ? <SupplierChip key={v.id} vendor={v} on={picked.includes(v.id)} note={`#${i + 1}`} title={`Suggested #${i + 1}:\n${s.reasons.join("\n")}`} onToggle={() => toggle(v.id)} /> : null;
            })}
            {added.map((id) => {
              const v = vendorsById.get(id);
              return v ? <SupplierChip key={id} vendor={v} on note="added" onToggle={() => toggle(id)} removable /> : null;
            })}
            <AddSupplier vendors={others} onAdd={(id) => onChange([...picked, id])} />
          </div>
        )}
      </Td>
      <Td className="!whitespace-normal py-3 text-sm">
        {nq && <Badge tone="down">NQ</Badge>}
        {blocked && (
          <ul className="space-y-1">
            {line.blocked.map((why) => <li key={why} className="flex gap-1.5 font-medium text-status-fail"><CloseIcon size={13} className="mt-0.5 shrink-0" />{why}</li>)}
          </ul>
        )}
        {!nq && !blocked && (picked.length > 0
          ? <span className="inline-flex items-center gap-1.5 font-medium text-status-ok"><CheckIcon size={13} />Ready · {formatCount(picked.length)} supplier{picked.length === 1 ? "" : "s"}</span>
          : <span className="font-medium text-tint-amber-ink">No supplier picked</span>)}
        {line.sends.length > 0 && (
          <div className="mt-1 text-xs text-ink-muted">
            <p>Sent before:</p>
            <ul>{line.sends.map((s, i) => <li key={i}>{s.vendor_name} · {formatDateOnly(s.sent_at)}{s.sent_by ? ` · ${s.sent_by}` : ""}</li>)}</ul>
          </div>
        )}
      </Td>
    </tr>
  );
}
