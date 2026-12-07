"use client";

import { useState } from "react";
import Link from "next/link";
import { SparkIcon } from "../icons";
import { AiWorking, useAiAnswer } from "../assistant/insights-button";
import { Markdown } from "../assistant/markdown";
import { useSession } from "../session";
import { Button } from "../ui/button";
import { Alert, Spinner } from "../ui/feedback";

const question = (part: string) =>
  `Give a short summary (2 or 3 sentences) of where part ${part} stands across all businesses (dtp and gmbh), then short bullet ` +
  "points with figures: its orders (total and open) and their quantity by business and by status, the quantity still to dispatch, " +
  "dispatched, in transit and delivered to Deere, open orders past their ship date, vendor POs placed with the quantity still to " +
  "receive, MOQ alerts, and recent price changes. Leave out any point with nothing to report. Plain text only, never a table. " +
  "End with one line starting \"Needs action:\" on what needs action.";

// Products → a part → Insights (at the top of the panel): the AI writes a short summary of the part across DTP and GMBH
// and points with figures (orders, dispatches, deliveries, vendor POs, MOQ alerts, price changes), as text. It runs
// automatically when the part panel opens and the answer streams in; Refresh runs it again. Same rules and cost as Ask
// AI (about two model calls); only for users with Ask AI access.
export function PartInsights({ partNumber }: { partNumber: string }) {
  const allowed = !!useSession().user?.assistant;
  const [run, setRun] = useState(0);
  if (!allowed) return null;
  return (
    <section className="overflow-hidden rounded-lg border border-line bg-white shadow-card">
      <header className="flex min-h-12 flex-wrap items-center justify-between gap-2 border-b border-neutral-100 px-5 py-2">
        <h3 className="flex items-center gap-1.5 text-xs font-semibold uppercase tracking-wider text-ink-muted"><SparkIcon size={13} className="text-accent" />Insights</h3>
        <Button size="sm" variant="secondary" onClick={() => setRun((n) => n + 1)}><SparkIcon size={14} className="text-accent" />Refresh</Button>
      </header>
      <div className="px-5 py-4">
        <InsightsText key={`${partNumber}-${run}`} partNumber={partNumber} />
      </div>
    </section>
  );
}

function InsightsText({ partNumber }: { partNumber: string }) {
  const { id, answer, working, error } = useAiAnswer(question(partNumber), `${partNumber} insights`);
  if (error) return <Alert title="No insights this time">{error}</Alert>;
  if (answer?.status === "failed") return <Alert title="No insights this time">{answer.error ?? "The AI assistant could not answer. Try again in a moment."}</Alert>;
  const content = answer?.content ?? "";
  // Stream in: show the running steps until the first text arrives, then the text as it fills, with a "writing" cue.
  if (working && !content) return <AiWorking steps={answer?.steps} />;
  return (
    <div className="rounded-lg border border-line bg-white p-4">
      <Markdown text={content} />
      {working ? (
        <p className="mt-3 flex items-center gap-2 text-xs text-ink-muted"><Spinner className="h-3.5 w-3.5" />Writing…</p>
      ) : (
        <p className="mt-3 border-t border-neutral-100 pt-2 text-xs text-ink-muted">
          By the AI from {answer?.steps.length ?? 0} {answer?.steps.length === 1 ? "query" : "queries"} of your data.{" "}
          {id && <Link href={`/assistant?c=${id}`} className="font-medium text-accent hover:underline">Open in Ask AI</Link>} to ask a follow-up.
        </p>
      )}
    </div>
  );
}
