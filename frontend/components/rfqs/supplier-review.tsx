"use client";

import { useEffect, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type ReactNode } from "react";
import { createPortal } from "react-dom";
import { api, ApiError } from "@/lib/api";
import { formatBytes, formatCount, formatQty } from "@/lib/format";
import { AlertTriangleIcon, CloseIcon, EyeIcon, FileIcon, MailIcon, PencilIcon, RefreshIcon, SendIcon } from "@/components/icons";
import { useToast } from "@/components/toast";
import { Button } from "@/components/ui/button";
import { ConfirmDialog } from "@/components/ui/confirm-dialog";
import { Input, Textarea } from "@/components/ui/field";
import { PdfViewer } from "@/components/ui/pdf-viewer";

export type SupplierPick = { vendor_id: number; line_ids: number[] };
type EmailFile = { drawing_id: number; name: string; size: number | null; attached: boolean };
// eau: the EAU in the email (the one typed, else the part's own: default_eau); eau_error: what was typed when it is no number.
type EmailPart = {
  line_id: number; quote_number: string; sash_pn: string | null; category: string | null;
  eau: string | null; default_eau: string | null; eau_edited: boolean; eau_error: string | null; files: EmailFile[];
};
export type SupplierEmail = {
  vendor_id: number; vendor_name: string; from: string; to: string[]; cc: string[]; reply_to: string[];
  subject: string; intro: string; closing: string; defaults: { subject: string; intro: string; closing: string; to: string[]; reply_to: string };
  subject_edited: boolean; text_edited: boolean; to_edited: boolean; reply_to_edited: boolean; html: string; text: string; parts: EmailPart[];
  // The first email to this supplier: its default text carries the SASH company introduction.
  first_mail: boolean;
};
export type SupplierReviewData = { problems: string[]; batches: SupplierEmail[] };
// The user's changes to one supplier's email (only what was changed is sent; the server checks it again).
// eau: { line id => the EAU typed } (a part left out sends its own EAU).
type Choice = { subject?: string; intro?: string; closing?: string; to?: string[]; replyTo?: string; cc: string[]; removed: number[]; eau?: Record<number, string> };

const EMAIL = /^[^\s@,;<>]+@[^\s@,;<>]+\.[^\s@,;<>]+$/;
// An EAU typed: a positive number (thousands commas allowed), as the server takes it; blank sends the part's own.
const eauOk = (typed: string) => {
  const text = typed.replace(/[\s,_]/g, "");
  return text === "" || (/^\d+(\.\d+)?$/.test(text) && Number(text) > 0 && Number(text) < 1e12);
};
const noChoice: Choice = { cc: [], removed: [] };

// The picks with the user's changes, as the preview and send endpoints take them.
function withChoices(picks: SupplierPick[], choices: Record<number, Choice>) {
  return picks.map((p) => {
    const c = choices[p.vendor_id];
    if (!c) return p;
    return {
      ...p, cc: c.cc, removed_drawing_ids: c.removed,
      ...(c.subject !== undefined && { subject: c.subject }),
      ...(c.intro !== undefined && { intro: c.intro }),
      ...(c.closing !== undefined && { closing: c.closing }),
      ...(c.to !== undefined && { to: c.to }),
      ...(c.replyTo !== undefined && { reply_to: c.replyTo }),
      ...(c.eau && Object.keys(c.eau).length > 0 && { eau: c.eau }),
    };
  });
}

// "Review and send" (client feedback 24 Dec 2026, point 4): every supplier email exactly as it goes, rendered by the
// server (POST …/suppliers/preview: nothing sent), the suppliers on the left and the email on the right: From, To, CC,
// Reply-to, subject, the email itself and its attachments (each drawing can be opened). The user may change the subject
// and the text above / below the parts table (the table, with SASH PNs and drawings, is always the app's), add CC
// addresses and leave drawings out; the preview is rendered again after each change. Send asks once more, then the
// server checks everything again (no Deere data, also in what was typed) and refuses with the reasons.
export function SupplierReview({ rfqId, picks, initial, onClose, onSent }: {
  rfqId: number; picks: SupplierPick[]; initial: SupplierReviewData; onClose: () => void; onSent: () => void;
}) {
  const notify = useToast();
  const [review, setReview] = useState(initial);
  const [choices, setChoices] = useState<Record<number, Choice>>({});
  const [selected, setSelected] = useState(initial.batches[0]?.vendor_id ?? 0);
  const [refreshing, setRefreshing] = useState(false);
  const [confirming, setConfirming] = useState(false);
  const [sending, setSending] = useState(false);
  const [viewing, setViewing] = useState<{ url: string; downloadUrl: string; title: string } | null>(null);
  const request = useRef(0);
  const changed = useRef(false);
  const backdrop = useRef<HTMLDivElement>(null);
  const box = useRef<HTMLDivElement>(null);

  // Each change renders the emails again (after a short pause while typing); an older answer is dropped.
  useEffect(() => {
    if (!changed.current) return;
    const id = ++request.current;
    const timer = window.setTimeout(async () => {
      try {
        const res = await api.post<{ data: SupplierReviewData }>(`/api/rfqs/${rfqId}/suppliers/preview`, { picks: withChoices(picks, choices) });
        if (id === request.current) setReview(res.data);
      } catch (err) {
        if (id === request.current) notify(err instanceof ApiError ? err.message : "Could not show the emails again.", "error");
      } finally {
        if (id === request.current) setRefreshing(false);
      }
    }, 600);
    return () => window.clearTimeout(timer);
  }, [choices, picks, rfqId, notify]);

  // Escape closes the panel (a drawing open over it, or the confirmation, closes first on its own).
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== "Escape" || viewing || confirming) return;
      e.stopPropagation();
      // In a field (subject, CC, text) Escape only leaves the field, so typed changes are not lost by accident.
      const field = (e.target as HTMLElement | null)?.closest?.("input, textarea");
      if (field instanceof HTMLElement) field.blur();
      else if (!sending) onClose();
    };
    window.addEventListener("keydown", onKey, true);
    return () => window.removeEventListener("keydown", onKey, true);
  }, [viewing, confirming, sending, onClose]);

  // A click outside the panel (the dimmed page, the navbar, the sidebar) closes it, as the app's other panels do; not
  // while sending, nor while a drawing or the confirmation is open over it, nor in a list opened from it ([data-floating]).
  useEffect(() => {
    const onPointer = (e: PointerEvent) => {
      if (viewing || confirming || sending) return;
      const target = e.target as Element | null;
      if (!target || box.current?.contains(target)) return;
      const layer = target.closest?.("[data-floating]");
      if (layer && layer !== backdrop.current) return;
      onClose();
    };
    document.addEventListener("pointerdown", onPointer);
    return () => document.removeEventListener("pointerdown", onPointer);
  }, [viewing, confirming, sending, onClose]);

  function choose(vendorId: number, change: (c: Choice) => Choice) {
    changed.current = true;
    setRefreshing(true);
    setChoices((all) => ({ ...all, [vendorId]: change(all[vendorId] ?? noChoice) }));
  }

  async function send() {
    setSending(true);
    try {
      const res = await api.post<{ data: { sent: { vendor: string; parts: number }[] } }>(`/api/rfqs/${rfqId}/suppliers/send`, { picks: withChoices(picks, choices) });
      const n = res.data.sent.length;
      notify(`${formatCount(n)} email${n === 1 ? "" : "s"} queued: ${res.data.sent.map((s) => `${s.vendor} (${s.parts} part${s.parts === 1 ? "" : "s"})`).join(", ")}.`);
      onSent();
    } catch (err) {
      const problems = err instanceof ApiError && err.details && typeof err.details === "object" ? (err.details as { problems?: string[] }).problems : undefined;
      if (problems?.length) setReview((r) => ({ ...r, problems }));
      else notify(err instanceof ApiError ? err.message : "Could not send.", "error");
    } finally {
      setSending(false);
      setConfirming(false);
    }
  }

  const emails = review.batches;
  const email = emails.find((b) => b.vendor_id === selected) ?? emails[0];
  // What the user still has to correct here before Send: an empty subject, no To address, a Reply-to that is no address.
  const emptySubject = emails.filter((b) => choices[b.vendor_id]?.subject?.trim() === "");
  const unfit = emails.filter((b) => {
    const c = choices[b.vendor_id];
    const reply = c?.replyTo?.trim();
    return c?.to?.length === 0 || (reply !== undefined && reply !== "" && !EMAIL.test(reply)) || Object.values(c?.eau ?? {}).some((v) => !eauOk(v));
  });
  const blocked = review.problems.length > 0 || emptySubject.length > 0 || unfit.length > 0 || emails.length === 0;
  const totals = {
    parts: emails.reduce((n, b) => n + b.parts.length, 0),
    files: emails.reduce((n, b) => n + b.parts.reduce((m, p) => m + p.files.filter((f) => f.attached).length, 0), 0),
    bare: emails.flatMap((b) => b.parts.filter((p) => !p.files.some((f) => f.attached)).map((p) => ({ vendor: b.vendor_name, sash: p.sash_pn }))),
  };
  const plural = (n: number, word: string) => `${formatCount(n)} ${word}${n === 1 ? "" : "s"}`;

  if (typeof document === "undefined") return null;
  return createPortal(
    // A side panel like the app's wide panels (28 Dec 2026): from the right, below the navbar, 75% of the window on larger
    // screens (full width on phones), over a dimmed page. A click outside it, Close, Cancel or Escape close it.
    <div ref={backdrop} data-floating className="fixed inset-x-0 top-14 bottom-0 z-55 flex justify-end bg-neutral-950/20 backdrop-blur-sm animate-fade-in lg:left-[var(--sidebar-width,15rem)]">
      <div ref={box} role="dialog" aria-modal aria-labelledby="supplier-review-title"
           className="flex h-full w-full animate-slide-in-right flex-col overflow-hidden border-l border-line bg-neutral-100 text-left whitespace-normal shadow-2xl md:w-[75vw] md:min-w-110">
        <header className="flex items-start justify-between gap-4 border-b border-line bg-white px-5 py-4">
          <div className="flex min-w-0 items-center gap-3.5">
            <span aria-hidden className="flex h-10 w-10 shrink-0 items-center justify-center rounded-lg bg-tint-violet text-tint-violet-ink ring-1 ring-tint-violet-ink/15">
              <MailIcon size={18} />
            </span>
            <h2 id="supplier-review-title" className="min-w-0 text-lg font-semibold text-ink">Review and send</h2>
          </div>
          <div className="flex shrink-0 items-center gap-2">
            {refreshing && <span className="inline-flex items-center gap-1.5 text-xs text-ink-muted"><RefreshIcon size={13} className="animate-spin" />Updating…</span>}
            <button type="button" onClick={onClose} disabled={sending} aria-label="Close" className="rounded-md p-1.5 text-ink-muted hover:bg-subtle hover:text-ink">
              <CloseIcon size={18} />
            </button>
          </div>
        </header>

        {review.problems.length > 0 && (
          <div className="border-b border-status-fail/20 bg-status-fail-bg px-5 py-3 text-sm text-ink">
            <p className="flex items-center gap-2 font-semibold text-status-fail"><AlertTriangleIcon size={15} />Cannot send yet: correct these first</p>
            <ul className="mt-1.5 max-h-28 list-disc space-y-0.5 overflow-y-auto pl-6 text-[13px]">
              {review.problems.map((p) => <li key={p}>{p}</li>)}
            </ul>
          </div>
        )}

        <div className="flex min-h-0 flex-1 flex-col md:flex-row">
          {/* The suppliers, one email each. */}
          <nav aria-label="Emails" className="shrink-0 overflow-y-auto border-b border-line bg-white md:w-72 md:border-b-0 md:border-r">
            <p className="px-4 pb-1 pt-3 text-2xs font-semibold uppercase tracking-wider text-ink-faint">{plural(emails.length, "email")}</p>
            <ul className="space-y-0.5 px-2 pb-3">
              {emails.map((b) => {
                const on = b.vendor_id === email?.vendor_id;
                const files = b.parts.reduce((n, p) => n + p.files.filter((f) => f.attached).length, 0);
                const removed = b.parts.reduce((n, p) => n + p.files.filter((f) => !f.attached).length, 0);
                const bare = b.parts.filter((p) => !p.files.some((f) => f.attached)).length;
                return (
                  <li key={b.vendor_id}>
                    <button type="button" onClick={() => setSelected(b.vendor_id)} aria-current={on || undefined}
                            className={`w-full rounded-lg px-3 py-2.5 text-left transition-colors ${on ? "bg-tint-violet ring-1 ring-tint-violet-ink/20" : "hover:bg-neutral-50"}`}>
                      <span className="block truncate text-sm font-semibold text-ink">{b.vendor_name}</span>
                      <span className="block truncate text-xs text-ink-muted">{b.to.join(", ") || "No email"}</span>
                      <span className="mt-1 block text-xs text-ink-faint">{plural(b.parts.length, "part")} · {plural(files, "drawing")}</span>
                      {(b.first_mail || b.subject_edited || b.text_edited || b.cc.length > 0 || removed > 0 || bare > 0 || b.parts.some((p) => p.eau_edited)) && (
                        <span className="mt-1.5 flex flex-wrap gap-1">
                          {b.first_mail && <Tag>New supplier</Tag>}
                          {(b.subject_edited || b.text_edited) && <Tag>Edited</Tag>}
                          {b.parts.some((p) => p.eau_edited) && <Tag>EAU changed</Tag>}
                          {b.cc.length > 0 && <Tag>CC {b.cc.length}</Tag>}
                          {removed > 0 && <Tag>{removed} left out</Tag>}
                          {bare > 0 && <Tag warn>{bare} without drawing</Tag>}
                        </span>
                      )}
                    </button>
                  </li>
                );
              })}
            </ul>
          </nav>

          {/* The email. */}
          <div className="min-h-0 flex-1 overflow-y-auto p-4 sm:p-6">
            {email ? (
              <EmailView key={email.vendor_id} rfqId={rfqId} email={email} choice={choices[email.vendor_id] ?? noChoice} others={emails.length - 1}
                         onChange={(change) => choose(email.vendor_id, change)}
                         onCcAll={(cc) => { for (const b of emails) choose(b.vendor_id, (c) => ({ ...c, cc: [...new Set([...c.cc, ...cc])] })); }}
                         onView={setViewing} />
            ) : <p className="text-sm text-ink-muted">Nothing to send.</p>}
          </div>
        </div>

        <footer className="flex flex-wrap items-center justify-end gap-2 border-t border-line bg-white px-5 py-3">
          <span className="mr-auto text-sm text-ink-muted">
            {plural(emails.length, "email")} · {plural(totals.parts, "part")} · {plural(totals.files, "drawing")} attached
            {totals.bare.length > 0 && <span className="ml-2 text-tint-amber-ink">· {plural(totals.bare.length, "part")} without a drawing</span>}
          </span>
          <Button variant="ghost" onClick={onClose} disabled={sending}>Cancel</Button>
          <Button variant="primary" onClick={() => setConfirming(true)} disabled={blocked || refreshing || sending}
                  title={emptySubject.length ? `Write a subject for ${emptySubject.map((b) => b.vendor_name).join(", ")}` : undefined}>
            <SendIcon size={15} />Send {plural(emails.length, "email")}
          </Button>
        </footer>
      </div>

      {confirming && (
        <ConfirmDialog title={`Send ${plural(emails.length, "email")}?`} tone="primary" confirmLabel="Send now" busyLabel="Sending…" busy={sending}
                       onConfirm={send} onCancel={() => setConfirming(false)}>
          <p>Each supplier gets one email with only its parts. This cannot be taken back.</p>
          <ul className="mt-2 max-h-52 space-y-1 overflow-y-auto">
            {emails.map((b) => (
              <li key={b.vendor_id} className="text-xs">
                <span className="font-semibold text-ink">{b.vendor_name}</span>
                {" "}· {plural(b.parts.length, "part")}
                {b.cc.length > 0 && ` · CC ${b.cc.join(", ")}`}
                {(b.subject_edited || b.text_edited) && " · edited"}
                {b.parts.some((p) => p.eau_edited) && " · EAU changed"}
                {b.first_mail && " · first email: company introduction"}
              </li>
            ))}
          </ul>
          {totals.bare.length > 0 && (
            <p className="mt-2 text-xs font-medium text-tint-amber-ink">
              No drawing attached for {totals.bare.map((p) => `${p.sash ?? "a part"} (${p.vendor})`).join(", ")}.
            </p>
          )}
        </ConfirmDialog>
      )}
      {viewing && <PdfViewer url={viewing.url} downloadUrl={viewing.downloadUrl} title={viewing.title} onClose={() => setViewing(null)} />}
    </div>,
    document.body,
  );
}

function Tag({ children, warn = false }: { children: ReactNode; warn?: boolean }) {
  return (
    <span className={`rounded px-1.5 py-0.5 text-2xs font-medium ${warn ? "bg-tint-amber text-tint-amber-ink" : "bg-neutral-100 text-ink-muted"}`}>{children}</span>
  );
}

// One header line of the email (From, To, …): the label on the left, the value on the right.
function HeaderRow({ label, children }: { label: string; children: ReactNode }) {
  return (
    <div className="flex items-start gap-3 border-b border-neutral-100 px-5 py-2 text-sm last:border-b-0">
      <span className="w-20 shrink-0 pt-1.5 text-xs font-medium text-ink-faint">{label}</span>
      <div className="min-w-0 flex-1 py-1 text-ink">{children}</div>
    </div>
  );
}

function EmailView({ rfqId, email, choice, others, onChange, onCcAll, onView }: {
  rfqId: number; email: SupplierEmail; choice: Choice; others: number;
  onChange: (change: (c: Choice) => Choice) => void; onCcAll: (cc: string[]) => void;
  onView: (v: { url: string; downloadUrl: string; title: string }) => void;
}) {
  const [tab, setTab] = useState<"email" | "text">("email");
  const [editing, setEditing] = useState(email.text_edited);
  const subject = choice.subject ?? email.subject;
  const cc = choice.cc;
  const to = choice.to ?? email.defaults.to;
  const replyTo = choice.replyTo ?? email.defaults.reply_to;
  const replyBad = replyTo.trim() !== "" && !EMAIL.test(replyTo.trim());
  const toggleFile = (id: number) =>
    onChange((c) => ({ ...c, removed: c.removed.includes(id) ? c.removed.filter((r) => r !== id) : [...c.removed, id] }));

  return (
    <div className="mx-auto max-w-225 space-y-4">
      {/* Header, as a mail program shows it. */}
      <section className="overflow-hidden rounded-xl border border-line bg-white shadow-card">
        <HeaderRow label="From">
          <span title="The SASH address RFQ emails are sent from (a server setting): it cannot be changed here (replies go to the Reply-to)">{email.from}</span>
          <span className="ml-2 text-xs text-ink-faint">sending address (Admin Settings → Email)</span>
        </HeaderRow>
        <HeaderRow label="To">
          <AddressInput what="To" value={to} onChange={(next) => onChange((c) => ({ ...c, to: next }))}
                        placeholder={to.length ? "Add another" : "Add the supplier's email"} />
          {to.length === 0 && <p className="mt-1 text-xs text-status-fail">Add at least one To address.</p>}
          {choice.to !== undefined && (
            <button type="button" onClick={() => onChange((c) => ({ ...c, to: undefined }))} className="mt-1 text-xs font-medium text-accent hover:underline">
              Reset to the vendor&apos;s emails
            </button>
          )}
        </HeaderRow>
        <HeaderRow label="CC">
          <AddressInput what="CC" value={cc} onChange={(next) => onChange((c) => ({ ...c, cc: next }))} placeholder={cc.length ? "Add another" : "Add CC (optional)"} />
          {others > 0 && cc.length > 0 && (
            <button type="button" onClick={() => onCcAll(cc)} className="mt-1 text-xs font-medium text-accent hover:underline">
              Copy this CC to all {formatCount(others + 1)} emails
            </button>
          )}
        </HeaderRow>
        <HeaderRow label="Reply-to">
          <div className="flex items-center gap-2">
            <Input type="email" value={replyTo} onChange={(e) => onChange((c) => ({ ...c, replyTo: e.target.value }))} maxLength={200}
                   invalid={replyBad} placeholder="Your email (where the supplier replies)" aria-label="Reply-to" className="h-8 w-full text-sm" />
            {choice.replyTo !== undefined && (
              <button type="button" onClick={() => onChange((c) => ({ ...c, replyTo: undefined }))} className="shrink-0 text-xs font-medium text-accent hover:underline">Reset</button>
            )}
          </div>
          {replyBad && <p className="mt-1 text-xs text-status-fail">Not an email address.</p>}
        </HeaderRow>
        <HeaderRow label="Subject">
          <div className="flex items-center gap-2">
            <Input value={subject} onChange={(e) => onChange((c) => ({ ...c, subject: e.target.value }))} maxLength={200}
                   invalid={subject.trim() === ""} aria-label="Subject" className="h-8 w-full text-sm font-medium" />
            {choice.subject !== undefined && (
              <button type="button" onClick={() => onChange((c) => ({ ...c, subject: undefined }))} className="shrink-0 text-xs font-medium text-accent hover:underline">Reset</button>
            )}
          </div>
          {subject.trim() === "" && <p className="mt-1 text-xs text-status-fail">Write a subject.</p>}
        </HeaderRow>
      </section>

      {/* The email's text: what the supplier reads (HTML), or the plain-text copy sent with it. */}
      <section className="overflow-hidden rounded-xl border border-line bg-white shadow-card">
        <div className="flex flex-wrap items-center justify-between gap-2 border-b border-neutral-100 px-3 py-1.5">
          <div role="tablist" className="flex gap-1">
            {(["email", "text"] as const).map((k) => (
              <button key={k} type="button" role="tab" aria-selected={tab === k} onClick={() => setTab(k)}
                      className={`rounded-md px-2.5 py-1 text-xs font-semibold ${tab === k ? "bg-neutral-900 text-white" : "text-ink-muted hover:bg-neutral-100 hover:text-ink"}`}>
                {k === "email" ? "Email" : "Plain text"}
              </button>
            ))}
          </div>
          <button type="button" onClick={() => setEditing((v) => !v)}
                  className={`inline-flex items-center gap-1.5 rounded-md px-2.5 py-1 text-xs font-semibold ${editing ? "bg-tint-violet text-tint-violet-ink" : "text-ink-muted hover:bg-neutral-100 hover:text-ink"}`}>
            <PencilIcon size={13} />{editing ? "Done editing" : "Edit text"}
          </button>
        </div>
        <p className={`border-b border-neutral-100 px-5 py-2 text-xs ${email.first_mail ? "bg-tint-violet/50 text-tint-violet-ink" : "text-ink-muted"}`}>
          {email.first_mail
            ? "First mail to this supplier: company introduction included."
            : "Supplier already sent an RFQ before: short text, without the company introduction."}
          {email.text_edited && " The text was changed here, so it goes as you wrote it."}
        </p>
        {editing && (
          <div className="space-y-3 border-b border-neutral-100 bg-neutral-50 px-5 py-4">
            <TextBox label="Text above the parts" value={choice.intro ?? email.intro} onChange={(v) => onChange((c) => ({ ...c, intro: v }))}
                     onReset={choice.intro !== undefined ? () => onChange((c) => ({ ...c, intro: undefined })) : undefined} />
            <p className="rounded-md border border-dashed border-neutral-300 bg-white px-3 py-2 text-xs text-ink-muted">
              The parts table (SASH PN, category, annual quantity, drawings, and blank columns for the supplier&apos;s price, MOQ, tooling
              cost, production and sample lead time) is filled in by the app, so it always matches the drawings attached. Change a
              part&apos;s annual quantity (EAU) under Parts and attachments below.
            </p>
            <TextBox label="Text below the parts" value={choice.closing ?? email.closing} onChange={(v) => onChange((c) => ({ ...c, closing: v }))}
                     onReset={choice.closing !== undefined ? () => onChange((c) => ({ ...c, closing: undefined })) : undefined} />
            <p className="text-xs text-ink-faint">Never write a Deere part number, quote or RFQ number, or Deere / JD: the email is refused.</p>
          </div>
        )}
        {tab === "email"
          ? <EmailFrame html={email.html} />
          : <pre className="max-h-140 overflow-auto whitespace-pre-wrap wrap-break-word px-5 py-4 font-mono text-[13px] leading-relaxed text-ink">{email.text}</pre>}
      </section>

      {/* The drawings attached, per part; untick one to leave it out. */}
      <section className="rounded-xl border border-line bg-white shadow-card">
        <div className="flex items-center justify-between border-b border-neutral-100 px-5 py-2.5">
          <h3 className="text-sm font-semibold text-ink">Parts and attachments</h3>
          <span className="text-xs text-ink-faint">Set the EAU sent; untick a drawing to leave it out of this email</span>
        </div>
        <ul className="divide-y divide-neutral-100">
          {email.parts.map((p) => {
            const none = !p.files.some((f) => f.attached);
            return (
              <li key={p.line_id} className="px-5 py-3">
                <div className="flex flex-wrap items-baseline gap-x-2 text-sm">
                  <span className="font-semibold text-ink">{p.sash_pn ?? "No SASH PN"}</span>
                  {p.category && <span className="text-xs text-ink-muted">{p.category}</span>}
                  <span className="ml-auto text-xs text-ink-faint" title="For you only: never in the supplier's email">Quote {p.quote_number}</span>
                </div>
                <EauInput part={p} typed={choice.eau?.[p.line_id]}
                          onChange={(v) => onChange((c) => {
                            const eau = { ...c.eau };
                            if (v === undefined) delete eau[p.line_id];
                            else eau[p.line_id] = v;
                            return { ...c, eau };
                          })} />
                <div className="mt-2 flex flex-wrap gap-2">
                  {p.files.map((f) => {
                    const url = `/api/rfqs/${rfqId}/drawings/${f.drawing_id}/sanitised`;
                    return (
                      <span key={f.drawing_id}
                            className={`inline-flex items-center gap-2 rounded-lg border py-1.5 pl-2 pr-1.5 text-sm ${f.attached ? "border-line bg-white" : "border-dashed border-neutral-300 bg-neutral-50 text-ink-faint"}`}>
                        <input type="checkbox" checked={f.attached} onChange={() => toggleFile(f.drawing_id)} aria-label={`Attach ${f.name}`}
                               className="h-4 w-4 accent-(--color-accent)" />
                        <FileIcon size={15} className={f.attached ? "text-status-fail" : "text-ink-faint"} />
                        <span className={`font-medium ${f.attached ? "text-ink" : "line-through"}`}>{f.name}</span>
                        {f.size !== null && <span className="text-xs text-ink-faint">{formatBytes(f.size)}</span>}
                        <button type="button" title="Open the drawing" onClick={() => onView({ url: `${url}?inline=1`, downloadUrl: url, title: `${f.name} · as sent to ${email.vendor_name}` })}
                                className="rounded-md p-1 text-ink-muted hover:bg-neutral-100 hover:text-ink">
                          <EyeIcon size={14} />
                        </button>
                      </span>
                    );
                  })}
                </div>
                {none && (
                  <p className="mt-2 flex items-center gap-1.5 rounded-md bg-tint-amber/60 px-2.5 py-1.5 text-xs text-tint-amber-ink">
                    <AlertTriangleIcon size={13} />No drawing attached: this part still goes, with &quot;None attached&quot; in the email (SASH PN, category and quantity only).
                  </p>
                )}
              </li>
            );
          })}
        </ul>
      </section>
    </div>
  );
}

// The EAU sent for one part: the part's own unless changed (a positive number); Reset puts the part's own back.
function EauInput({ part, typed, onChange }: { part: EmailPart; typed: string | undefined; onChange: (v: string | undefined) => void }) {
  const bad = typed !== undefined && !eauOk(typed);
  return (
    <div className="mt-2">
      <div className="flex flex-wrap items-center gap-2 text-xs">
        <label htmlFor={`eau-${part.line_id}`} className="font-medium text-ink-soft">EAU sent</label>
        <Input id={`eau-${part.line_id}`} inputMode="decimal" value={typed ?? part.default_eau ?? ""} onChange={(e) => onChange(e.target.value)}
               maxLength={20} invalid={bad} placeholder="Annual quantity" className="h-7 w-32 text-right text-sm tabular-nums" />
        <span className="text-ink-faint">a year</span>
        {part.eau_edited && !bad && <span className="text-tint-violet-ink">{part.default_eau ? `Changed from ${formatQty(part.default_eau)}` : "Added (the part has none)"}</span>}
        {typed !== undefined && (
          <button type="button" onClick={() => onChange(undefined)} className="font-medium text-accent hover:underline">Reset to {part.default_eau ? formatQty(part.default_eau) : "the part's EAU"}</button>
        )}
      </div>
      {bad && <p className="mt-1 text-xs text-status-fail">Enter a positive number (or leave it empty to send the part&apos;s EAU).</p>}
      {!bad && typed === undefined && part.default_eau === null && <p className="mt-1 text-xs text-ink-faint">No EAU on this part: the email shows &quot;—&quot; unless you enter one.</p>}
    </div>
  );
}

function TextBox({ label, value, onChange, onReset }: { label: string; value: string; onChange: (v: string) => void; onReset?: () => void }) {
  return (
    <label className="block">
      <span className="mb-1 flex items-center justify-between text-xs font-semibold text-ink-soft">
        {label}
        {onReset && <button type="button" onClick={(e) => { e.preventDefault(); onReset(); }} className="font-medium text-accent hover:underline">Reset to default</button>}
      </span>
      <Textarea value={value} onChange={(e) => onChange(e.target.value)} rows={Math.min(10, Math.max(3, value.split("\n").length + 1))}
                maxLength={4000} className="w-full text-sm leading-relaxed" />
    </label>
  );
}

// Addresses (To, CC) as chips: type one and press Enter, comma or space (or leave the field); a wrong address is not
// added; ✕ or Backspace removes one.
function AddressInput({ what, value, onChange, placeholder }: { what: "To" | "CC"; value: string[]; onChange: (list: string[]) => void; placeholder: string }) {
  const [draft, setDraft] = useState("");
  const [error, setError] = useState<string | null>(null);

  function add() {
    const list = draft.split(/[\s,;]+/).map((a) => a.trim()).filter(Boolean);
    if (list.length === 0) return;
    const bad = list.filter((a) => !EMAIL.test(a));
    if (bad.length) { setError(`"${bad.join(", ")}" is not an email address.`); return; }
    if (value.length + list.length > 10) { setError(`At most 10 ${what} addresses.`); return; }
    onChange([...value, ...list.filter((a) => !value.some((v) => v.toLowerCase() === a.toLowerCase()))]);
    setDraft("");
    setError(null);
  }
  function onKey(e: ReactKeyboardEvent<HTMLInputElement>) {
    if (e.key === "Enter" || e.key === "," || e.key === ";" || e.key === " ") { e.preventDefault(); add(); }
    else if (e.key === "Backspace" && draft === "" && value.length) onChange(value.slice(0, -1));
  }
  return (
    <div>
      <div className="flex flex-wrap items-center gap-1.5">
        {value.map((a) => (
          <span key={a} className="inline-flex items-center gap-1 rounded-full bg-tint-violet py-0.5 pl-2 pr-1 text-[13px] text-ink">
            {a}
            <button type="button" aria-label={`Remove ${a}`} onClick={() => onChange(value.filter((v) => v !== a))} className="rounded-full p-0.5 text-ink-muted hover:bg-white hover:text-ink">
              <CloseIcon size={10} />
            </button>
          </span>
        ))}
        <input value={draft} onChange={(e) => { setDraft(e.target.value); setError(null); }} onKeyDown={onKey} onBlur={add}
               placeholder={placeholder} aria-label={`Add a ${what} address`}
               className="h-7 min-w-40 flex-1 bg-transparent text-sm outline-none placeholder:text-ink-faint" />
      </div>
      {error && <p className="mt-1 text-xs text-status-fail">{error}</p>}
    </div>
  );
}

// The email's HTML in a frame of its own (its styles do not touch the app; no script runs), as tall as the email.
function EmailFrame({ html }: { html: string }) {
  const frame = useRef<HTMLIFrameElement>(null);
  const [height, setHeight] = useState(480);
  const fit = () => {
    const doc = frame.current?.contentDocument;
    if (doc?.documentElement) setHeight(Math.max(240, doc.documentElement.scrollHeight));
  };
  return <iframe ref={frame} title="Email" srcDoc={html} sandbox="allow-same-origin" onLoad={fit} style={{ height }} className="block w-full border-0 bg-canvas" />;
}
