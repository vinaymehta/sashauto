"use client";

import { useEffect, useState } from "react";
import { formatDate, formatDateTime, todayIst } from "@/lib/format";
import type { RfqEntity, RfqSyncStatus } from "@/lib/types";
import { AlertIcon } from "@/components/icons";

// What GET /api/rfqs/sync adds to the last run's status, from the database (RfqSync.not_read / RfqSync.last_synced).
export type RfqNotRead = {
  id: number;
  rfq_number: string;
  entity: RfqEntity;
  due_date: string | null;
  kind: "no_quote" | "skipped" | "empty_grid" | "failed" | "not_tried";
  message: string | null; // why the last read failed (Rfq#details_error)
  tried_at: string | null; // when a sync last tried it
};
export type RfqLastSynced = {
  at: string | null; // the older of the two entities' newest RFQ lists from JDSN
  lists: Partial<Record<RfqEntity, string>>;
  missing: RfqEntity[]; // entities with no RFQ list from JDSN yet
  details_at: string | null; // the last time an RFQ's parts and drawings were read
};
type SyncExtras = { not_read?: RfqNotRead[]; last_synced?: RfqLastSynced };

const SHORT: Record<RfqEntity, string> = { india: "SASH India", inc: "SASH Inc" };
const DAY_MS = 24 * 60 * 60 * 1000;

// "Last synced: date, time" beside Sync from JDSN: when the RFQ lists were last downloaded from JDSN (both entities; the
// older one counts). Amber with a warning, and how many days ago ("26 days ago"), when that is more than a day ago, or
// an entity has never been synced.
export function LastSynced({ status }: { status?: RfqSyncStatus }) {
  const last = (status as (RfqSyncStatus & SyncExtras) | undefined)?.last_synced;
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    const timer = setInterval(() => setNow(Date.now()), 60_000);
    return () => clearInterval(timer);
  }, []);
  if (!last) return null;
  const old = !last.at || now - new Date(last.at).getTime() > DAY_MS;
  const stale = old || last.missing.length > 0;
  // Calendar days in India time (synced 4 Dec, today 30 Dec: 26 days ago), not full 24-hour periods.
  const days = last.at ? Math.round((Date.parse(todayIst(new Date(now))) - Date.parse(todayIst(new Date(last.at)))) / DAY_MS) : 0;
  const ago = `${days} day${days === 1 ? "" : "s"} ago`;
  const title = [
    ...(["india", "inc"] as RfqEntity[]).map((e) => `${SHORT[e]} RFQ list: ${last.lists[e] ? formatDateTime(last.lists[e]) : "never synced from JDSN"}`),
    `Parts and drawings last read: ${last.details_at ? formatDateTime(last.details_at) : "never"}`,
    ...(stale ? [`${old && last.at ? `Synced ${ago}` : "Not synced for every entity"}: run Sync from JDSN.`] : []),
  ].join("\n");
  return (
    <span title={title}
          className={`inline-flex items-center gap-1.5 rounded-md border px-2.5 py-1.5 text-xs ${stale ? "border-status-busy/30 bg-status-busy-bg font-medium text-status-busy" : "border-line bg-white text-ink-muted"}`}>
      {stale && <AlertIcon size={13} />}
      Last synced: {last.at ? formatDateTime(last.at) : "never"}
      {old && last.at && days >= 1 && <span className="font-normal">· {ago}</span>}
      {last.missing.length > 0 && <span className="font-normal">· {last.missing.map((e) => SHORT[e]).join(", ")} never</span>}
    </span>
  );
}

// The Sync problems tab's line for every open RFQ whose parts and drawings are not read yet (whatever the last run
// was), in three plain parts: what happened, what to do, and when a sync last tried it. `quiet`: left out on purpose
// (No Quote), not counted as a problem in the banner under the header.
export type NotReadProblem = {
  key: string; title: string; message: string; tone: "error" | "warning" | "info"; quiet?: boolean;
  what?: string; todo?: string; checked?: string | null;
};
export function notReadProblems(status: RfqSyncStatus): NotReadProblem[] {
  const today = todayIst();
  return ((status as RfqSyncStatus & SyncExtras).not_read ?? []).map((r) => {
    const name = `RFQ ${r.rfq_number} · ${SHORT[r.entity]}${r.due_date ? ` · due ${formatDate(r.due_date)}${r.due_date < today ? " (past due)" : ""}` : ""}`;
    const key = `rfq-${r.entity}-${r.rfq_number}`;
    const checked = r.tried_at ? formatDateTime(r.tried_at) : null;
    const base = { key, checked, message: "" };
    switch (r.kind) {
      case "no_quote":
        return { ...base, tone: "info", quiet: true, title: `${name}: not read, SASH answered No Quote`,
                 what: r.message ?? "SASH answered No Quote on every part in JDSN, so there is nothing to read.", todo: "Nothing." };
      case "skipped":
        return { ...base, tone: "info", title: `${name}: not read, the sync ran out of time`,
                 what: ["The sync stopped before it reached this RFQ.", r.message && `Before that: ${r.message}`].filter(Boolean).join(" "),
                 todo: "Nothing: the next Sync from JDSN reads it." };
      // Deere's side, not an app error: JDSN's own message (r.message) is technical, so it is said in plain words here.
      case "empty_grid":
        return { ...base, tone: "warning", title: `${name}: Deere has not added any parts yet`,
                 what: "On JDSN this RFQ is empty for SASH: no parts and no drawings to read. This is not an error in the app.",
                 todo: "Nothing now: every Sync from JDSN checks it again. If it is still empty close to the due date, open it on JDSN or ask Deere." };
      case "failed":
        return { ...base, tone: "error", title: `${name}: parts and drawings could not be read`,
                 what: r.message ?? "Reading this RFQ from JDSN failed.",
                 todo: "The next Sync from JDSN tries again. If it fails again, send this message to support." };
      default:
        return { ...base, tone: "info", title: `${name}: parts and drawings not read yet`,
                 what: "No sync has reached this RFQ yet: it came in a new RFQ list, or the last sync stopped before it.",
                 todo: "Nothing: the next Sync from JDSN reads it." };
    }
  });
}
