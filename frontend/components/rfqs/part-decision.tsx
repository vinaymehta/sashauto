"use client";

import { useRef, useState } from "react";
import { api, ApiError } from "@/lib/api";
import { formatCount, formatDateOnly, formatDateTime } from "@/lib/format";
import type { Rfq, RfqDecision, RfqLine } from "@/lib/types";
import { useToast } from "@/components/toast";
import { Button } from "@/components/ui/button";
import { ChevronDownIcon } from "@/components/icons";
import { useDismiss } from "@/components/use-dismiss";

// Quote / NQ per part (client feedback 22 Dec 2026, point 6): SASH decides for every part whether to quote it or not
// (NQ). The server keeps who and when and audits each change. Parts still without a decision get a reminder email from
// 7 days after the RFQ arrived (every 3 days until the due date); after the due date they become NQ by themselves and the
// RFQ goes to the archive. The RFQ-level Quote submitted (QuoteSubmittedSwitch) is separate: the quote went to Deere.

const LABEL: Record<RfqDecision, string> = { quote: "Quote", nq: "NQ" };

async function decide(rfqId: number, lineIds: number[], decision: RfqDecision | null) {
  await api.post(`/api/rfqs/${rfqId}/decisions`, { line_ids: lineIds, decision: decision ?? "" });
}

// Soft pills for a part's decision, like the order status pills (Orders: Received / Dispatched).
const PILL: Record<RfqDecision | "none", { label: string; cls: string }> = {
  quote: { label: "Quote", cls: "border-green-300 bg-green-50 text-green-800" },
  nq: { label: "NQ", cls: "border-red-300 bg-red-50 text-red-800" },
  none: { label: "Decide", cls: "border-dashed border-amber-300 bg-amber-50/60 text-amber-800" },
};

function DecisionPill({ value, chevron = false }: { value: RfqDecision | null; chevron?: boolean }) {
  const { label, cls } = PILL[value ?? "none"];
  return (
    <span className={`inline-flex h-7 w-full items-center justify-center gap-1 whitespace-nowrap rounded-full border px-2.5 text-xs font-semibold ${cls}`}>
      {label}
      {chevron && <ChevronDownIcon size={12} strokeWidth={2.5} className="opacity-70" />}
    </span>
  );
}

// One part's Quote / NQ as a dropdown (client feedback 28 Dec 2026, like the order status on Orders): the decision as a
// pill; clicking it opens the Quote and NQ pills right under it in the cell (and Clear once decided by hand), with no box
// around them and nothing covering the rows below. Who chose it and when is in the tooltip, and under the pill unless
// `compact` (the working sheet's narrow column).
export function PartDecision({ rfqId, line, onSaved, compact = false }: { rfqId: number; line: RfqLine; onSaved: () => void; compact?: boolean }) {
  const notify = useToast();
  const [busy, setBusy] = useState(false);
  const [open, setOpen] = useState(false);
  const ref = useRef<HTMLDivElement>(null);
  useDismiss(ref, open, () => setOpen(false));
  const part = line.part_number ?? `Quote # ${line.quote_number}`;
  const manual = !!line.decision && !line.decision_auto;

  async function set(next: RfqDecision | null) {
    setOpen(false);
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

  return (
    <div ref={ref} className={compact ? "" : "w-28"}>
      <button type="button" onClick={() => setOpen(!open)} disabled={busy} aria-haspopup="menu" aria-expanded={open}
              aria-label={`Quote or NQ for ${part}: ${line.decision ? LABEL[line.decision] : "not decided"}`}
              title={`${by}${line.decision_at ? ` (${formatDateTime(line.decision_at)})` : ""}`}
              className="block w-full rounded-full transition-opacity hover:opacity-80 disabled:opacity-50">
        <DecisionPill value={line.decision} chevron />
      </button>
      {open && (
        <div role="menu" className="mt-1.5 flex flex-col gap-1.5">
          {(["quote", "nq"] as const).filter((v) => !(line.decision === v && manual)).map((v) => (
            <button key={v} type="button" role="menuitem" onClick={() => set(v)}
                    className="block w-full rounded-full transition-opacity hover:opacity-80">
              <DecisionPill value={v} />
            </button>
          ))}
          {manual && (
            <button type="button" role="menuitem" onClick={() => set(null)}
                    className="flex h-7 w-full items-center justify-center rounded-full border border-neutral-300 bg-white text-xs font-semibold text-ink-muted transition-colors hover:text-ink">
              Clear
            </button>
          )}
        </div>
      )}
      {!compact && <span className="mt-1 block text-2xs text-ink-faint">{by}</span>}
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
