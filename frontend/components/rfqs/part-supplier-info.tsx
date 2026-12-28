"use client";

import Link from "next/link";
import { formatDateOnly, formatQty } from "@/lib/format";
import type { RfqLine } from "@/lib/types";

// Under a part on the working sheet (client feedback 22 Dec 2026, points 11 and 12): our last quote of the exact same
// Deere PN on another RFQ (price, date, RFQ no., supplier) and the suppliers the part was sent to.
export function PartSupplierNotes({ line }: { line: RfqLine }) {
  const q = line.last_quote;
  const sends = line.supplier_sends ?? [];
  if (!q && sends.length === 0) return null;
  return (
    <span className="mt-1 block space-y-0.5 text-xs">
      {q && (
        <span className="block text-tint-violet-ink" title={`Quote # ${q.quote_number} on RFQ ${q.rfq_number}: the same Deere PN`}>
          Last quoted {formatQty(q.price)} {q.currency} on {formatDateOnly(q.date)}, RFQ{" "}
          <Link href={`/rfqs/${q.rfq_id}`} className="font-medium underline decoration-neutral-300 underline-offset-2 hover:text-accent">{q.rfq_number}</Link>
          {q.vendor_name ? `, supplier ${q.vendor_name}` : ", supplier not recorded"}
        </span>
      )}
      {sends.length > 0 && (
        <span className="block text-ink-muted">
          Sent to {sends.map((s) => `${s.vendor_name} on ${formatDateOnly(s.sent_at)}`).join("; ")}
        </span>
      )}
    </span>
  );
}
