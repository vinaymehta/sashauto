"use client";

import { useEffect, useState } from "react";

const STREAM_TICK_MS = 16;

function reducedMotion() {
  return typeof window !== "undefined" && !!window.matchMedia?.("(prefers-reduced-motion: reduce)").matches;
}

// Progressively reveals `summary` and `items` on the client when `enabled` is true (mount-keyed by content version).
// When `enabled` is false or reduced motion is preferred, the full text is shown immediately.
export function useStreamingText(
  summary: string | null | undefined,
  items: string[] | null | undefined,
  enabled: boolean,
) {
  const summaryText = summary ?? "";
  const itemTexts = items ?? [];
  const totalChars = summaryText.length + itemTexts.reduce((n, p) => n + p.length, 0);
  const immediate = !enabled || totalChars === 0 || reducedMotion();
  const [revealed, setRevealed] = useState(() => (immediate ? totalChars : 0));

  useEffect(() => {
    if (immediate) return;

    const step = Math.max(5, Math.ceil(totalChars / 45));
    const timer = setInterval(() => {
      setRevealed((current) => {
        const next = current + step;
        if (next >= totalChars) {
          clearInterval(timer);
          return totalChars;
        }
        return next;
      });
    }, STREAM_TICK_MS);

    return () => clearInterval(timer);
  }, [immediate, totalChars]);

  const effective = immediate ? totalChars : revealed;
  const shownSummary = summaryText.slice(0, Math.min(effective, summaryText.length));
  let remaining = Math.max(0, effective - summaryText.length);
  const shownItems: string[] = [];
  for (const item of itemTexts) {
    if (remaining <= 0) break;
    shownItems.push(item.slice(0, remaining));
    remaining -= item.length;
  }

  return {
    shownSummary,
    shownItems,
    streaming: !immediate && effective < totalChars,
  };
}
