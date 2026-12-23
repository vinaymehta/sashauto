"use client";

import { useEffect, useRef, useState, useSyncExternalStore } from "react";
import { createPortal } from "react-dom";
import { api, ApiError } from "@/lib/api";
import { formatCount } from "@/lib/format";
import type { Rfq } from "@/lib/types";
import { ChevronDownIcon, PlusIcon, TableIcon, TrashIcon } from "@/components/icons";
import { useToast } from "@/components/toast";
import { useDismiss } from "@/components/use-dismiss";
import { Button } from "@/components/ui/button";
import { Alert } from "@/components/ui/feedback";
import { Sheet } from "@/components/ui/sheet";

// A Part Category of the RFQ tracker (point 8 of the client feedback): the fixed list an RFQ's category is picked from
// (Api::RfqCategoriesController). `keywords`: the words of a description that pick it automatically; `used`: RFQs with it.
export type RfqCategory = { id: number; name: string; keywords: string[]; used: number };

type SaveRfq = (rfq: Rfq, body: object, done: string) => void;

// The list, loaded once for every picker on the page (a table row each) and loaded again after a change.
type Store = { data: RfqCategory[] | null; error: string | null };
let store: Store = { data: null, error: null };
let pending: Promise<void> | null = null;
const listeners = new Set<() => void>();
const subscribe = (fn: () => void) => { listeners.add(fn); return () => { listeners.delete(fn); }; };
const snapshot = () => store;

export function refreshRfqCategories(): Promise<void> {
  pending ??= api.get<{ data: RfqCategory[] }>("/api/rfq_categories")
    .then((res) => { store = { data: res.data, error: null }; })
    .catch((err: unknown) => { store = { ...store, error: err instanceof ApiError ? err.message : "Could not load the categories." }; })
    .finally(() => { pending = null; listeners.forEach((fn) => fn()); });
  return pending;
}

export function useRfqCategories(): Store {
  const state = useSyncExternalStore(subscribe, snapshot, snapshot);
  useEffect(() => { if (!state.data && !state.error) void refreshRfqCategories(); }, [state.data, state.error]);
  return state;
}

const ADD = "__add_category__";

// The Part category of one RFQ: a dropdown of the fixed list with "Add a new category…" at the end. The name shows in
// full (it wraps in a narrow column); the native dropdown lies over it, so it opens with a click or the keyboard. A
// saved value not in the list (before the clean-up) shows as such until one of the list is picked.
export function PartCategoryPicker({ rfq, onSave }: { rfq: Rfq; onSave: SaveRfq }) {
  const { data } = useRfqCategories();
  const [adding, setAdding] = useState(false);
  const current = rfq.part_category ?? "";
  const known = !current || !data || data.some((c) => c.name === current);
  const pick = (name: string) => {
    if (name === current) return;
    onSave(rfq, { part_category: name }, name ? `RFQ ${rfq.rfq_number}: part category ${name}.` : `RFQ ${rfq.rfq_number}: part category cleared.`);
  };
  return (
    <div className="relative">
      <div className={`flex min-h-8 items-center gap-1.5 rounded-md border px-2 py-1 text-sm focus-within:border-neutral-400 focus-within:bg-white hover:border-neutral-300 ${
        known ? "border-transparent" : "border-dashed border-neutral-400"}`}>
        <span className={`min-w-0 flex-1 break-words ${current ? "text-ink" : "text-ink-faint"}`}>
          {current || "Pick a category"}
          {!known && <span className="block text-xs text-dec">Not in the list: pick one</span>}
        </span>
        <ChevronDownIcon size={14} className="shrink-0 text-ink-muted" />
      </div>
      <select value={current} onChange={(e) => (e.target.value === ADD ? setAdding(true) : pick(e.target.value))}
              aria-label={`Part category of RFQ ${rfq.rfq_number}`} title={current || "Pick a category"}
              className="absolute inset-0 h-full w-full cursor-pointer opacity-0">
        <option value="">— No category —</option>
        {!known && <option value={current}>{current} (not in the list)</option>}
        {(data ?? []).map((c) => <option key={c.id} value={c.name}>{c.name}</option>)}
        <option value={ADD}>+ Add a new category…</option>
      </select>
      {adding && <AddCategoryDialog onCancel={() => setAdding(false)} onAdded={(name) => { setAdding(false); pick(name); }} />}
    </div>
  );
}

// "Add a new category…": a name for the list, then picked for the RFQ. A name already in the list (any case) is that one.
function AddCategoryDialog({ onCancel, onAdded }: { onCancel: () => void; onAdded: (name: string) => void }) {
  const { data } = useRfqCategories();
  const box = useRef<HTMLDivElement>(null);
  const [name, setName] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  useDismiss(box, !busy, onCancel);

  async function add() {
    const wanted = name.trim().replace(/\s+/g, " ");
    if (!wanted) return;
    const same = data?.find((c) => c.name.toLowerCase() === wanted.toLowerCase());
    if (same) return onAdded(same.name);
    setBusy(true);
    setError(null);
    try {
      const res = await api.post<{ data: RfqCategory }>("/api/rfq_categories", { name: wanted });
      await refreshRfqCategories();
      onAdded(res.data.name);
    } catch (err) {
      setError(err instanceof ApiError ? err.message : "Could not add the category.");
      setBusy(false);
    }
  }

  return createPortal(
    <div data-floating className="fixed inset-0 z-[70] flex animate-fade-in items-center justify-center bg-neutral-950/30 p-4 backdrop-blur-sm">
      <div ref={box} role="dialog" aria-modal="true" aria-labelledby="add-category-title" className="w-full max-w-md rounded-lg border border-line bg-white p-6 shadow-2xl">
        <h2 id="add-category-title" className="text-lg font-semibold text-ink">Add a new category</h2>
        <p className="mt-1 text-sm text-ink-muted">A short name for a kind of part, e.g. Seals &amp; Gaskets. It joins the list for every RFQ. No Deere name, programme or part number: it goes into the procurement email subject.</p>
        <input autoFocus value={name} onChange={(e) => setName(e.target.value)} maxLength={60} placeholder="e.g. Seals & Gaskets" aria-label="New category"
               onKeyDown={(e) => { if (e.key === "Enter") void add(); }}
               className="mt-4 h-9 w-full rounded-md border border-neutral-300 bg-white px-2.5 text-sm" />
        {error && <p className="mt-2 text-sm font-medium text-dec">{error}</p>}
        <div className="mt-6 flex justify-end gap-2">
          <Button variant="ghost" onClick={onCancel} disabled={busy}>Cancel</Button>
          <Button variant="primary" onClick={add} disabled={busy || !name.trim()}>{busy ? "Adding…" : "Add and pick"}</Button>
        </div>
      </div>
    </div>,
    document.body,
  );
}

// Part categories (RFQs page → Actions, next to Commodity letters): the fixed list. Rename one (every RFQ with it is
// renamed too), change the words that pick it from the descriptions, add one, remove one no RFQ has.
export function PartCategoriesSheet({ onClose, onChanged }: { onClose: () => void; onChanged?: () => void }) {
  const notify = useToast();
  const { data, error } = useRfqCategories();
  const [form, setForm] = useState({ name: "", keywords: "" });
  const [busy, setBusy] = useState(false);
  const [formError, setFormError] = useState<string | null>(null);

  async function run(action: () => Promise<unknown>, done: string, failed: string) {
    try {
      await action();
      notify(done);
      await refreshRfqCategories();
      onChanged?.();
      return true;
    } catch (err) {
      notify(err instanceof ApiError ? err.message : failed, "error");
      return false;
    }
  }
  async function add() {
    setBusy(true);
    setFormError(null);
    try {
      await api.post("/api/rfq_categories", { name: form.name, keywords: form.keywords });
      notify(`${form.name.trim()} added to the list.`);
      setForm({ name: "", keywords: "" });
      await refreshRfqCategories();
    } catch (err) {
      setFormError(err instanceof ApiError ? err.message : "Could not add the category.");
    } finally {
      setBusy(false);
    }
  }
  const change = (c: RfqCategory, body: object, done: string) => run(() => api.patch(`/api/rfq_categories/${c.id}`, body), done, "Could not save.");
  const remove = (c: RfqCategory) => run(() => api.delete(`/api/rfq_categories/${c.id}`), `${c.name} removed from the list.`, "Could not remove it.");

  const input = "h-9 w-full rounded-md border border-neutral-300 bg-white px-2.5 text-sm";
  return (
    <Sheet open wide onClose={onClose} title="Part categories" icon={<TableIcon size={18} />}
           description="The list an RFQ's Part category is picked from. Its words pick it from the descriptions when an RFQ is prepared; an RFQ nothing fits stays blank for you to pick.">
      {error && <Alert title="Could not load the categories">{error}</Alert>}
      <div className="overflow-hidden rounded-lg border border-line">
        <table className="w-full text-sm">
          <thead><tr className="border-b border-line bg-subtle text-left text-xs font-semibold uppercase tracking-wider text-ink-muted">
            <th className="px-3 py-2">Category</th>
            <th className="px-3 py-2">Words in the description</th>
            <th className="w-24 px-3 py-2 text-right">RFQs</th>
            <th className="w-12 px-3 py-2" />
          </tr></thead>
          <tbody className="divide-y divide-line">
            {(data ?? []).map((c) => (
              <tr key={c.id}>
                <td className="px-3 py-2"><input key={c.name} defaultValue={c.name} maxLength={60} aria-label={`Name of ${c.name}`} className={input}
                       onBlur={(e) => { const v = e.target.value.trim(); if (v && v !== c.name) void change(c, { name: v }, c.used ? `${c.name} renamed to ${v} on ${formatCount(c.used)} RFQ${c.used === 1 ? "" : "s"}.` : `${c.name} renamed to ${v}.`); }} /></td>
                <td className="px-3 py-2"><input key={c.keywords.join(",")} defaultValue={c.keywords.join(", ")} aria-label={`Words for ${c.name}`} className={input}
                       onBlur={(e) => { if (e.target.value.trim() !== c.keywords.join(", ")) void change(c, { keywords: e.target.value }, `${c.name}: words saved.`); }} /></td>
                <td className="tabular px-3 py-2 text-right text-ink-muted">{formatCount(c.used)}</td>
                <td className="px-3 py-2 text-right">
                  {c.used === 0 && (
                    <button type="button" onClick={() => void remove(c)} aria-label={`Remove ${c.name}`} title="Remove (no RFQ has it)"
                            className="rounded-md p-1.5 text-ink-muted hover:bg-dec-bg hover:text-dec"><TrashIcon size={15} /></button>
                  )}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <section className="mt-5 space-y-3 rounded-lg border border-line p-4">
        <h3 className="text-sm font-semibold text-ink">Add a category</h3>
        {formError && <Alert>{formError}</Alert>}
        <div className="grid gap-3 sm:grid-cols-[1fr_1.5fr]">
          <label className="space-y-1 text-sm"><span className="block font-medium">Category</span>
            <input value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} maxLength={60} placeholder="e.g. Seals & Gaskets" className={input} /></label>
          <label className="space-y-1 text-sm"><span className="block font-medium">Words in the description <span className="font-normal text-ink-muted">(comma between, optional)</span></span>
            <input value={form.keywords} onChange={(e) => setForm({ ...form, keywords: e.target.value })} placeholder="e.g. SEAL, GASKET, O-RING" className={input} /></label>
        </div>
        <p className="text-xs text-ink-muted">A short name for a kind of part. No Deere name, programme or part number: it goes into the procurement email subject.</p>
        <div className="flex justify-end"><Button variant="primary" onClick={add} disabled={busy || !form.name.trim()}><PlusIcon size={15} />{busy ? "Adding…" : "Add category"}</Button></div>
      </section>
    </Sheet>
  );
}
