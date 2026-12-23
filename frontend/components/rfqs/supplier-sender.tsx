"use client";

import { useState } from "react";
import { api, ApiError } from "@/lib/api";
import { formatCount, formatDateOnly, formatQty } from "@/lib/format";
import { CloseIcon, SendIcon } from "@/components/icons";
import { useToast } from "@/components/toast";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { ConfirmDialog } from "@/components/ui/confirm-dialog";
import { Sheet } from "@/components/ui/sheet";

export type SupplierVendor = { id: number; name: string; code: string | null; has_email: boolean; commodity_tags: string[]; process_tags: string[] };
type SupplierLine = {
  id: number; quote_number: string; part_number: string | null; sash_pn: string | null; decision: "quote" | "nq" | null;
  commodity_letter: string | null; commodity_name: string | null; tagged: number;
  suggestions: { vendor_id: number; reasons: string[] }[];
  sends: { vendor_id: number; vendor_name: string; sent_at: string; sent_by: string | null; files: string[] }[];
};
export type SuppliersData = { data: { lines: SupplierLine[]; vendors: SupplierVendor[] } };
type Preview = {
  problems: string[];
  batches: { vendor_id: number; vendor_name: string; recipients: string[];
    parts: { line_id: number; quote_number: string; sash_pn: string | null; category: string | null; eau: string | null; files: string[] }[] }[];
};

// Send to suppliers (client feedback 22 Dec 2026, point 11): per part, its top 3 suggested suppliers (vendors tagged
// with the part's commodity letter; the tooltip says why), ticked, with any vendor added or removed. Review shows what
// each supplier gets; Send queues ONE email per supplier with only its parts: SASH PN, category, EAU and the sanitised
// drawings. The server refuses when a part's SASH PN is missing or a Deere number, a drawing is not sanitised or stale.
export function SupplierSender({ rfqId, onSent, primary = false }: { rfqId: number; onSent: () => void; primary?: boolean }) {
  const notify = useToast();
  const [data, setData] = useState<SuppliersData["data"] | null>(null);
  const [loading, setLoading] = useState(false);
  const [picks, setPicks] = useState<Record<number, number[]>>({}); // line id => vendor ids
  const [preview, setPreview] = useState<Preview | null>(null);
  const [busy, setBusy] = useState(false);

  async function open() {
    setLoading(true);
    try {
      const res = await api.get<SuppliersData>(`/api/rfqs/${rfqId}/suppliers`);
      const emailed = new Set(res.data.vendors.filter((v) => v.has_email).map((v) => v.id));
      // Suggested suppliers ticked: not for an NQ part, a vendor without email or one the part already went to.
      setPicks(Object.fromEntries(res.data.lines.map((l) => [l.id, l.decision === "nq" ? [] : l.suggestions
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

  async function review() {
    setBusy(true);
    try {
      const res = await api.post<{ data: Preview }>(`/api/rfqs/${rfqId}/suppliers/preview`, { picks: payload() });
      setPreview(res.data);
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not check what would be sent.", "error");
    } finally {
      setBusy(false);
    }
  }

  async function send() {
    setBusy(true);
    try {
      const res = await api.post<{ data: { sent: { vendor: string; parts: number }[] } }>(`/api/rfqs/${rfqId}/suppliers/send`, { picks: payload() });
      const n = res.data.sent.length;
      notify(`${formatCount(n)} email${n === 1 ? "" : "s"} queued: ${res.data.sent.map((s) => `${s.vendor} (${s.parts} part${s.parts === 1 ? "" : "s"})`).join(", ")}.`);
      setPreview(null);
      setData(null);
      onSent();
    } catch (err) {
      const problems = err instanceof ApiError && err.details && typeof err.details === "object" ? (err.details as { problems?: string[] }).problems : undefined;
      if (problems?.length) setPreview({ problems, batches: [] });
      else notify(err instanceof ApiError ? err.message : "Could not send.", "error");
    } finally {
      setBusy(false);
    }
  }

  const set = (line: number, vendors: number[]) => setPicks((p) => ({ ...p, [line]: vendors }));
  const chosen = payload();
  const partCount = new Set(chosen.flatMap((c) => c.line_ids)).size;
  const vendorsById = new Map((data?.vendors ?? []).map((v) => [v.id, v]));
  const blocked = (preview?.problems.length ?? 0) > 0;

  return (
    <>
      <Button variant={primary ? "primary" : undefined} onClick={open} disabled={loading} title="Suggested suppliers per part, then one email per supplier with only the SASH PN and the sanitised drawings">
        <SendIcon size={15} className={primary ? "" : "text-ink-muted"} />{loading ? "Loading…" : "Send to suppliers"}
      </Button>
      {data && (
        <Sheet open wide onClose={() => { if (!busy) setData(null); }} title="Send to suppliers" icon={<SendIcon size={18} />}
               description="Per part, the top 3 vendors tagged with its commodity are ticked. Add or remove any vendor, then review what each supplier gets."
               footer={<>
                 <span className="mr-auto self-center text-sm text-ink-muted">
                   {formatCount(chosen.length)} email{chosen.length === 1 ? "" : "s"} · {formatCount(partCount)} part{partCount === 1 ? "" : "s"}
                 </span>
                 <Button variant="ghost" onClick={() => setData(null)} disabled={busy}>Cancel</Button>
                 <Button variant="primary" onClick={review} disabled={busy || chosen.length === 0}>{busy ? "Checking…" : "Review and send"}</Button>
               </>}>
          <div className="space-y-3">
            {data.lines.length === 0 && <p className="text-sm text-ink-muted">No parts read from JDSN yet.</p>}
            {data.lines.map((l) => (
              <PartSuppliers key={l.id} line={l} vendors={data.vendors} vendorsById={vendorsById} picked={picks[l.id] ?? []} onChange={(v) => set(l.id, v)} />
            ))}
          </div>
        </Sheet>
      )}
      {preview && (
        <div data-floating>
          <ConfirmDialog title={blocked ? "Cannot send yet" : `Send ${formatCount(preview.batches.length)} email${preview.batches.length === 1 ? "" : "s"}?`}
                         tone="primary" confirmLabel={blocked ? "Close" : "Send"} busyLabel="Sending…" busy={busy}
                         onConfirm={blocked ? () => setPreview(null) : send} onCancel={() => setPreview(null)}>
            {blocked ? (<>
              <p>Correct these first (on the working sheet, or untick the part or supplier):</p>
              <ul className="mt-2 max-h-72 list-disc space-y-1 overflow-y-auto pl-5">{preview.problems.map((p) => <li key={p}>{p}</li>)}</ul>
            </>) : (<>
              <p>One email per supplier, with only its parts: SASH PN, category, annual quantity and the sanitised drawings. No Deere PN, description, RFQ number, Deere original or JD standard.</p>
              <div className="mt-3 max-h-80 space-y-3 overflow-y-auto">
                {preview.batches.map((b) => (
                  <div key={b.vendor_id} className="rounded-md border border-line px-3 py-2">
                    <p className="font-semibold text-ink">{b.vendor_name}</p>
                    <p className="text-xs">{b.recipients.join(", ")}</p>
                    <ul className="mt-1 space-y-1">
                      {b.parts.map((p) => (
                        <li key={p.line_id} className="text-xs">
                          <span className="font-semibold text-ink">{p.sash_pn}</span>
                          {p.category ? ` · ${p.category}` : ""}{p.eau ? ` · ${formatQty(p.eau)} a year` : ""}
                          <span className="block text-ink-faint">{p.files.join(", ")}</span>
                        </li>
                      ))}
                    </ul>
                  </div>
                ))}
              </div>
            </>)}
          </ConfirmDialog>
        </div>
      )}
    </>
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
  const letter = line.commodity_letter ? `${line.commodity_letter}${line.commodity_name ? ` · ${line.commodity_name}` : ""}` : null;
  return (
    <section className="rounded-lg border border-line bg-white px-4 py-3 text-sm shadow-card">
      <div className="flex flex-wrap items-baseline gap-x-3 gap-y-1">
        <span className="font-semibold text-ink">{line.sash_pn ?? <span className="text-dec">No SASH PN</span>}</span>
        <span className="text-xs text-ink-faint">Quote # {line.quote_number} · {line.part_number} (internal)</span>
        {letter ? <Badge>{letter}</Badge> : <Badge tone="warn">No commodity letter</Badge>}
        {line.decision === "nq" && <Badge tone="down">NQ</Badge>}
      </div>
      {line.sends.length > 0 && (
        <ul className="mt-1 text-xs text-ink-muted">
          {line.sends.map((s) => <li key={`${s.vendor_id}-${s.sent_at}`}>Sent to {s.vendor_name} on {formatDateOnly(s.sent_at)}{s.sent_by ? ` by ${s.sent_by}` : ""}</li>)}
        </ul>
      )}
      <div className="mt-2 space-y-1">
        {line.suggestions.map((s, i) => {
          const v = vendorsById.get(s.vendor_id);
          if (!v) return null;
          return (
            <label key={v.id} title={`Suggested #${i + 1}:\n${s.reasons.join("\n")}`}
                   className={`flex items-center gap-2 ${v.has_email ? "cursor-pointer text-ink" : "text-ink-faint"}`}>
              <input type="checkbox" checked={picked.includes(v.id)} disabled={!v.has_email} onChange={() => toggle(v.id)} className="h-4 w-4 accent-[var(--color-accent)]" />
              <span className="font-medium">{v.name}</span>
              <span className="text-xs text-ink-muted">Suggested #{i + 1} · {s.reasons.slice(1).join(" · ") || s.reasons[0]}</span>
              {!v.has_email && <span className="text-xs text-dec">no email</span>}
            </label>
          );
        })}
        {line.suggestions.length === 0 && line.commodity_letter && (
          <p className="text-xs text-ink-muted">No vendor tagged {letter} yet: tag vendors on the Vendors page (Edit → Supplier Tags).</p>
        )}
        {added.map((id) => (
          <span key={id} className="flex items-center gap-2 text-ink">
            <input type="checkbox" checked onChange={() => toggle(id)} aria-label={`Untick ${vendorsById.get(id)?.name ?? "supplier"}`} className="h-4 w-4 accent-[var(--color-accent)]" />
            <span className="font-medium">{vendorsById.get(id)?.name ?? `Vendor ${id}`}</span>
            <span className="text-xs text-ink-muted">Added</span>
            <button type="button" aria-label="Remove" onClick={() => toggle(id)} className="rounded p-0.5 text-ink-faint hover:bg-neutral-100 hover:text-ink"><CloseIcon size={12} /></button>
          </span>
        ))}
      </div>
      <select value="" aria-label={`Add a supplier for ${line.sash_pn ?? line.quote_number}`} onChange={(e) => { if (e.target.value) onChange([...picked, Number(e.target.value)]); }}
              className="mt-2 h-8 w-full max-w-sm rounded-md border border-neutral-300 bg-white px-2 text-sm text-ink-muted">
        <option value="">Add a supplier…</option>
        {others.map((v) => <option key={v.id} value={v.id} disabled={!v.has_email}>{v.name}{v.has_email ? "" : " (no email)"}</option>)}
      </select>
    </section>
  );
}
