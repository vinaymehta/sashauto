"use client";

import Link from "next/link";
import { useState } from "react";
import { formatDateOnly, formatQty } from "@/lib/format";
import type { RfqLine } from "@/lib/types";
import { useApi } from "@/components/use-api";
import type { SuppliersData } from "./supplier-sender";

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

// The supplier SASH's Price of the part is based on (point 12), next to Price: the suppliers it was sent to first, then
// any vendor; blank = not known. Shown in the part's last quote on a later RFQ.
export function QuotedSupplier({ rfqId, line, onSave }: { rfqId: number; line: RfqLine; onSave: (vendorId: string) => Promise<boolean> }) {
  const { data } = useApi<SuppliersData>(`/api/rfqs/${rfqId}/suppliers`, { only: "vendors" });
  const [saving, setSaving] = useState(false);
  const sent = [...new Map((line.supplier_sends ?? []).map((s) => [s.vendor_id, s.vendor_name])).entries()];
  const others = (data?.data.vendors ?? []).filter((v) => !sent.some(([id]) => id === v.id));
  const current = line.quoted_vendor_id?.toString() ?? "";
  return (
    <select value={current} disabled={saving} aria-label={`Supplier of the price of ${line.part_number}`} title="The supplier this Price is based on"
            onChange={async (e) => { setSaving(true); await onSave(e.target.value); setSaving(false); }}
            className="mt-1 h-7 w-full rounded-md border border-neutral-300 bg-white px-1 text-xs text-ink-muted disabled:opacity-60">
      <option value="">Supplier…</option>
      {line.quoted_vendor_id && !sent.some(([id]) => id === line.quoted_vendor_id) && !others.some((v) => v.id === line.quoted_vendor_id) && (
        <option value={current}>{line.quoted_vendor_name ?? `Vendor ${current}`}</option>
      )}
      {sent.length > 0 && (
        <optgroup label="Sent to">
          {sent.map(([id, name]) => <option key={id} value={id}>{name}</option>)}
        </optgroup>
      )}
      <optgroup label="All vendors">
        {others.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
      </optgroup>
    </select>
  );
}
