"use client";

import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, type MouseEvent, type ReactNode } from "react";
import Link from "next/link";
import { api, ApiError } from "@/lib/api";
import type { AssistantConversation } from "@/lib/types";
import { useApi } from "../use-api";
import { useSession } from "../session";
import { CloseIcon, SparkIcon } from "../icons";
import { Alert, Spinner } from "../ui/feedback";
import { Markdown } from "./markdown";

type Conversation = { data: AssistantConversation };
const POLL_MS = 2000;
// Asked after every card question: a short plain-text answer, no tables (the manager's wish, 2026-12-07).
const CARD_FORMAT = "Stay on what this card shows: do not add other topics (for example past ship date values on an open value card). " +
  "Answer in plain text only, never a table: one or two sentences on what the card's figure is made of, then up to 6 short bullet " +
  "points with figures, then one line starting \"Needs action:\" on what needs action.";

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

// The Dashboard's AI insights, shown on the page itself (not in a side sheet): a card's AI icon opens its insight in one
// full-width panel at the top of the Dashboard (DashboardInsightPanel), scrolled into view; another card's icon replaces
// it and × closes it. DashboardInsights holds which card is shown, around the whole page body.
type ShownInsight = { title: string; question: string; run: number };
const InsightContext = createContext<{ shown: ShownInsight | null; show: (title: string, question: string) => void; close: () => void } | null>(null);

export function DashboardInsights({ children }: { children: ReactNode }) {
  const [shown, setShown] = useState<ShownInsight | null>(null);
  const show = useCallback((title: string, question: string) => {
    setShown((current) => ({ title, question, run: (current?.run ?? 0) + 1 }));
  }, []);
  const close = useCallback(() => setShown(null), []);
  const value = useMemo(() => ({ shown, show, close }), [shown, show, close]);
  return <InsightContext.Provider value={value}>{children}</InsightContext.Provider>;
}

// A card's AI icon: opens that card's insight in the panel at the top of the Dashboard.
export function AiCardInsight({ title, question }: { title: string; question: string }) {
  const insights = useContext(InsightContext);
  if (!insights) return null;
  return <AiCardIcon label={title} onClick={() => insights.show(title, `${question} ${CARD_FORMAT}`)} />;
}

// The panel at the top of the Dashboard with the insight of the card whose icon was clicked last.
export function DashboardInsightPanel() {
  const insights = useContext(InsightContext);
  const panel = useRef<HTMLElement>(null);
  const run = insights?.shown?.run;
  useEffect(() => {
    if (run) panel.current?.scrollIntoView({ behavior: "smooth", block: "start" });
  }, [run]);
  const shown = insights?.shown;
  if (!insights || !shown) return null;
  return (
    <section ref={panel} className="scroll-mt-4 animate-fade-in overflow-hidden rounded-lg border border-accent/25 bg-white shadow-card ring-4 ring-accent/5">
      <header className="flex items-center justify-between gap-3 border-b border-neutral-100 bg-gradient-to-r from-tint-violet/60 to-white px-5 py-3">
        <h2 className="flex min-w-0 items-center gap-2 text-base font-semibold text-ink">
          <SparkIcon size={16} className="shrink-0 text-accent" /><span className="truncate">AI insight: {shown.title}</span>
        </h2>
        <button type="button" onClick={insights.close} aria-label="Close the AI insight" className="rounded-md p-1.5 text-ink-muted hover:bg-subtle hover:text-ink">
          <CloseIcon size={16} />
        </button>
      </header>
      <div className="px-5 py-4">
        <CardInsightBody key={shown.run} title={`${shown.title} insight`} question={shown.question} />
      </div>
    </section>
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

// A Dashboard card's insight: asked once, followed until done, then shown as the AI wrote it (plain text).
function CardInsightBody({ title, question }: { title: string; question: string }) {
  const { id, answer, working, error } = useAiAnswer(question, title);
  if (error) return <Alert title="No insight this time">{error}</Alert>;
  if (working) return <AiWorking steps={answer?.steps} />;
  if (answer?.status === "failed") return <Alert title="No insight this time">{answer.error ?? "The AI assistant could not answer. Try again in a moment."}</Alert>;
  return (
    <>
      <div className="max-w-none"><Markdown text={answer?.content ?? ""} /></div>
      <p className="mt-4 border-t border-neutral-100 pt-2 text-xs text-ink-muted">
        By the AI from {answer?.steps.length ?? 0} {answer?.steps.length === 1 ? "query" : "queries"} of your data.{" "}
        {id && <Link href={`/assistant?c=${id}`} className="font-medium text-accent hover:underline">Open in Ask AI</Link>} to ask a follow-up.
      </p>
    </>
  );
}
