"use client";

import { useEffect } from "react";

// The app's name in the browser tab, as in the root layout's title ("%s · SASH").
const APP = "SASH";

// Titles of the pages open right now, oldest first: the newest one is shown (two headers on screen at once never
// fight over the tab).
const titles: { title: string }[] = [];
let observer: MutationObserver | null = null;

function apply() {
  const top = titles.at(-1);
  const full = top ? `${top.title} · ${APP}` : APP;
  if (document.title !== full) document.title = full;
}

// The browser tab's title, "<title> · SASH", while the page is open: the pages are client components, which cannot
// export Next's `metadata`, so the root layout alone would give every tab "SASH". Next writes its own <title> back on
// some navigations: the page's title is put back when that happens. Left, the tab goes back to "SASH".
export function usePageTitle(title: string | null | undefined) {
  useEffect(() => {
    if (!title) return;
    const entry = { title };
    titles.push(entry);
    if (!observer) {
      observer = new MutationObserver(apply);
      observer.observe(document.head, { childList: true, subtree: true, characterData: true });
    }
    apply();
    return () => {
      titles.splice(titles.indexOf(entry), 1);
      if (titles.length === 0) {
        observer?.disconnect();
        observer = null;
      }
      apply();
    };
  }, [title]);
}

// The same for a server-renderable component (PageHeader): renders nothing.
export function PageTitle({ title }: { title: string }) {
  usePageTitle(title);
  return null;
}
