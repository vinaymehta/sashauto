"use client";

import { useState, type ReactNode } from "react";
import Link from "next/link";
import { formatCount, formatDate } from "@/lib/format";
import { AlertIcon, BoxIcon, CalendarIcon, CheckIcon, SparkIcon, TruckIcon } from "../icons";
import { AiWorking, parseJson, useAiAnswer } from "../assistant/insights-button";
import { Markdown } from "../assistant/markdown";
import { useSession } from "../session";
import { Kpi } from "../upload-summary";
import { Badge } from "../ui/badge";
import { Button } from "../ui/button";
import { Alert } from "../ui/feedback";

// What the AI is asked to fill in for a part (numbers as numbers): drawn as tiles, a status bar and lists below.
type Insights = {
  businesses?: { business: string; orders: number; open_orders: number; open_qty: number; forecast_qty: number }[];
  pipeline?: { to_dispatch: number; dispatched: number; in_transit: number; delivered: number };
  status?: { status: string; orders: number; qty: number }[];
  past_ship_date?: { orders: number; qty: number };
  vendor_pos?: { count: number; ordered: number; received: number; remaining: number; vendors?: { name: string; remaining: number }[] };
  moq?: { moq: number; alerts: number };
  price_changes?: { kind: string; amount: string | number; currency?: string; date?: string; vendor?: string | null }[];
  action?: string;
};

const SHAPE = `{"businesses":[{"business":"dtp","orders":0,"open_orders":0,"open_qty":0,"forecast_qty":0}],` +
  `"pipeline":{"to_dispatch":0,"dispatched":0,"in_transit":0,"delivered":0},"status":[{"status":"none","orders":0,"qty":0}],` +
  `"past_ship_date":{"orders":0,"qty":0},"vendor_pos":{"count":0,"ordered":0,"received":0,"remaining":0,"vendors":[{"name":"","remaining":0}]},` +
  `"moq":{"moq":0,"alerts":0},"price_changes":[{"kind":"customer","amount":"","currency":"","date":"","vendor":""}],"action":""}`;

const question = (part: string) =>
  `Look up part ${part} across all businesses (dtp and gmbh) and reply with ONLY one JSON object, no other text and no Markdown, ` +
  `in exactly this shape (numbers as numbers, 0 or [] when none, dates as YYYY-MM-DD): ${SHAPE}. ` +
  "orders, open_orders and open_qty count Firm and Order rows only (Forecast only in forecast_qty), one entry per business that has rows. " +
  "pipeline is the quantity still to dispatch, dispatched, in transit and delivered to Deere. status lists the open orders by their latest " +
  "status_mark (none when there is none). vendor_pos covers this part's vendor POs, vendors the 5 with most still to receive. " +
  "price_changes are the last 3. action is one short sentence on what needs action.";

// The status bar's colours, by latest status.
const STATUS_COLOR: Record<string, string> = {
  none: "bg-neutral-300", received: "bg-tint-amber-ink", dispatched: "bg-tint-violet-ink", inbound: "bg-tint-aqua-ink", outbound: "bg-inc",
  partial: "bg-inc", "partial outbound": "bg-inc",
};
const STATUS_LABEL: Record<string, string> = { none: "No status" };

// Products → a part → Insights (at the bottom of the panel): on Get insights, the AI looks at the part's orders,
// dispatches, deliveries, vendor POs, MOQ alerts and price changes across DTP and GMBH, and the answer is drawn as figures,
// not text. It runs only when clicked (same rules and cost as Ask AI: about two model calls); only for users with Ask AI
// access. An answer that is not in the expected shape is shown as the AI wrote it.
export function PartInsights({ partNumber }: { partNumber: string }) {
  const allowed = !!useSession().user?.assistant;
  const [run, setRun] = useState(0);
  if (!allowed) return null;
  return (
    <section className="overflow-hidden rounded-lg border border-line bg-white shadow-card">
      <header className="flex min-h-12 flex-wrap items-center justify-between gap-2 border-b border-neutral-100 px-5 py-2">
        <h3 className="flex items-center gap-1.5 text-xs font-semibold uppercase tracking-wider text-ink-muted"><SparkIcon size={13} className="text-accent" />Insights</h3>
        <Button size="sm" onClick={() => setRun((n) => n + 1)}><SparkIcon size={14} className="text-accent" />{run ? "Refresh" : "Get insights"}</Button>
      </header>
      <div className="px-5 py-4">
        {run === 0
          ? <p className="text-sm text-ink-muted">The AI looks at this part&apos;s orders, dispatches, deliveries, vendor POs, MOQ alerts and price changes across DTP and GMBH. It runs only when you click Get insights.</p>
          : <InsightsBody key={run} partNumber={partNumber} />}
      </div>
    </section>
  );
}

function InsightsBody({ partNumber }: { partNumber: string }) {
  const { id, answer, working, error } = useAiAnswer(question(partNumber), `${partNumber} insights`);
  if (error) return <Alert title="No insights this time">{error}</Alert>;
  if (working) return <AiWorking steps={answer?.steps} />;
  if (answer?.status === "failed") return <Alert title="No insights this time">{answer.error ?? "The AI assistant could not answer. Try again in a moment."}</Alert>;

  const data = parseJson<Insights>(answer?.content);
  const footer = (
    <p className="mt-4 border-t border-neutral-100 pt-2 text-xs text-ink-muted">
      By the AI from {answer?.steps.length ?? 0} {answer?.steps.length === 1 ? "query" : "queries"} of your data.{" "}
      {id && <Link href={`/assistant?c=${id}`} className="font-medium text-accent hover:underline">Open in Ask AI</Link>} to ask a follow-up.
    </p>
  );
  if (!data) return <><Markdown text={answer?.content ?? ""} />{footer}</>;
  return <>{<InsightsView data={data} />}{footer}</>;
}

const n = (value: unknown) => (typeof value === "number" ? value : Number(value) || 0);
const pcs = (value: unknown) => `${formatCount(n(value))} pcs`;

function InsightsView({ data }: { data: Insights }) {
  const businesses = data.businesses ?? [];
  const openOrders = businesses.reduce((sum, b) => sum + n(b.open_orders), 0);
  const openQty = businesses.reduce((sum, b) => sum + n(b.open_qty), 0);
  const forecast = businesses.reduce((sum, b) => sum + n(b.forecast_qty), 0);
  const p = data.pipeline;
  const late = data.past_ship_date;
  const status = (data.status ?? []).filter((s) => n(s.qty) > 0 || n(s.orders) > 0);
  const statusTotal = status.reduce((sum, s) => sum + n(s.qty), 0);
  const po = data.vendor_pos;
  const received = po && n(po.ordered) > 0 ? Math.min(100, (n(po.received) / n(po.ordered)) * 100) : 0;
  const prices = data.price_changes ?? [];

  return (
    <div className="space-y-4">
      <dl className="grid grid-cols-2 gap-3 sm:grid-cols-3 xl:grid-cols-5">
        <Kpi label="Open orders" value={formatCount(openOrders)} hint={`${pcs(openQty)} open${forecast ? ` · Forecast ${pcs(forecast)}` : ""}`} icon={<BoxIcon size={15} />} tint="violet" />
        <Kpi label="Still to dispatch" value={formatCount(n(p?.to_dispatch))} hint="pcs" icon={<CalendarIcon size={15} />} tint="amber" />
        <Kpi label="Dispatched" value={formatCount(n(p?.dispatched))} hint={`pcs · ${pcs(p?.in_transit)} in transit`} icon={<TruckIcon size={15} />} tint="aqua" />
        <Kpi label="Delivered to Deere" value={formatCount(n(p?.delivered))} hint="pcs" icon={<CheckIcon size={15} />} tint="inc" />
        <Kpi label="Past ship date" value={formatCount(n(late?.orders))} hint={pcs(late?.qty)} icon={<AlertIcon size={15} />} tint={n(late?.orders) ? "dec" : "neutral"} tone={n(late?.orders) ? "down" : undefined} />
      </dl>

      {businesses.length > 0 && (
        <div className="flex flex-wrap gap-2">
          {businesses.map((b) => (
            <span key={b.business} className="inline-flex items-center gap-1.5 rounded-full border border-line bg-subtle px-3 py-1 text-xs text-ink">
              <span className="font-semibold uppercase">{b.business}</span>
              <span className="text-ink-muted">{formatCount(n(b.orders))} orders · {formatCount(n(b.open_orders))} open · {pcs(b.open_qty)}{n(b.forecast_qty) ? ` · Forecast ${pcs(b.forecast_qty)}` : ""}</span>
            </span>
          ))}
        </div>
      )}

      {statusTotal > 0 && (
        <Block title="Open orders by status">
          <div className="flex h-2.5 overflow-hidden rounded-full bg-neutral-100">
            {status.map((s) => <span key={s.status} className={STATUS_COLOR[s.status.toLowerCase()] ?? "bg-neutral-400"} style={{ width: `${(n(s.qty) / statusTotal) * 100}%` }} />)}
          </div>
          <ul className="mt-2.5 flex flex-wrap gap-x-5 gap-y-1 text-xs text-ink-muted">
            {status.map((s) => (
              <li key={s.status} className="flex items-center gap-1.5">
                <span className={`h-2 w-2 rounded-full ${STATUS_COLOR[s.status.toLowerCase()] ?? "bg-neutral-400"}`} />
                <span className="capitalize text-ink">{STATUS_LABEL[s.status.toLowerCase()] ?? s.status}</span>
                {formatCount(n(s.orders))} orders · {pcs(s.qty)}
              </li>
            ))}
          </ul>
        </Block>
      )}

      <div className="grid gap-4 lg:grid-cols-2">
        <Block title={`Vendor POs · ${formatCount(n(po?.count))}`}>
          {po && n(po.count) > 0 ? (
            <>
              <div className="flex items-baseline justify-between text-sm">
                <span className="text-ink-muted">Received <b className="tabular text-ink">{formatCount(n(po.received))}</b> of {pcs(po.ordered)}</span>
                <span className="tabular font-semibold text-tint-amber-ink">{pcs(po.remaining)} to receive</span>
              </div>
              <div className="mt-1.5 h-2 overflow-hidden rounded-full bg-neutral-100"><span className="block h-full rounded-full bg-tint-aqua-ink" style={{ width: `${received}%` }} /></div>
              {!!po.vendors?.length && (
                <ul className="mt-3 divide-y divide-neutral-100 text-sm">
                  {po.vendors.map((v) => (
                    <li key={v.name} className="flex justify-between gap-3 py-1.5"><span className="truncate text-ink">{v.name}</span><span className="tabular shrink-0 text-ink-muted">{pcs(v.remaining)} to receive</span></li>
                  ))}
                </ul>
              )}
            </>
          ) : <p className="text-sm text-ink-muted">No vendor PO for this part.</p>}
        </Block>

        <Block title="MOQ and prices">
          <div className="flex flex-wrap gap-2 text-sm">
            <Badge>MOQ {formatCount(n(data.moq?.moq))}</Badge>
            <Badge tone={n(data.moq?.alerts) ? "down" : undefined}>{formatCount(n(data.moq?.alerts))} MOQ alerts</Badge>
          </div>
          {prices.length > 0 ? (
            <ul className="mt-3 divide-y divide-neutral-100 text-sm">
              {prices.map((c, i) => (
                <li key={i} className="flex items-center justify-between gap-3 py-1.5">
                  <span className="min-w-0 truncate text-ink"><span className="capitalize">{c.kind}</span>{c.vendor ? ` · ${c.vendor}` : ""}</span>
                  <span className="tabular shrink-0 text-ink-muted"><b className="text-ink">{String(c.amount)}{c.currency ? ` ${c.currency}` : ""}</b>{c.date ? ` · ${formatDate(c.date)}` : ""}</span>
                </li>
              ))}
            </ul>
          ) : <p className="mt-3 text-sm text-ink-muted">No price changes.</p>}
        </Block>
      </div>

      {data.action && (
        <div className="flex gap-2.5 rounded-lg border border-tint-amber-ink/20 bg-tint-amber/50 px-4 py-3 text-sm text-ink">
          <AlertIcon size={16} className="mt-0.5 shrink-0 text-tint-amber-ink" />
          <p><b>Needs action:</b> {data.action}</p>
        </div>
      )}
    </div>
  );
}

function Block({ title, children }: { title: string; children: ReactNode }) {
  return (
    <div className="rounded-lg border border-line bg-white p-4">
      <h4 className="mb-2.5 text-xs font-semibold uppercase tracking-wider text-ink-muted">{title}</h4>
      {children}
    </div>
  );
}
