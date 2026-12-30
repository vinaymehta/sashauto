"use client";

import { useEffect, useState } from "react";
import { api, ApiError } from "@/lib/api";
import { formatDateOnly, formatDateTime } from "@/lib/format";
import type { Rfq } from "@/lib/types";
import { useToast } from "@/components/toast";
import { ConfirmDialog } from "@/components/ui/confirm-dialog";

// Quote submitted (Y / N) of an RFQ: the quote went to Deere. Client feedback 22 Dec 2026, point 7: a click asks to
// confirm before it changes; below the switch, who last changed it and when; for 30 minutes the person who changed it
// gets Undo (the server restores the value as it was). Every change and undo is in the audit log. The Quote / NQ of
// each part is separate (PartDecision).
const UNDO_MS = 30 * 60 * 1000;

export function QuoteSubmittedSwitch({ rfq, onSaved }: { rfq: Rfq; onSaved: (rfq: Rfq) => void }) {
  const notify = useToast();
  const [asking, setAsking] = useState<boolean | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  // Undo is offered for UNDO_MS after the change; the list is not reloaded on a timer, so the link hides itself then.
  const changedAt = rfq.quote_submitted_changed_at;
  const [expiredFor, setExpiredFor] = useState<string | null>(null);
  useEffect(() => {
    if (!rfq.quote_submitted_can_undo || !changedAt) return;
    const timer = setTimeout(() => setExpiredFor(changedAt), Math.max(0, Date.parse(changedAt) + UNDO_MS - Date.now()));
    return () => clearTimeout(timer);
  }, [rfq.quote_submitted_can_undo, changedAt]);
  const canUndo = rfq.quote_submitted_can_undo && expiredFor !== changedAt;

  async function change(value: boolean) {
    setBusy(true);
    setError(null);
    try {
      const res = await api.patch<{ data: Rfq }>(`/api/rfqs/${rfq.id}`, { quote_submitted: value });
      notify(`RFQ ${rfq.rfq_number}: quote ${value ? "submitted (Y)" : "not submitted (N)"}. Undo is under the switch for 30 minutes.`);
      setAsking(null);
      onSaved(res.data);
    } catch (err) {
      setError(err instanceof ApiError ? err.message : "Could not save.");
    } finally {
      setBusy(false);
    }
  }

  async function undo() {
    setBusy(true);
    try {
      const res = await api.post<{ data: Rfq }>(`/api/rfqs/${rfq.id}/undo_quote_submitted`, {});
      notify(`RFQ ${rfq.rfq_number}: change undone, Quote submitted is ${res.data.quote_submitted ? "Y" : "N"} again.`);
      onSaved(res.data);
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not undo.", "error");
    } finally {
      setBusy(false);
    }
  }

  const who = rfq.quote_submitted_changed_at
    ? { at: rfq.quote_submitted_changed_at, by: rfq.quote_submitted_changed_by }
    : rfq.quote_submitted && rfq.quote_submitted_at ? { at: rfq.quote_submitted_at, by: rfq.quote_submitted_by } : null;
  return (
    <div>
      <div role="radiogroup" aria-label={`Quote submitted for RFQ ${rfq.rfq_number}`} className="inline-flex rounded-md border border-line bg-subtle p-0.5">
        {([true, false] as const).map((v) => (
          <button key={String(v)} type="button" role="radio" aria-checked={rfq.quote_submitted === v} disabled={busy}
                  onClick={() => { if (v !== rfq.quote_submitted) { setError(null); setAsking(v); } }}
                  className={`w-9 rounded px-2 py-0.5 text-sm font-semibold transition-colors ${
                    rfq.quote_submitted === v ? (v ? "bg-inc text-white shadow-sm" : "bg-white text-ink shadow-sm") : "text-ink-muted hover:text-ink"}`}>
            {v ? "Y" : "N"}
          </button>
        ))}
      </div>
      {who && (
        <span className="mt-0.5 block truncate text-xs text-ink-faint" title={`Changed to ${rfq.quote_submitted ? "Y" : "N"} ${formatDateTime(who.at)} · ${who.by ?? ""}`}>
          {formatDateOnly(who.at)} · {who.by ?? "—"}
        </span>
      )}
      {canUndo && (
        <button type="button" onClick={undo} disabled={busy} className="text-xs font-medium text-accent hover:underline disabled:opacity-40">
          {busy ? "Undoing…" : "Undo"}
        </button>
      )}
      {asking !== null && (
        <ConfirmDialog title={asking ? "Mark the quote as submitted?" : "Mark the quote as not submitted?"} tone="primary"
                       confirmLabel={asking ? "Mark as submitted" : "Mark as not submitted"} busyLabel="Saving…"
                       busy={busy} error={error} closeOnOutside={false} onCancel={() => setAsking(null)} onConfirm={() => change(asking)}>
          <p>
            RFQ {rfq.rfq_number}: {asking ? "the quote went to Deere (Y)." : "the quote has not gone to Deere (N)."} Your name and the time are
            saved with it, and you can undo it for 30 minutes.
          </p>
        </ConfirmDialog>
      )}
    </div>
  );
}
