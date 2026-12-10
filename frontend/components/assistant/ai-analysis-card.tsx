"use client";

import { useEffect, useState, type ReactNode } from "react";
import { api, ApiError } from "@/lib/api";
import { formatDateTime, formatRelative } from "@/lib/format";
import type { DashboardAiCard, DashboardAiCardKey, DashboardAiSummaryResponse } from "@/lib/types";
import {
  BoxIcon,
  CalendarIcon,
  CheckIcon,
  ChevronDownIcon,
  RefreshIcon,
  SparkIcon,
  TruckIcon,
} from "../icons";
import { useSession } from "../session";
import { useApi } from "../use-api";
import { Button } from "../ui/button";
import { Alert, Spinner } from "../ui/feedback";
import { Skeleton } from "../ui/skeleton";
import { useStreamingText } from "./use-streaming-text";

const POLL_MS = 2000;

const CARD_META: Record<DashboardAiCardKey, { label: string; icon: ReactNode; chip: string }> = {
  summary: { label: "Overview", icon: <SparkIcon size={13} />, chip: "bg-tint-violet text-tint-violet-ink" },
  orders: { label: "Orders & dispatch", icon: <TruckIcon size={13} />, chip: "bg-tint-aqua text-tint-aqua-ink" },
  ageing: { label: "Ageing & overdue", icon: <CalendarIcon size={13} />, chip: "bg-age-red text-age-red-ink" },
  vendors: { label: "Vendors & supply", icon: <BoxIcon size={13} />, chip: "bg-tint-amber text-tint-amber-ink" },
  recommended: { label: "Recommended actions", icon: <CheckIcon size={13} />, chip: "bg-inc-bg text-inc" },
};

const CARD_KEYS: DashboardAiCardKey[] = ["summary", "orders", "ageing", "vendors", "recommended"];

function detailItemsOf(card: DashboardAiCard): string[] {
  const details = card.points?.details ?? [];
  if (details.length > 0) return details;
  const actions = card.points?.actions ?? [];
  if (actions.length > 0) return actions;
  return [...(card.points?.strengths ?? []), ...(card.points?.improvements ?? [])];
}

// The open tab's panel inside the AI analysis box: when it was made, Re-analyse for this tab, and the streamed answer.
export function AiAnalysisCard({
  card,
  onReanalyse,
  busy = false,
}: {
  card: DashboardAiCard;
  onReanalyse: (cardKey: DashboardAiCardKey) => void;
  busy?: boolean;
}) {
  const running = busy || card.status === "running";
  const meta = CARD_META[card.card];
  const items = detailItemsOf(card);
  const subtitle = running
    ? "Analysing…"
    : card.generated_at
      ? `Updated ${formatRelative(card.generated_at)}`
      : "Not generated yet";

  return (
    <div role="tabpanel" id={`ai-tab-${card.card}`} aria-labelledby={`ai-tab-button-${card.card}`} className="animate-fade-in space-y-3">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <p className="text-xs text-ink-muted" title={card.generated_at ? formatDateTime(card.generated_at) : undefined}>{subtitle}</p>
        <Button size="sm" variant="secondary" disabled={running} onClick={() => onReanalyse(card.card)} className="h-7 px-2.5 text-xs">
          <RefreshIcon size={12} className={running ? "animate-spin text-accent" : "text-ink-muted"} />
          {running ? "Analysing…" : "Re-analyse"}
        </Button>
      </div>
      {running ? (
        <div className="space-y-3 py-1">
          <p className="flex items-center gap-2 text-sm text-ink-muted">
            <Spinner className="h-4 w-4" />
            Analysing {meta.label.toLowerCase()}…
          </p>
          <Skeleton className="h-4 w-5/6" />
          <Skeleton className="h-4 w-2/3" />
        </div>
      ) : card.status === "failed" ? (
        <Alert tone="error" title="Analysis could not be generated">
          {card.error ?? "Please try Re-analyse in a moment."}
        </Alert>
      ) : card.status === "pending" ? (
        <div className="flex flex-wrap items-center justify-between gap-3 rounded-lg border border-dashed border-line bg-subtle/40 px-4 py-3.5">
          <p className="text-sm text-ink-muted">
            No saved analysis for <span className="font-medium text-ink">{meta.label}</span> yet. Click{" "}
            <span className="font-medium text-ink">Generate now</span>, or wait for the daily 08:30 IST update.
          </p>
          <Button size="sm" variant="primary" onClick={() => onReanalyse(card.card)}>
            <SparkIcon size={13} />
            Generate now
          </Button>
        </div>
      ) : (
        <StreamingAnalysisBody
          key={`${card.card}-${card.generated_at ?? "done"}`}
          summary={card.summary}
          items={items}
          heading={card.card === "recommended" ? "Recommended actions" : "Details"}
        />
      )}
    </div>
  );
}

function StreamingAnalysisBody({
  summary,
  items,
  heading,
}: {
  summary: string | null;
  items: string[];
  heading: string;
}) {
  const { shownSummary, shownItems, streaming } = useStreamingText(summary, items, true);
  return (
    <div className="space-y-4">
      {shownSummary && <p className="text-sm leading-6 text-ink">{shownSummary}</p>}
      {shownItems.length > 0 && (
        <div className="rounded-lg border border-neutral-200/80 bg-subtle/45 p-4">
          <h4 className="text-xs font-semibold uppercase tracking-wider text-ink-muted">{heading}</h4>
          <ul className="mt-2.5 space-y-2 text-sm leading-6 text-ink">
            {shownItems.map((item, i) => (
              <li key={i} className="flex items-start gap-2.5">
                <span aria-hidden className="mt-2.5 h-1.5 w-1.5 shrink-0 rounded-full bg-accent" />
                <span>{item}</span>
              </li>
            ))}
          </ul>
        </div>
      )}
      {streaming && (
        <p className="flex items-center gap-2 text-xs text-ink-muted">
          <Spinner className="h-3.5 w-3.5" />
          Writing…
        </p>
      )}
    </div>
  );
}

// The Dashboard's AI analysis box: open by default (the header button collapses it), with the 5 saved summaries as tabs;
// the open tab's answer streams in below the tab bar.
export function DashboardAiAnalysisSection() {
  const assistant = !!useSession().user?.assistant;
  const { data, error, loading, reload } = useApi<DashboardAiSummaryResponse>(assistant ? "/api/stats/ai_summary" : null);
  const [open, setOpen] = useState(true);
  const [selected, setSelected] = useState<DashboardAiCardKey>("summary");
  const [triggering, setTriggering] = useState<DashboardAiCardKey | "all" | null>(null);
  const [actionError, setActionError] = useState<string | null>(null);

  const cardsByKey = new Map((data?.cards ?? []).map((c) => [c.card, c]));
  const cards: DashboardAiCard[] = CARD_KEYS.map(
    (key) =>
      cardsByKey.get(key) ?? {
        card: key,
        title: CARD_META[key].label,
        status: "pending",
        summary: null,
        points: {},
        error: null,
        generated_at: null,
      },
  );

  const anyRunning = cards.some((c) => c.status === "running");

  useEffect(() => {
    if (!assistant || !anyRunning) return;
    const timer = setInterval(reload, POLL_MS);
    return () => clearInterval(timer);
  }, [assistant, anyRunning, reload]);

  if (!assistant) return null;

  async function reanalyse(cardKey?: DashboardAiCardKey) {
    setActionError(null);
    setTriggering(cardKey ?? "all");
    if (cardKey) setSelected(cardKey);
    try {
      await api.post("/api/stats/ai_summary", cardKey ? { card: cardKey } : {});
      reload();
    } catch (err) {
      setActionError(err instanceof ApiError ? err.message : "Could not start AI analysis.");
    } finally {
      setTriggering(null);
    }
  }

  const activeCard = cards.find((c) => c.card === selected) ?? cards[0];
  const allBusy = triggering === "all" || anyRunning;
  const headerStatus = anyRunning
    ? "Updating summaries…"
    : data?.generated_at
      ? `Updated ${formatRelative(data.generated_at)}`
      : "Daily update at 08:30 IST";

  return (
    <section className="overflow-hidden rounded-lg border border-line bg-surface shadow-card">
      <header className={`flex flex-wrap items-center justify-between gap-2 px-4 py-2.5 sm:px-5 ${open ? "border-b border-neutral-100" : ""}`}>
        <div className="flex min-w-0 items-center gap-2">
          <span aria-hidden className="flex h-6 w-6 shrink-0 items-center justify-center rounded-md bg-tint-violet text-accent">
            <SparkIcon size={13} />
          </span>
          <h2 className="text-sm font-semibold text-ink">AI analysis</h2>
          <span className="truncate text-xs text-ink-muted" title={data?.generated_at ? formatDateTime(data.generated_at) : undefined}>
            · {headerStatus}
          </span>
        </div>
        <div className="flex shrink-0 items-center gap-2">
          {open && (
            <Button size="sm" variant="secondary" disabled={allBusy} onClick={() => void reanalyse()} className="h-7 px-2.5 text-xs">
              <RefreshIcon size={12} className={allBusy ? "animate-spin text-accent" : "text-ink-muted"} />
              {allBusy ? "Analysing…" : "Re-analyse all"}
            </Button>
          )}
          <button
            type="button"
            onClick={() => setOpen((v) => !v)}
            aria-expanded={open}
            aria-label={open ? "Collapse AI analysis" : "Expand AI analysis"}
            title={open ? "Collapse" : "Expand"}
            className="inline-flex h-7 w-7 items-center justify-center rounded-md text-ink-muted transition-colors hover:bg-subtle hover:text-ink"
          >
            <ChevronDownIcon size={15} className={`transition-transform ${open ? "rotate-180" : ""}`} />
          </button>
        </div>
      </header>

      {open && (
        <div className="space-y-3 px-4 pb-4 pt-2 sm:px-5">
          {actionError && <Alert title="Could not start analysis">{actionError}</Alert>}
          {error && <Alert title="Could not load AI analysis">{error.message}</Alert>}

          <div role="tablist" aria-label="AI analysis" className="flex flex-wrap gap-1 border-b border-line">
            {cards.map((card) => {
              const meta = CARD_META[card.card];
              const active = card.card === activeCard.card;
              const isRunning = triggering === "all" || triggering === card.card || card.status === "running";
              return (
                <button
                  key={card.card}
                  id={`ai-tab-button-${card.card}`}
                  type="button"
                  role="tab"
                  aria-selected={active}
                  aria-controls={`ai-tab-${card.card}`}
                  onClick={() => setSelected(card.card)}
                  className={`-mb-px flex shrink-0 items-center gap-2 border-b-2 px-3 py-2 text-xs font-semibold transition-colors focus:outline-none focus-visible:ring-2 focus-visible:ring-accent/40 ${
                    active ? "border-accent text-ink" : "border-transparent text-ink-muted hover:text-ink"
                  }`}
                >
                  <span aria-hidden className={`flex h-5 w-5 items-center justify-center rounded ${meta.chip}`}>{meta.icon}</span>
                  {meta.label}
                  {isRunning ? <Spinner className="h-3 w-3" />
                    : card.status === "failed" ? <span aria-label="Failed" className="h-1.5 w-1.5 rounded-full bg-age-red-ink" /> : null}
                </button>
              );
            })}
          </div>

          {loading && !data ? (
            <div className="space-y-2 py-1">
              <Skeleton className="h-4 w-5/6" />
              <Skeleton className="h-4 w-2/3" />
            </div>
          ) : (
            <AiAnalysisCard
              key={`${activeCard.card}-${activeCard.generated_at ?? activeCard.status}`}
              card={activeCard}
              busy={triggering === "all" || triggering === activeCard.card}
              onReanalyse={(key) => void reanalyse(key)}
            />
          )}
        </div>
      )}
    </section>
  );
}
