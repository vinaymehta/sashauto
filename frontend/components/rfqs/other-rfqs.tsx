"use client";

import Link from "next/link";
import { useState } from "react";
import { formatDate, formatQty } from "@/lib/format";
import type { RfqLine, RfqOtherRfq, RfqTab } from "@/lib/types";

// The RFQ list's tab names (Open = due today or later, or no due date yet).
const TAB_LABEL: Record<RfqTab, string> = { current: "Open", past_due: "Past due", archived: "Archived" };
const ENTITY_LABEL: Record<string, string> = { india: "SASH India", inc: "SASH Inc" };

function describe(r: RfqOtherRfq): string {
  return [`RFQ ${r.rfq_number}`, r.eau ? `EAU ${formatQty(r.eau)}` : "no EAU", ENTITY_LABEL[r.entity] ?? r.entity, TAB_LABEL[r.tab],
    r.due_date ? `due ${formatDate(r.due_date)}` : "no due date",
    r.open ? null : "no longer listed in JDSN"].filter(Boolean).join(" · ");
}

// Under a part's Deere PN (client feedback 24 Dec 2026, point 6): the other RFQs the same Deere part is on, each with
// the part's EAU on that RFQ (25 Dec feedback, point 10: the real volume, to bargain with the supplier), the tab of the
// RFQ list it is in and a link to its working sheet, which opens on this part (?part=, highlighted): "Also in RFQ 714026 · EAU 3,500 (Archived)". Two are shown, "+3
// more" opens the rest. `column`: in the working sheet's own Other RFQs column, "RFQ 714026" (the header says the rest).
export function OtherRfqs({ line, max = 2, column = false }: { line: RfqLine; max?: number; column?: boolean }) {
  const [all, setAll] = useState(false);
  const list = line.other_rfqs ?? [];
  if (list.length === 0) return null;
  const shown = all ? list : list.slice(0, max);
  const rest = list.length - shown.length;
  return (
    <span className={`${column ? "space-y-1.5 text-sm" : "mt-1 text-xs"} block whitespace-normal text-tint-amber-ink`} title={`Same Deere part on:\n${list.map(describe).join("\n")}`}>
      {shown.map((r) => (
        <span key={r.id} className="block">
          {column ? "RFQ" : "Also in RFQ"} <Link href={`/rfqs/${r.id}${line.part_number ? `?part=${encodeURIComponent(line.part_number)}` : ""}`}
                            title={`Open the working sheet of ${describe(r)}, with ${line.part_number ?? "this part"} highlighted`}
                            className="font-medium underline decoration-tint-amber-ink/40 underline-offset-2 hover:text-accent">{r.rfq_number}</Link>
          <span className="block text-xs text-ink-muted"><span className="tabular">{r.eau ? `EAU ${formatQty(r.eau)}` : "No EAU"}</span> · {TAB_LABEL[r.tab]}</span>
        </span>
      ))}
      {rest > 0 && (
        <button type="button" onClick={() => setAll(true)} className={`${column ? "text-xs" : "ml-1"} font-medium text-accent hover:underline`}>+{rest} more</button>
      )}
    </span>
  );
}
