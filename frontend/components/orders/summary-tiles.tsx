"use client";

import { formatQty } from "@/lib/format";
import { useBusiness } from "../business-switch";
import { InfoTip } from "../ui/info-tip";

type Totals = { ordered: string; delivered: string; in_transit: string; dispatched: string; pending_dtp: string; pending: string };

// The figures at the top of the Product summary and the PO summary, each with an "i" saying what it counts (as the
// Dashboard's cards). "Pending as per …" names the Business picked in the header (the figures are of that business):
// DTP or GMBH, Deere when both are shown (as the Products table).
export function SummaryTiles({ t }: { t: Totals }) {
  const { view } = useBusiness();
  const source = view === "gmbh" ? "GMBH" : view === "dtp" ? "DTP" : "Deere";
  const due = (v: string) => (Number(v) > 0 ? "text-amber-700" : "text-ink-faint");
  const tiles: { label: string; value: string; tone: string; dot: string; info: string }[] = [
    { label: "Total ordered", value: t.ordered, tone: "text-ink", dot: "bg-neutral-400",
      info: `Delivered to Deere + Pending as per ${source}: what Deere has received plus what it still lists as open in its latest file (Firm and Order).` },
    { label: "Delivered to Deere", value: t.delivered, tone: "text-green-700", dot: "bg-green-600",
      info: "Quantity on SASH Inc invoices to Deere (or an Outbound mark), or what Deere's file says it has received (Cumulative Receipt Quantity) when that is more, up to what was dispatched." },
    { label: "In transit", value: t.in_transit, tone: "text-violet-700", dot: "bg-violet-500",
      info: "Dispatched − Delivered: sent from SASH Faridabad, not yet delivered to Deere." },
    { label: "Dispatched", value: t.dispatched, tone: "text-violet-700", dot: "bg-violet-500",
      info: "Quantity dispatched from SASH Faridabad: SASH India invoices and the dispatched orders list." },
    { label: `Pending as per ${source}`, value: t.pending_dtp, tone: due(t.pending_dtp), dot: "bg-neutral-300",
      info: "Deere's view: Firm and Order Quantity still open in Deere's latest file, whether or not SASH has dispatched it. Goods on the way stay in it until Deere books them as received. A manual order counts its ordered − delivered; an order Deere took off its file, and freight already billed, count 0." },
    { label: "Pending to dispatch", value: t.pending, tone: due(t.pending), dot: "bg-neutral-300",
      info: "SASH's view: Total ordered − Dispatched, per PO line: what SASH Faridabad still has to send (a line dispatched beyond Deere's Quantity covers the next open lines of that PO line)." },
  ];
  return (
    <div className="grid grid-cols-2 gap-2 sm:grid-cols-3 lg:grid-cols-6">
      {tiles.map((tile) => (
        <div key={tile.label} className="rounded-md bg-neutral-50 px-3 py-2 ring-1 ring-line">
          <span className="flex items-center gap-1.5 text-xs text-ink-muted">
            <span className={`h-2 w-2 shrink-0 rounded-full ${tile.dot}`} />
            <span className="min-w-0 flex-1">{tile.label}</span>
            <InfoTip label={`About ${tile.label}`}>{tile.info}</InfoTip>
          </span>
          <span className={`block text-xl font-semibold tabular ${tile.tone}`}>{formatQty(tile.value)}</span>
        </div>
      ))}
    </div>
  );
}
