"use client";

import { useEffect, useRef, useState, type MouseEvent } from "react";
import { createPortal } from "react-dom";
import Link from "next/link";
import { api, ApiError } from "@/lib/api";
import type { AssistantConversation } from "@/lib/types";
import { useApi } from "../use-api";
import { useSession } from "../session";
import { AlertIcon, BoxIcon, CalendarIcon, CheckIcon, SparkIcon, TruckIcon } from "../icons";
import { formatCount } from "@/lib/format";
import { Kpi } from "../upload-summary";
import type { Tint } from "../ui/tint";
import { Alert, Spinner } from "../ui/feedback";
import { Sheet } from "../ui/sheet";
import { Markdown } from "./markdown";

type Conversation = { data: AssistantConversation };
const POLL_MS = 2000;
// Asked after every card question: the answer comes back as one JSON object in this shape, drawn as a headline, figure
// tiles, a breakdown with bars, a table and what needs action (CardInsightView).
const CARD_SHAPE = `{"headline":"","figures":[{"label":"","value":0,"unit":""}],"breakdown":{"title":"","items":[{"label":"","value":0}]},` +
  `"table":{"title":"","columns":[""],"rows":[[""]]},"action":""}`;
const CARD_FORMAT = "Stay on what this card shows: do not add other topics (for example past ship date values on an open value card). " +
  `Reply with ONLY one JSON object, no other text and no Markdown, in this shape: ${CARD_SHAPE}. headline: one sentence ` +
  "on what the figure is made of. figures: up to 4 key figures, the first being the card's own figure as shown (value a number; " +
  "unit such as pcs, orders, days, % or a currency code). " +
  "breakdown: how the main figure splits (up to 8 items, value a number). table: the main items behind it (up to 10 rows, every cell " +
  "plain text, dates like 02 Dec 2026). Use [] for a part that does not apply. action: one short sentence on what needs action.";

type CardInsight = {
  headline?: string;
  figures?: { label: string; value: number | string; unit?: string }[];
  breakdown?: { title?: string; items?: { label: string; value: number | string }[] };
  table?: { title?: string; columns?: string[]; rows?: (string | number | null)[][] };
  action?: string;
};

// AI insights, card by card: the same assistant, rules and cost as Ask AI. It reads only the data the user may see,
// every figure comes from a query it ran, and it runs only when its icon is clicked (about two model calls). Each
// insight is saved as an Ask AI chat, so "Open in Ask AI" continues it there. Shown only to users with Ask AI access.

// The small AI icon in a card's corner. Inside a card that is a link or a button, a click on it opens only the insight.
export function AiCardIcon({ label, onClick }: { label: string; onClick: () => void }) {
  if (!useSession().user?.assistant) return null;
  const open = (e: MouseEvent) => {
    e.preventDefault();
    e.stopPropagation();
    onClick();
  };
  return (
    <button type="button" onClick={open} aria-label={`AI insight: ${label}`} title="AI insight on this card"
            className="inline-flex h-6 w-6 shrink-0 items-center justify-center rounded-md text-accent transition-colors hover:bg-tint-violet">
      <SparkIcon size={14} />
    </button>
  );
}

// A Dashboard card's AI icon and its insight in a side sheet (rendered outside the card, so the card's own link or click
// does not fire). `question`: what to ask about the card, with the figure it shows.
export function AiCardInsight({ title, question }: { title: string; question: string }) {
  const [run, setRun] = useState(0);
  return (
    <>
      <AiCardIcon label={title} onClick={() => setRun((n) => n + 1)} />
      {run > 0 && createPortal(
        <Sheet open wide onClose={() => setRun(0)} title={`AI insight: ${title}`} icon={<SparkIcon size={18} />}
               description="From your data in the app, by the AI assistant. Every figure comes from a query it ran.">
          <CardInsightBody key={run} title={`${title} insight`} question={`${question} ${CARD_FORMAT}`} />
        </Sheet>,
        document.body,
      )}
    </>
  );
}

// Asks the question once (when the component using it mounts: key it by each new run), then follows the answer until it
// is done. `answer` is the assistant message (its steps grow while it works).
export function useAiAnswer(question: string, title: string) {
  const [id, setId] = useState<number | null>(null);
  const [error, setError] = useState<string | null>(null);
  const asked = useRef(false);
  const conversation = useApi<Conversation>(id ? `/api/assistant/${id}` : null);
  const answer = conversation.data?.data.messages.filter((m) => m.role === "assistant").at(-1);
  const working = !error && (!answer || answer.status === "pending" || answer.status === "running");

  useEffect(() => {
    if (asked.current) return;
    asked.current = true;
    api.post<Conversation>("/api/assistant", { question, title })
      .then((res) => setId(res.data.id))
      .catch((err) => setError(err instanceof ApiError ? err.message : "Could not ask the AI assistant."));
  }, [title, question]);

  const reload = conversation.reload;
  useEffect(() => {
    if (!id || !working) return;
    const timer = setInterval(reload, POLL_MS);
    return () => clearInterval(timer);
  }, [id, working, reload]);

  return { id, answer, working, error };
}

// While the AI works: what it is looking at (the queries it runs).
export function AiWorking({ steps }: { steps?: { purpose: string; error?: string }[] }) {
  return (
    <div className="rounded-lg border border-line bg-white p-4">
      <p className="flex items-center gap-2 text-sm text-ink"><Spinner className="h-4 w-4" />Looking at your data…</p>
      {!!steps?.length && (
        <ul className="mt-2 space-y-0.5 pl-6 text-xs text-ink-muted">
          {steps.map((s, i) => <li key={i}>{s.purpose || "Query"}{s.error ? " (failed, retrying)" : ""}</li>)}
        </ul>
      )}
    </div>
  );
}

// A Dashboard card's insight: asked once, followed until done, then drawn (CardInsightView); an answer that is not in
// the expected shape is shown as the AI wrote it.
function CardInsightBody({ title, question }: { title: string; question: string }) {
  const { id, answer, working, error } = useAiAnswer(question, title);
  if (error) return <Alert title="No insight this time">{error}</Alert>;
  if (working) return <AiWorking steps={answer?.steps} />;
  if (answer?.status === "failed") return <Alert title="No insight this time">{answer.error ?? "The AI assistant could not answer. Try again in a moment."}</Alert>;

  const data = parseJson<CardInsight>(answer?.content);
  return (
    <>
      {data ? <CardInsightView data={data} /> : <div className="rounded-lg border border-line bg-white p-4"><Markdown text={answer?.content ?? ""} /></div>}
      <p className="mt-4 border-t border-neutral-100 pt-2 text-xs text-ink-muted">
        By the AI from {answer?.steps.length ?? 0} {answer?.steps.length === 1 ? "query" : "queries"} of your data.{" "}
        {id && <Link href={`/assistant?c=${id}`} className="font-medium text-accent hover:underline">Open in Ask AI</Link>} to ask a follow-up.
      </p>
    </>
  );
}

// The JSON object in an answer (the AI may still wrap it in a code fence or a sentence), or null.
export function parseJson<T>(content: string | null | undefined): T | null {
  const text = content ?? "";
  const start = text.indexOf("{");
  const end = text.lastIndexOf("}");
  if (start < 0 || end <= start) return null;
  try {
    const value = JSON.parse(text.slice(start, end + 1)) as unknown;
    return value && typeof value === "object" ? (value as T) : null;
  } catch {
    return null;
  }
}

const TILE_TINTS: Tint[] = ["violet", "aqua", "amber", "inc"];
const TILE_ICONS = [BoxIcon, TruckIcon, CalendarIcon, CheckIcon];
const num = (value: unknown) => (typeof value === "number" ? value : Number(String(value ?? "").replace(/,/g, "")));
const show = (value: unknown) => (Number.isFinite(num(value)) && String(value ?? "").trim() !== "" ? formatCount(num(value)) : String(value ?? "—"));

// Headline, up to 4 figure tiles, the breakdown as bars, the table of main items and what needs action: the same look as
// a part's Insights in the product panel.
function CardInsightView({ data }: { data: CardInsight }) {
  const figures = (data.figures ?? []).slice(0, 4);
  const items = (data.breakdown?.items ?? []).filter((i) => Number.isFinite(num(i.value))).slice(0, 8);
  const max = Math.max(1, ...items.map((i) => Math.abs(num(i.value))));
  const columns = data.table?.columns ?? [];
  const rows = (data.table?.rows ?? []).slice(0, 10);
  return (
    <div className="space-y-4">
      {data.headline && <p className="text-[15px] leading-6 text-ink">{data.headline}</p>}

      {figures.length > 0 && (
        <dl className={`grid grid-cols-2 gap-3 ${figures.length >= 4 ? "lg:grid-cols-4" : figures.length === 3 ? "lg:grid-cols-3" : ""}`}>
          {figures.map((f, i) => {
            const Icon = TILE_ICONS[i % TILE_ICONS.length]!;
            return <Kpi key={`${f.label}-${i}`} label={f.label} value={show(f.value)} hint={f.unit || undefined} icon={<Icon size={15} />} tint={TILE_TINTS[i % TILE_TINTS.length]} />;
          })}
        </dl>
      )}

      {items.length > 0 && (
        <div className="rounded-lg border border-line bg-white p-4">
          <h4 className="mb-3 text-xs font-semibold uppercase tracking-wider text-ink-muted">{data.breakdown?.title || "Breakdown"}</h4>
          <ul className="space-y-2.5">
            {items.map((i, k) => (
              <li key={`${i.label}-${k}`}>
                <div className="flex items-baseline justify-between gap-3 text-sm">
                  <span className="min-w-0 truncate text-ink">{i.label}</span>
                  <span className="tabular shrink-0 font-semibold text-ink">{show(i.value)}</span>
                </div>
                <div className="mt-1 h-1.5 overflow-hidden rounded-full bg-neutral-100">
                  <span className="block h-full rounded-full bg-tint-violet-ink" style={{ width: `${(Math.abs(num(i.value)) / max) * 100}%` }} />
                </div>
              </li>
            ))}
          </ul>
        </div>
      )}

      {rows.length > 0 && columns.length > 0 && (
        <div className="overflow-hidden rounded-lg border border-line bg-white">
          {data.table?.title && <h4 className="border-b border-neutral-100 px-4 py-2.5 text-xs font-semibold uppercase tracking-wider text-ink-muted">{data.table.title}</h4>}
          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <thead className="bg-neutral-50 text-left text-xs font-semibold text-ink-muted">
                <tr>{columns.map((c, k) => <th key={k} className="whitespace-nowrap px-4 py-2">{c}</th>)}</tr>
              </thead>
              <tbody className="divide-y divide-neutral-100">
                {rows.map((r, k) => (
                  <tr key={k}>{columns.map((_, c) => <td key={c} className="whitespace-nowrap px-4 py-2 text-ink">{r[c] === null || r[c] === undefined || r[c] === "" ? "—" : String(r[c])}</td>)}</tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}

      {data.action && (
        <div className="flex gap-2.5 rounded-lg border border-tint-amber-ink/20 bg-tint-amber/50 px-4 py-3 text-sm text-ink">
          <AlertIcon size={16} className="mt-0.5 shrink-0 text-tint-amber-ink" />
          <p><b>Needs action:</b> {data.action}</p>
        </div>
      )}
    </div>
  );
}
