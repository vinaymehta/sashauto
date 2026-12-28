"use client";

import { useState } from "react";
import { api, ApiError } from "@/lib/api";
import { formatCount, formatDateOnly, formatDateTime } from "@/lib/format";
import type { Rfq, RfqDecision, RfqLine } from "@/lib/types";
import { useToast } from "@/components/toast";
import { Button } from "@/components/ui/button";

// Quote / NQ per part (client feedback 22 Dec 2026, point 6): SASH decides for every part whether to quote it or not
// (NQ). The server keeps who and when and audits each change. Parts still without a decision get a reminder email from
// 7 days after the RFQ arrived (every 3 days until the due date); after the due date they become NQ by themselves and the
// RFQ goes to the archive. The RFQ-level Quote submitted (QuoteSubmittedSwitch) is separate: the quote went to Deere.

const LABEL: Record<RfqDecision, string> = { quote: "Quote", nq: "NQ" };

async function decide(rfqId: number, lineIds: number[], decision: RfqDecision | null) {
  await api.post(`/api/rfqs/${rfqId}/decisions`, { line_ids: lineIds, decision: decision ?? "" });
}

// One part's Quote / NQ switch, with who chose it and when. Clicking the chosen one again clears it (not decided).
// `compact`: the working sheet's narrow Quote / NQ column (the two buttons stacked, who and when in the tooltip).
export function PartDecision({ rfqId, line, onSaved, compact = false }: { rfqId: number; line: RfqLine; onSaved: () => void; compact?: boolean }) {
  const notify = useToast();
  const [busy, setBusy] = useState(false);
  const part = line.part_number ?? `Quote # ${line.quote_number}`;

  async function set(value: RfqDecision) {
    const next = line.decision === value && !line.decision_auto ? null : value;
    setBusy(true);
    try {
      await decide(rfqId, [line.id], next);
      notify(next ? `${part}: ${LABEL[next]}.` : `${part}: decision cleared.`);
      onSaved();
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not save the decision.", "error");
    } finally {
      setBusy(false);
    }
  }

  const by = line.decision
    ? (line.decision_auto ? (line.decision === "quote" ? "Quote by itself: quote submitted, price typed" : "NQ by itself: due date passed") : `${line.decision_by ?? "—"} · ${formatDateOnly(line.decision_at)}`)
    : "Not decided yet";
  if (compact) {
    return (<>
      <div role="group" aria-label={`Quote or NQ for ${part}`} className="flex flex-col gap-1" title={by}>
        {(["quote", "nq"] as const).map((v) => {
          const on = line.decision === v;
          return (
            <button key={v} type="button" aria-pressed={on} disabled={busy} onClick={() => set(v)}
                    title={`${by}${on && !line.decision_auto ? "\nClick again to clear the decision" : ""}`}
                    className={`h-6 w-full rounded-md border px-1 text-xs font-semibold transition-colors disabled:opacity-50 ${
                      on ? (v === "quote" ? "border-inc bg-inc text-white shadow-sm" : "border-dec bg-dec text-white shadow-sm")
                        : "border-neutral-300 bg-white text-ink hover:border-neutral-400 hover:bg-neutral-50"}`}>
              {LABEL[v]}
            </button>
          );
        })}
      </div>
      {!line.decision && <span className="mt-0.5 block text-2xs text-tint-amber-ink">Not decided</span>}
    </>);
  }

  return (
    <div>
      <div role="group" aria-label={`Quote or NQ for ${part}`} className="inline-flex gap-1">
        {(["quote", "nq"] as const).map((v) => {
          const on = line.decision === v;
          return (
            <button key={v} type="button" aria-pressed={on} disabled={busy} onClick={() => set(v)}
                    title={on && !line.decision_auto ? "Click again to clear the decision" : undefined}
                    className={`h-7 min-w-14 rounded-md border px-2.5 text-xs font-semibold transition-colors disabled:opacity-50 ${
                      on ? (v === "quote" ? "border-inc bg-inc text-white shadow-sm" : "border-dec bg-dec text-white shadow-sm")
                        : "border-neutral-300 bg-white text-ink hover:border-neutral-400 hover:bg-neutral-50"}`}>
              {LABEL[v]}
            </button>
          );
        })}
      </div>
      {line.decision ? (
        <span className="mt-1 block text-2xs text-ink-faint" title={line.decision_at ? formatDateTime(line.decision_at) : undefined}>{by}</span>
      ) : <span className="mt-1 block text-2xs text-ink-faint">Not decided yet</span>}
    </div>
  );
}

// "Parts not decided: Quote all / NQ all" under an RFQ's parts, for the parts still without a decision.
export function DecideRestButtons({ rfqId, lines, onSaved }: { rfqId: number; lines: RfqLine[]; onSaved: () => void }) {
  const notify = useToast();
  const [busy, setBusy] = useState(false);
  const open = lines.filter((l) => l.decision === null);
  if (open.length === 0) return null;

  async function all(value: RfqDecision) {
    setBusy(true);
    try {
      await decide(rfqId, open.map((l) => l.id), value);
      notify(`${formatCount(open.length)} part${open.length === 1 ? "" : "s"}: ${LABEL[value]}.`);
      onSaved();
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not save the decisions.", "error");
    } finally {
      setBusy(false);
    }
  }

  // Only the two buttons: the RFQ panel puts them in its one action bar under the parts, with the text.
  return (<>
    <Button size="sm" disabled={busy} onClick={() => all("quote")}>Quote all {formatCount(open.length)}</Button>
    <Button size="sm" disabled={busy} onClick={() => all("nq")}>NQ all {formatCount(open.length)}</Button>
  </>);
}

// The list row's line under the part count: how many parts are decided (once the parts are read from JDSN).
export function DecisionCount({ rfq }: { rfq: Rfq }) {
  const { lines, quote = 0, nq = 0 } = rfq.line_counts;
  if (!rfq.details_synced_at || lines === 0) return null;
  const open = lines - quote - nq;
  return (
    <span className={`block text-xs ${open > 0 ? "font-medium text-tint-amber-ink" : "text-ink-muted"}`}
          title={`Quote ${formatCount(quote)} · NQ ${formatCount(nq)} · not decided ${formatCount(open)}`}>
      {open > 0 ? `${formatCount(open)} not decided` : "All decided"} · Q {formatCount(quote)} / NQ {formatCount(nq)}
    </span>
  );
}
