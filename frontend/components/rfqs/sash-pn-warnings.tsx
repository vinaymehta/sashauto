"use client";

import Link from "next/link";
import { useState } from "react";
import { api, ApiError } from "@/lib/api";
import type { RfqLine } from "@/lib/types";
import { AlertIcon } from "@/components/icons";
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

// One part's line in the warning, and under its SASH PN on the sheet: the old number on its drawing (Sanitise again),
// or a drawing not sanitised yet with the part's SASH PN (Sanitise now).
export function OutdatedDrawingNote({ rfqId, line, onChanged }: { rfqId: number; line: RfqLine; onChanged: () => void }) {
  const notify = useToast();
  const [busy, setBusy] = useState(false);
  const outdated = outdatedDrawings(line);
  const fresh = unsanitisedDrawings(line);
  const todo = [...outdated, ...fresh];
  if (todo.length === 0) return null;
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
  return (
    <span className="mt-1 flex flex-wrap items-center gap-x-2 gap-y-1 rounded-md border border-dec/40 bg-dec-bg/40 px-2 py-1 text-xs font-medium text-dec">
      <AlertIcon size={12} className="shrink-0" />
      <span>
        {outdated.length > 0 ? `Drawing still shows the old SASH PN ${outdated.map(oldNumber).join(", ")}` : `Drawing not sanitised yet with ${line.sash_pn}`}
      </span>
      {line.sash_pn && (
        <button type="button" onClick={(e) => { e.stopPropagation(); void again(); }} disabled={busy}
                className="rounded border border-dec/50 bg-white px-1.5 py-0.5 font-semibold text-dec hover:bg-dec-bg disabled:opacity-50">
          {busy ? "Sanitising…" : outdated.length > 0 ? "Sanitise again" : "Sanitise now"}
        </button>
      )}
    </span>
  );
}

// The box at the top: every part with no SASH PN (why, and Choose letter) and every drawing under an old SASH PN
// (Sanitise again). `onChoose` opens the letter dialog on the working sheet; without it (the RFQ panel) it links there.
export function SashPnWarnings({ rfqId, lines, onChanged, onChoose }: {
  rfqId: number; lines: RfqLine[]; onChanged: () => void; onChoose?: (line: RfqLine) => void;
}) {
  const noNumber = lines.filter((l) => !l.sash_pn);
  const outdated = lines.filter((l) => l.sash_pn && (outdatedDrawings(l).length > 0 || unsanitisedDrawings(l).length > 0));
  const count = noNumber.length + outdated.length;
  if (count === 0) return null;
  const name = (l: RfqLine) => [l.part_number, l.description].filter(Boolean).join(" · ");
  return (
    <div role="alert" className="rounded-lg border border-dec/50 border-l-4 border-l-dec bg-dec-bg/30 px-4 py-3">
      <p className="flex items-center gap-2 text-sm font-semibold text-dec">
        <AlertIcon size={15} />
        {count} part{count === 1 ? " needs" : "s need"} your action: nothing can go to a supplier for {count === 1 ? "it" : "them"} until done
      </p>
      <ul className="mt-2 space-y-1.5 text-sm text-ink">
        {noNumber.map((l) => (
          <li key={`n${l.id}`} className="flex flex-wrap items-center gap-x-2 gap-y-1">
            <span className="font-semibold">{name(l)}</span>
            <span className="text-ink-muted">{(l.sash_pn_note ?? "No SASH PN yet.").replace(/^No SASH PN yet: /, "No SASH PN: ")}</span>
            {onChoose ? (
              <button type="button" onClick={() => onChoose(l)}
                      className="rounded border border-dec/50 bg-white px-2 py-0.5 text-xs font-semibold text-dec hover:bg-dec-bg">Choose letter</button>
            ) : <Link href={`/rfqs/${rfqId}`} className="text-xs font-semibold text-accent hover:underline">Choose it on the Working sheet</Link>}
          </li>
        ))}
        {outdated.map((l) => (
          <li key={`o${l.id}`} className="flex flex-wrap items-center gap-x-2 gap-y-1">
            <span className="font-semibold">{name(l)}</span>
            <span className="text-ink-muted">
              {outdatedDrawings(l).length > 0 ? `SASH PN is now ${l.sash_pn}, but its drawing was sanitised with the previous one.`
                : `SASH PN is now ${l.sash_pn}: its drawing has no sanitised copy yet, so it cannot go to a supplier.`}
            </span>
            <OutdatedDrawingNote rfqId={rfqId} line={l} onChanged={onChanged} />
          </li>
        ))}
      </ul>
    </div>
  );
}
