"use client";

import Link from "next/link";
import { useState } from "react";
import { api, ApiError } from "@/lib/api";
import type { RfqLine } from "@/lib/types";
import { AlertIcon, ChevronDownIcon } from "@/components/icons";
import { useToast } from "@/components/toast";

// SASH feedback 22 Dec 2026, point 4: a part whose letter must be chosen, or whose drawing was sanitised under an older
// SASH PN, is said loudly at the top of the working sheet and of the RFQ panel (not only in small text in the row).

const bare = (v: string | null | undefined) => (v ?? "").toUpperCase().replace(/[^A-Z0-9]/g, "");
const sanitised = (d: RfqLine["drawings"][number]) => d.sanitise_status === "ready" || d.sanitise_status === "approved";

// The part's sanitised drawings that carry another SASH PN than the part's own now (or the part has none now).
export function outdatedDrawings(line: RfqLine) {
  return line.drawings.filter((d) => sanitised(d) && (!line.sash_pn || !bare(d.sanitised_filename).startsWith(bare(line.sash_pn))));
}

// The part has a SASH PN now (a letter just chosen, say) but its drawing PDF has no sanitised copy yet (and the last try
// did not stop on a problem: that one is "Not clean", with its reasons, on the drawing itself).
export function unsanitisedDrawings(line: RfqLine) {
  if (!line.sash_pn) return [];
  return line.drawings.filter((d) => !sanitised(d) && d.filename.toLowerCase().endsWith(".pdf") && d.sanitise_warnings.length === 0);
}

// The SASH PN a sanitised copy was made with: its file name before "_<revision>.pdf".
export function oldNumber(d: RfqLine["drawings"][number]) {
  return (d.sanitised_filename ?? "").replace(/(_[^_]*)?\.pdf$/i, "") || "an older SASH PN";
}

// Sanitising a part's drawings again with its SASH PN now: the ones under an old SASH PN and the PDFs not sanitised yet.
function useSanitiseAgain(rfqId: number, line: RfqLine, onChanged: () => void) {
  const notify = useToast();
  const [busy, setBusy] = useState(false);
  const outdated = outdatedDrawings(line);
  const todo = [...outdated, ...unsanitisedDrawings(line)];
  async function again() {
    setBusy(true);
    try {
      for (const d of todo) await api.post(`/api/rfqs/${rfqId}/drawings/${d.id}/sanitise`, {});
      notify(`Drawing of ${line.part_number ?? "the part"} sanitised as ${line.sash_pn}.`);
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not sanitise the drawing.", "error");
    } finally {
      setBusy(false);
      onChanged();
    }
  }
  return { busy, again, outdated, todo, label: busy ? "Sanitising…" : outdated.length > 0 ? "Sanitise again" : "Sanitise now" };
}

// Under a part's SASH PN on the sheet: the old number on its drawing (Sanitise again), or a drawing not sanitised yet
// with the part's SASH PN (Sanitise now).
export function OutdatedDrawingNote({ rfqId, line, onChanged }: { rfqId: number; line: RfqLine; onChanged: () => void }) {
  const { busy, again, outdated, todo, label } = useSanitiseAgain(rfqId, line, onChanged);
  if (todo.length === 0) return null;
  return (
    <span className="mt-1 flex flex-wrap items-center gap-x-2 gap-y-1 rounded-md border border-dec/40 bg-dec-bg/40 px-2 py-1 text-xs font-medium text-dec">
      <AlertIcon size={12} className="shrink-0" />
      <span>
        {outdated.length > 0 ? `Drawing still shows the old SASH PN ${outdated.map(oldNumber).join(", ")}` : `Drawing not sanitised yet with ${line.sash_pn}`}
      </span>
      {line.sash_pn && (
        <button type="button" onClick={(e) => { e.stopPropagation(); void again(); }} disabled={busy}
                className="rounded border border-dec/50 bg-white px-1.5 py-0.5 font-semibold text-dec hover:bg-dec-bg disabled:opacity-50">
          {label}
        </button>
      )}
    </span>
  );
}

const actionClass = "inline-flex h-7 shrink-0 items-center whitespace-nowrap rounded-md border border-line bg-white px-2.5 text-xs font-semibold text-ink shadow-sm transition-colors hover:border-dec/50 hover:text-dec disabled:opacity-50";

function SanitiseButton({ rfqId, line, onChanged }: { rfqId: number; line: RfqLine; onChanged: () => void }) {
  const { busy, again, label } = useSanitiseAgain(rfqId, line, onChanged);
  return <button type="button" onClick={() => void again()} disabled={busy} className={actionClass}>{label}</button>;
}

// "No SASH PN yet: fits E … and U …: choose one." => "Fits E … and U …: choose one." (the tag already says No SASH PN).
const reasonText = (note: string | null) => {
  const text = (note ?? "").replace(/^No SASH PN( yet)?:\s*/i, "").trim();
  return text ? text[0].toUpperCase() + text.slice(1) : "No commodity letter chosen yet.";
};

// One row of the box: the part, a tag (what is wrong), why, and the action.
function WarningRow({ line, tag, children, action }: { line: RfqLine; tag: string; children: React.ReactNode; action: React.ReactNode }) {
  return (
    <li className="grid gap-x-5 gap-y-1.5 px-4 py-3 sm:grid-cols-[13rem_minmax(0,1fr)_auto] sm:items-center">
      <span className="min-w-0">
        <span className="block font-semibold tabular text-ink">{line.part_number ?? "—"}</span>
        {line.description && <span className="block truncate text-xs text-ink-muted" title={line.description}>{line.description}</span>}
      </span>
      <span className="min-w-0 text-sm text-ink-muted">
        <span className="mr-2 inline-flex rounded bg-dec-bg px-1.5 py-0.5 text-[11px] font-semibold uppercase tracking-wide text-dec">{tag}</span>
        {children}
      </span>
      <span className="sm:justify-self-end">{action}</span>
    </li>
  );
}

// Rows the box shows before "Show all": a long list (36 parts without a letter) must not push the working sheet down.
const PREVIEW_ROWS = 3;

// The box at the top: every part with no SASH PN (why, and Choose letter), a SASH PN that is the Deere number, and every
// drawing under an old SASH PN (Sanitise again). The first PREVIEW_ROWS, then "Show all". `onChoose` opens the letter
// dialog on the working sheet; without it (the RFQ panel) it links there.
export function SashPnWarnings({ rfqId, lines, onChanged, onChoose }: {
  rfqId: number; lines: RfqLine[]; onChanged: () => void; onChoose?: (line: RfqLine) => void;
}) {
  const [all, setAll] = useState(false);
  const noNumber = lines.filter((l) => !l.sash_pn);
  // A SASH PN saved before point 2 refused it: it is (or carries) the Deere part number.
  const deere = lines.filter((l) => l.sash_pn && l.sash_pn_problem);
  const outdated = lines.filter((l) => l.sash_pn && !l.sash_pn_problem && (outdatedDrawings(l).length > 0 || unsanitisedDrawings(l).length > 0));
  const count = noNumber.length + deere.length + outdated.length;
  if (count === 0) return null;
  const choose = (l: RfqLine, label: string) => onChoose
    ? <button type="button" onClick={() => onChoose(l)} className={actionClass}>{label}</button>
    : <Link href={`/rfqs/${rfqId}`} className={actionClass}>Open working sheet</Link>;
  return (
    <div role="alert" className="overflow-hidden rounded-lg border border-line border-l-4 border-l-dec bg-white shadow-card">
      <div className="flex items-start gap-3 border-b border-neutral-100 bg-dec-bg/40 px-4 py-3">
        <AlertIcon size={16} className="mt-0.5 shrink-0 text-dec" />
        <div>
          <p className="text-sm font-semibold text-dec">{count} part{count === 1 ? " needs" : "s need"} your action</p>
          <p className="text-xs text-ink-muted">Nothing can go to a supplier for {count === 1 ? "it" : "them"} until this is done.</p>
        </div>
      </div>
      <ul className="divide-y divide-neutral-100">
        {[...noNumber.map((l) => (
          <WarningRow key={`n${l.id}`} line={l} tag="No SASH PN" action={choose(l, "Choose letter")}>{reasonText(l.sash_pn_note)}</WarningRow>
        )),
        ...deere.map((l) => (
          <WarningRow key={`d${l.id}`} line={l} tag="Deere number"
                      action={l.sash_pn_source === "product" ? null : choose(l, "Change SASH PN")}>
            SASH PN {l.sash_pn_problem}: suppliers would see Deere&apos;s number.{" "}
            {l.sash_pn_source === "product" ? `It comes from Products: correct ${l.part_number}'s SASH Part on Products.` : "Give it SASH's own SASH PN."}
          </WarningRow>
        )),
        ...outdated.map((l) => (
          <WarningRow key={`o${l.id}`} line={l} tag="Drawing" action={<SanitiseButton rfqId={rfqId} line={l} onChanged={onChanged} />}>
            {outdatedDrawings(l).length > 0 ? `SASH PN is now ${l.sash_pn}, but the drawing still shows ${outdatedDrawings(l).map(oldNumber).join(", ")}.`
              : `SASH PN is now ${l.sash_pn}, but the drawing has no sanitised copy yet.`}
          </WarningRow>
        ))].slice(0, all ? undefined : PREVIEW_ROWS)}
      </ul>
      {count > PREVIEW_ROWS && (
        <button type="button" onClick={() => setAll((v) => !v)} aria-expanded={all}
                className="flex w-full items-center justify-center gap-1.5 border-t border-neutral-100 px-4 py-2 text-sm font-medium text-accent hover:bg-subtle">
          {all ? "Show fewer" : `Show all ${count} parts`}
          <ChevronDownIcon size={14} className={all ? "rotate-180" : ""} />
        </button>
      )}
    </div>
  );
}
