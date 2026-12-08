"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { api, ApiError } from "@/lib/api";
import { formatDateTime, formatRelative } from "@/lib/format";
import type { PartAiInsightResponse } from "@/lib/types";
import { useStreamingText } from "../assistant/use-streaming-text";
import { RefreshIcon, SparkIcon } from "../icons";
import { useSession } from "../session";
import { Button } from "../ui/button";
import { Alert, Spinner } from "../ui/feedback";

const POLL_MS = 1500;

// Products → a part → Insights (at the top of the panel): reads the cached one-call summary (GET /api/products/:id/insight)
// instantly when fresh; if missing/stale (or when Refresh is clicked), generates in the background and streams the answer
// into view progressively. Only for users with Ask AI access.
export function PartInsights({ productId, partNumber }: { productId: number; partNumber: string }) {
  const allowed = !!useSession().user?.assistant;
  if (!allowed) return null;
  return <PartInsightsBody key={productId} productId={productId} partNumber={partNumber} />;
}

function PartInsightsBody({ productId, partNumber }: { productId: number; partNumber: string }) {
  const [data, setData] = useState<PartAiInsightResponse | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const [refreshing, setRefreshing] = useState(false);
  const [stream, setStream] = useState(false);
  const streamPending = useRef(false);

  const load = useCallback(async () => {
    try {
      const res = await api.get<PartAiInsightResponse>(`/api/products/${productId}/insight`);
      setData(res);
      setError(null);
      if (res.status === "running" || res.status === "pending") {
        streamPending.current = true;
        setStream(true);
      } else if (res.status === "done") {
        setStream(streamPending.current);
        streamPending.current = false;
      } else {
        streamPending.current = false;
        setStream(false);
      }
    } catch (err) {
      setError(err instanceof ApiError ? err.message : "Could not load part insights.");
    } finally {
      setLoading(false);
    }
  }, [productId]);

  useEffect(() => {
    let active = true;
    api.get<PartAiInsightResponse>(`/api/products/${productId}/insight`)
      .then((res) => {
        if (!active) return;
        setData(res);
        setError(null);
        if (res.status === "running" || res.status === "pending") {
          streamPending.current = true;
          setStream(true);
        }
      })
      .catch((err: unknown) => {
        if (!active) return;
        setError(err instanceof ApiError ? err.message : "Could not load part insights.");
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [productId]);

  const working = data?.status === "running" || data?.status === "pending";

  useEffect(() => {
    if (!working) return;
    const timer = setInterval(() => void load(), POLL_MS);
    return () => clearInterval(timer);
  }, [working, load]);

  async function refresh() {
    setRefreshing(true);
    setError(null);
    streamPending.current = true;
    setStream(true);
    try {
      const res = await api.post<PartAiInsightResponse>(`/api/products/${productId}/insight`);
      setData(res);
    } catch (err) {
      streamPending.current = false;
      setStream(false);
      setError(err instanceof ApiError ? err.message : "Could not refresh part insights.");
    } finally {
      setRefreshing(false);
    }
  }

  return (
    <section className="overflow-hidden rounded-lg border border-line bg-white shadow-card">
      <header className="flex min-h-12 flex-wrap items-center justify-between gap-2 border-b border-neutral-100 px-5 py-2">
        <div className="flex min-w-0 items-center gap-2">
          <h3 className="flex items-center gap-1.5 text-xs font-semibold uppercase tracking-wider text-ink-muted">
            <SparkIcon size={13} className="text-accent" />
            Insights
          </h3>
          {data?.status === "done" && data.generated_at && (
            <span className="text-xs text-ink-faint" title={formatDateTime(data.generated_at)}>
              · Updated {formatRelative(data.generated_at)}
            </span>
          )}
        </div>
        <Button size="sm" variant="secondary" disabled={loading || working || refreshing} onClick={() => void refresh()}>
          <RefreshIcon size={13} className={working || refreshing ? "animate-spin text-accent" : "text-ink-muted"} />
          {working || refreshing ? "Refreshing…" : "Refresh"}
        </Button>
      </header>
      <div className="px-5 py-4">
        {error ? (
          <Alert title="No insights this time">{error}</Alert>
        ) : loading || working ? (
          <div className="flex items-center gap-2 text-sm text-ink-muted">
            <Spinner className="h-4 w-4" />
            Generating insights for {partNumber}…
          </div>
        ) : data?.status === "failed" ? (
          <Alert title="No insights this time">{data.error ?? "The AI assistant could not generate insights. Try Refresh in a moment."}</Alert>
        ) : data ? (
          <StreamingPartBody
            key={`${data.generated_at ?? "done"}-${stream}`}
            summary={data.summary}
            points={data.points}
            stream={stream}
          />
        ) : null}
      </div>
    </section>
  );
}

function StreamingPartBody({
  summary,
  points,
  stream,
}: {
  summary: string | null;
  points: string[];
  stream: boolean;
}) {
  const { shownSummary, shownItems, streaming } = useStreamingText(summary, points, stream);
  return (
    <div>
      {shownSummary && <p className="text-[15px] leading-7 text-ink">{shownSummary}</p>}
      {shownItems.length > 0 && (
        <ul className="mt-2.5 list-disc space-y-1 pl-5 text-[14px] leading-6 text-ink">
          {shownItems.map((pt, i) => (
            <li key={i}>{pt}</li>
          ))}
        </ul>
      )}
      {streaming && (
        <p className="mt-3 flex items-center gap-2 text-xs text-ink-muted">
          <Spinner className="h-3.5 w-3.5" />
          Writing…
        </p>
      )}
    </div>
  );
}
