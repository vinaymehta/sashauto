"use client";

import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import Link from "next/link";
import { api, ApiError } from "@/lib/api";
import type { AssistantConversation } from "@/lib/types";
import { useApi } from "../use-api";
import { useSession } from "../session";
import { ChevronDownIcon, CloseIcon, SparkIcon } from "../icons";
import { Alert, Spinner } from "../ui/feedback";
import { Markdown } from "./markdown";

type Conversation = { data: AssistantConversation };
const POLL_MS = 2000;
// Asked after every card question: a short plain-text answer, no tables (the manager's wish, 2026-12-07).
const CARD_FORMAT = "Stay on what this card shows: do not add other topics (for example past ship date values on an open value card). " +
  "Answer in plain text only, never a table: one or two sentences on what the card's figure is made of, then up to 6 short bullet " +
  "points with figures, then one line starting \"Needs action:\" on what needs action.";

// The Dashboard's AI insights, shown on the page itself (not in a side sheet): instead of an icon on every card, each
// card registers its question as a topic, and the "AI insights" section (DashboardInsightsSection) lists one button per
// topic. A button opens that insight in one full-width panel at the top of the Dashboard (DashboardInsightPanel),
// scrolled into view; another topic replaces it and × closes it. DashboardInsights holds the topics and which is shown,
// around the whole page body.
type ShownInsight = { title: string; question: string; run: number };
type InsightTopic = { id: string; title: string; question: string };
const InsightContext = createContext<{
  shown: ShownInsight | null; show: (title: string, question: string) => void; close: () => void;
  topics: InsightTopic[]; register: (topic: InsightTopic) => void; unregister: (id: string) => void;
} | null>(null);

export function DashboardInsights({ children }: { children: ReactNode }) {
  const [shown, setShown] = useState<ShownInsight | null>(null);
  const [topics, setTopics] = useState<InsightTopic[]>([]);
  const show = useCallback((title: string, question: string) => {
    setShown((current) => ({ title, question, run: (current?.run ?? 0) + 1 }));
  }, []);
  const close = useCallback(() => setShown(null), []);
  // Each card registers once on mount and updates in place when its question changes (so live figures stay current),
  // keeping the order the cards appear in. Removed on unmount.
  const register = useCallback((topic: InsightTopic) => {
    setTopics((list) => {
      const i = list.findIndex((t) => t.id === topic.id);
      if (i === -1) return [...list, topic];
      if (list[i].title === topic.title && list[i].question === topic.question) return list;
      const next = [...list];
      next[i] = topic;
      return next;
    });
  }, []);
  const unregister = useCallback((id: string) => setTopics((list) => list.filter((t) => t.id !== id)), []);
  const value = useMemo(() => ({ shown, show, close, topics, register, unregister }), [shown, show, close, topics, register, unregister]);
  return <InsightContext.Provider value={value}>{children}</InsightContext.Provider>;
}

// On a Dashboard card: no longer draws anything, it registers the card's question as a topic for the AI insights section.
export function AiCardInsight({ title, question }: { title: string; question: string }) {
  const insights = useContext(InsightContext);
  const register = insights?.register;
  const unregister = insights?.unregister;
  const assistant = useSession().user?.assistant;
  const fullQuestion = `${question} ${CARD_FORMAT}`;
  useEffect(() => {
    if (!assistant || !register) return;
    register({ id: title, title, question: fullQuestion });
  }, [assistant, register, title, fullQuestion]);
  useEffect(() => {
    if (!assistant || !unregister) return () => {};
    return () => unregister(title);
  }, [assistant, unregister, title]);
  return null;
}

// The collapsible "AI insights" section on the Dashboard: hidden by default (like the top-parts section), one button per
// registered card topic. A button runs that insight in the panel at the top of the page.
export function DashboardInsightsSection() {
  const insights = useContext(InsightContext);
  const assistant = useSession().user?.assistant;
  const [open, setOpen] = useState(false);
  const topics = insights?.topics ?? [];
  if (!insights || !assistant || topics.length === 0) return null;
  return (
    <section className="overflow-hidden rounded-lg border border-line bg-surface shadow-card">
      <button type="button" onClick={() => setOpen((v) => !v)} aria-expanded={open}
              className="flex w-full items-center justify-between gap-3 px-4 py-4 text-left transition-colors hover:bg-subtle/60 sm:px-6">
        <span className="flex min-w-0 items-center gap-3">
          <span aria-hidden className="flex h-8 w-8 shrink-0 items-center justify-center rounded-md bg-tint-violet text-accent"><SparkIcon size={16} /></span>
          <span className="min-w-0">
            <span className="block text-lg font-semibold text-ink">AI insights</span>
            <span className="block truncate text-sm text-ink-muted">Ask the AI to break down any Dashboard section — {topics.length} available</span>
          </span>
        </span>
        <ChevronDownIcon size={18} className={`shrink-0 text-ink-muted transition-transform ${open ? "rotate-180" : ""}`} />
      </button>
      {open && (
        <div className="animate-fade-in border-t border-line px-4 py-4 sm:px-6">
          {insights.shown ? (
            // One topic chosen: show only its answer (the grid is hidden until the answer is closed).
            <DashboardInsightPanel />
          ) : (
            <div className="grid gap-2 sm:grid-cols-2 lg:grid-cols-3">
              {topics.map((t) => (
                <button key={t.id} type="button" onClick={() => insights.show(t.title, t.question)}
                        className="flex items-center gap-2 rounded-lg border border-line bg-white px-3 py-2.5 text-left text-sm font-medium text-ink shadow-card transition-all hover:-translate-y-0.5 hover:border-accent/40 hover:text-accent">
                  <SparkIcon size={14} className="shrink-0 text-accent" />
                  <span className="min-w-0 flex-1 truncate">{t.title}</span>
                </button>
              ))}
            </div>
          )}
        </div>
      )}
    </section>
  );
}

// Shown inside the AI insights section once a topic is picked: the chosen topic's insight, with the button grid hidden
// behind it until "Back to all insights" (close) is clicked.
export function DashboardInsightPanel() {
  const insights = useContext(InsightContext);
  const panel = useRef<HTMLElement>(null);
  const run = insights?.shown?.run;
  useEffect(() => {
    if (run) panel.current?.scrollIntoView({ behavior: "smooth", block: "nearest" });
  }, [run]);
  const shown = insights?.shown;
  if (!insights || !shown) return null;
  return (
    <section ref={panel} className="relative scroll-mt-4 animate-fade-in overflow-hidden rounded-lg border border-accent/25 bg-white shadow-card ring-4 ring-accent/5">
      <button type="button" onClick={insights.close} aria-label="Back to all insights"
              className="absolute right-3 top-3 z-10 rounded-md p-1.5 text-ink-muted transition-colors hover:bg-subtle hover:text-ink">
        <CloseIcon size={16} />
      </button>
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
