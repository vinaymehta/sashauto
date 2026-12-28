"use client";

import { Suspense, useEffect, useRef, useState } from "react";
import { useSearchParams } from "next/navigation";
import { api, ApiError } from "@/lib/api";
import { formatCount, TIME_ZONE, todayIst } from "@/lib/format";
import type { AssistantConversation, AssistantMessage, AssistantOverview, AssistantStep } from "@/lib/types";
import { Markdown } from "@/components/assistant/markdown";
import { BusinessPicker, useBusiness } from "@/components/business-switch";
import {
  AlertIcon, BoxIcon, CalendarIcon, CheckIcon, ChevronDownIcon, ChevronLeftIcon, ChevronRightIcon, CodeIcon, CopyIcon, DownloadIcon, HistoryIcon, PlusIcon,
  SendIcon, SparkIcon, TableIcon, ThumbDownIcon, ThumbUpIcon, TrashIcon, TruckIcon, UploadIcon, UsersIcon,
} from "@/components/icons";
import { useToast } from "@/components/toast";
import { useApi } from "@/components/use-api";
import { usePageTitle } from "@/components/use-page-title";
import { Button } from "@/components/ui/button";
import { Alert, Spinner } from "@/components/ui/feedback";
import { Sheet } from "@/components/ui/sheet";

type Overview = { data: AssistantOverview };
type Conversation = { data: AssistantConversation };

const POLL_MS = 2000;
const PROVIDER: Record<string, string> = { deepseek: "DeepSeek", openai: "OpenAI", gemini: "Gemini", openrouter: "OpenRouter", ollama: "Ollama", custom: "Custom" };
// What each data view is called on the page.
const TOPIC: Record<string, string> = {
  orders: "Orders", order_uploads: "Uploads", quantity_changes: "Quantity changes", address_changes: "Address changes", moq_alerts: "MOQ alerts",
  status_marks: "Delivery status", vendor_pos: "Vendor POs", vendor_po_receipts: "Goods received", invoices: "Invoices", invoice_lines: "Invoice lines",
  products: "Products", price_changes: "Price changes", vendors: "Vendors", vendor_products: "Vendor prices",
};
// Starter questions (label on the chip, question asked), by the data they need (AssistantOverview.views).
const EXAMPLES: { label: string; text: string; needs: string; icon: typeof BoxIcon; tone: string }[] = [
  { label: "Open Firm orders", text: "How many open Firm orders do we have per business, and what is the total qty?", needs: "orders", icon: BoxIcon, tone: "bg-tint-violet text-tint-violet-ink" },
  { label: "90+ days past Firm Date", text: "Which orders are more than 90 days past their Firm Date and not delivered to Deere yet?", needs: "orders", icon: CalendarIcon, tone: "bg-age-red text-age-red-ink" },
  { label: "Latest upload changes", text: "What changed in the latest upload compared with the one before?", needs: "order_uploads", icon: UploadIcon, tone: "bg-tint-amber text-tint-amber-ink" },
  { label: "Vendor POs not received", text: "Which vendor POs are not received in full yet, oldest first?", needs: "vendor_pos", icon: TruckIcon, tone: "bg-tint-aqua text-tint-aqua-ink" },
  { label: "Top parts by open qty", text: "Top 10 parts by open quantity, with their SASH part number", needs: "products", icon: TableIcon, tone: "bg-tint-violet text-tint-violet-ink" },
  { label: "Vendors and prices for a part", text: "Which vendors supply part JXA22628 and at what price?", needs: "vendor_products", icon: UsersIcon, tone: "bg-tint-aqua text-tint-aqua-ink" },
];

const istDay = new Intl.DateTimeFormat("en-CA", { year: "numeric", month: "2-digit", day: "2-digit", timeZone: TIME_ZONE }); // YYYY-MM-DD

// Ask AI, laid out as a full-page chat: a history rail on the left (hidden on phones, where it opens as a panel), one
// centred conversation column, and the question box at the bottom (in the middle of the page for a new chat). Answers
// come from the app's data by read-only queries, shown under each answer (Analysed, Data) so every figure can be checked.
export default function AssistantPage() {
  usePageTitle("Ask AI");
  return (
    <Suspense fallback={<div className="flex justify-center py-16"><Spinner /></div>}>
      <AssistantChat />
    </Suspense>
  );
}

function AssistantChat() {
  const notify = useToast();
  const { view: business } = useBusiness();
  const overview = useApi<Overview>("/api/assistant");
  // A link from an AI insights panel (/assistant?c=<id>) opens that chat.
  const params = useSearchParams();
  const [activeId, setActiveId] = useState<number | null>(() => Number(params.get("c")) || null);
  const conversation = useApi<Conversation>(activeId ? `/api/assistant/${activeId}` : null);
  const chat = activeId ? conversation.data?.data : undefined;
  const [sending, setSending] = useState(false);
  const [historyOpen, setHistoryOpen] = useState(false);
  const [railHidden, setRailHidden] = useState(false);
  const bottom = useRef<HTMLDivElement>(null);

  // While an answer is being worked on, follow it.
  const reloadChat = conversation.reload;
  useEffect(() => {
    if (!chat?.busy) return;
    const timer = setInterval(reloadChat, POLL_MS);
    return () => clearInterval(timer);
  }, [chat?.busy, reloadChat]);
  const last = chat?.messages[chat.messages.length - 1];
  const lastKey = `${chat?.messages.length}-${last?.updated_at}-${last?.steps.length}`;
  useEffect(() => { bottom.current?.scrollIntoView({ behavior: "smooth", block: "end" }); }, [activeId, lastKey]);

  async function send(question: string) {
    setSending(true);
    try {
      const res = activeId
        ? await api.post<Conversation>(`/api/assistant/${activeId}/ask`, { question })
        : await api.post<Conversation>("/api/assistant", { question });
      setActiveId(res.data.id);
      conversation.reload();
      overview.reload();
      return true;
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not send the question.", "error");
      return false;
    } finally {
      setSending(false);
    }
  }

  async function feedback(messageId: number, rating: "up" | "down" | "", note?: string) {
    if (!activeId) return;
    try {
      await api.post(`/api/assistant/${activeId}/feedback`, { message_id: messageId, rating, note });
      conversation.reload();
      if (note) notify("Thanks, your note was saved.");
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not save the feedback.", "error");
    }
  }

  async function remove(id: number) {
    try {
      await api.delete(`/api/assistant/${id}`);
      if (activeId === id) setActiveId(null);
      overview.reload();
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not remove it.", "error");
    }
  }

  const info = overview.data?.data;
  if (overview.error) {
    return (
      <Alert title={overview.error.status === 404 ? "The AI assistant is not set up" : "Could not open the assistant"}>
        {overview.error.status === 404 ? "An administrator needs to choose the AI provider and add its API key in Admin Settings → AI assistant." : overview.error.message}
      </Alert>
    );
  }

  const open = (id: number | null) => { setActiveId(id); setHistoryOpen(false); };
  const asking = business === "all" ? "both businesses" : business.toUpperCase();
  const model = info ? `${PROVIDER[info.provider] ?? info.provider}${info.model ? ` · ${info.model}` : ""}` : "";
  const busy = sending || !!chat?.busy;

  return (
    // Fills the page under the top bar, edge to edge (the main area's padding taken back).
    <div className="-mx-4 -my-5 flex h-[calc(100dvh-3.5rem)] bg-white sm:-mx-6">
      {!railHidden && (
        <aside className="relative isolate hidden w-64 shrink-0 flex-col border-r border-line bg-canvas lg:flex">
          <Backdrop />
          <History conversations={info?.conversations ?? []} activeId={activeId} model={model} onOpen={open} onRemove={remove} onHide={() => setRailHidden(true)} />
        </aside>
      )}

      <section className="flex min-w-0 flex-1 flex-col">
        <header className="flex h-12 shrink-0 items-center gap-2 px-3 sm:px-4">
          <button type="button" onClick={() => setHistoryOpen(true)} aria-label="History" title="History"
                  className="rounded-lg p-2 text-ink-muted hover:bg-subtle hover:text-ink lg:hidden"><HistoryIcon size={18} /></button>
          {railHidden && (
            <button type="button" onClick={() => setRailHidden(false)} aria-label="Show history" title="Show history"
                    className="hidden rounded-lg p-2 text-ink-muted hover:bg-subtle hover:text-ink lg:block"><ChevronRightIcon size={18} /></button>
          )}
          <p className="min-w-0 flex-1 truncate text-sm font-medium text-ink" title={chat?.title}>{chat ? chat.title : ""}</p>
          <BusinessPicker />
          {activeId && (
            <button type="button" onClick={() => open(null)} aria-label="New chat" title="New chat"
                    className="rounded-lg p-2 text-ink-muted hover:bg-subtle hover:text-ink"><PlusIcon size={18} /></button>
          )}
        </header>

        {!activeId ? (
          <div className="flex min-h-0 flex-1 flex-col items-center overflow-y-auto px-4 pb-10 pt-4 sm:pb-16">
            <Welcome views={info?.views ?? []} asking={asking} busy={busy} onAsk={send} />
          </div>
        ) : (<>
          <div className="min-h-0 flex-1 overflow-y-auto">
            <div className="mx-auto w-full max-w-3xl px-4 pb-6 pt-4 sm:px-6">
              {!chat ? <p className="flex items-center gap-2 text-sm text-ink-muted"><Spinner />Loading…</p> : (
                <div className="space-y-8">
                  {chat.messages.map((m, idx) => (
                    <Message key={m.id} message={m} latest={idx === chat.messages.length - 1 && !chat.busy} onAsk={(q) => void send(q)}
                             onFeedback={(rating, note) => feedback(m.id, rating, note)}
                             onRetry={m.status === "failed" ? () => {
                               const question = chat.messages.slice(0, idx).reverse().find((x) => x.role === "user")?.content;
                               if (question) void send(question);
                             } : undefined} />
                  ))}
                </div>
              )}
              <div ref={bottom} />
            </div>
          </div>
          <div className="shrink-0 px-4 pb-4 sm:px-6">
            <div className="mx-auto max-w-3xl">
              <Composer busy={busy} onSend={send} placeholder="Ask a follow-up…" />
              <p className="mt-2 text-center text-[11px] text-ink-faint">Answers come from the app&apos;s data for {asking}.<span className="hidden sm:inline"> Open &quot;Analysed&quot; under an answer to check its figures.</span></p>
            </div>
          </div>
        </>)}
      </section>

      <Sheet open={historyOpen} onClose={() => setHistoryOpen(false)} title="History" icon={<HistoryIcon size={18} />}>
        <div className="relative isolate -mx-4 -my-5 flex h-[calc(100%+2.5rem)] flex-col bg-canvas sm:-mx-6 sm:-my-6 sm:h-[calc(100%+3rem)]">
          <Backdrop />
          <History conversations={info?.conversations ?? []} activeId={activeId} model={model} onOpen={open} onRemove={remove} />
        </div>
      </Sheet>
    </div>
  );
}

// The history panel's background: soft colour glows and a faint dot grid fading out downwards.
function Backdrop() {
  return (<>
    <div aria-hidden className="pointer-events-none absolute inset-0 -z-10 bg-[radial-gradient(ellipse_120%_40%_at_50%_-5%,rgba(59,114,224,0.18),transparent_70%),radial-gradient(ellipse_90%_35%_at_0%_100%,rgba(91,76,196,0.09),transparent_70%),radial-gradient(ellipse_80%_30%_at_100%_80%,rgba(27,175,122,0.08),transparent_70%)]" />
    <div aria-hidden className="pointer-events-none absolute inset-0 -z-10 bg-[radial-gradient(rgba(23,23,23,0.07)_1px,transparent_1px)] [background-size:18px_18px] [mask-image:linear-gradient(to_bottom,black,transparent_60%)]" />
  </>);
}

// Earlier conversations, newest first, grouped by day; New chat on top, the AI model at the bottom.
function History({ conversations, activeId, model, onOpen, onRemove, onHide }: {
  conversations: AssistantOverview["conversations"]; activeId: number | null; model: string; onOpen: (id: number | null) => void;
  onRemove: (id: number) => void; onHide?: () => void;
}) {
  const today = todayIst();
  const yesterday = new Date(Date.parse(`${today}T00:00:00Z`) - 86_400_000).toISOString().slice(0, 10);
  const groups: { label: string; items: typeof conversations }[] = [];
  for (const c of conversations) {
    const day = istDay.format(new Date(c.updated_at));
    const label = day === today ? "Today" : day === yesterday ? "Yesterday" : "Earlier";
    const group = groups.find((g) => g.label === label);
    if (group) group.items.push(c); else groups.push({ label, items: [c] });
  }
  return (
    <>
      <div className="flex items-center gap-1 p-3">
        <button type="button" onClick={() => onOpen(null)}
                className="flex flex-1 items-center gap-2 rounded-lg bg-accent px-3 py-2 text-sm font-medium text-white shadow-sm transition-colors hover:bg-accent-hover">
          <PlusIcon size={15} />New chat
        </button>
        {onHide && (
          <button type="button" onClick={onHide} aria-label="Hide history" title="Hide history"
                  className="rounded-lg p-2 text-ink-faint hover:bg-white hover:text-ink"><ChevronLeftIcon size={16} /></button>
        )}
      </div>
      <nav aria-label="Conversations" className="min-h-0 flex-1 overflow-y-auto px-2 pb-3">
        {conversations.length === 0 ? (
          <p className="px-3 py-6 text-sm text-ink-faint">No chats yet. Your questions will appear here.</p>
        ) : groups.map((g) => (
          <div key={g.label} className="mt-2">
            <p className="px-3 pb-1 text-[11px] font-medium text-ink-faint">{g.label}</p>
            {g.items.map((c) => {
              const active = activeId === c.id;
              return (
                <div key={c.id} className={`group flex items-center rounded-lg transition-colors ${active ? "bg-tint-violet" : "hover:bg-white/80"}`}>
                  <button type="button" onClick={() => onOpen(c.id)} className="min-w-0 flex-1 px-3 py-2 text-left" title={c.title}>
                    <span className={`block truncate text-sm ${active ? "font-medium text-tint-violet-ink" : "text-ink/85"}`}>{c.title}</span>
                  </button>
                  <button type="button" onClick={() => onRemove(c.id)} aria-label={`Remove "${c.title}"`} title="Remove"
                          className="mr-1 rounded-md p-1.5 text-ink-faint opacity-0 transition-opacity hover:bg-white hover:text-dec focus:opacity-100 group-hover:opacity-100">
                    <TrashIcon size={14} />
                  </button>
                </div>
              );
            })}
          </div>
        ))}
      </nav>
      {model && (
        <p className="flex items-center gap-2 border-t border-line px-4 py-3 text-xs text-ink-muted" title="The AI model answering">
          <span className="h-1.5 w-1.5 rounded-full bg-inc" aria-hidden />{model}
        </p>
      )}
    </>
  );
}

// A new chat: the question in the middle of the page, starter questions under it.
function Welcome({ views, asking, busy, onAsk }: { views: string[]; asking: string; busy: boolean; onAsk: (q: string) => Promise<boolean> }) {
  const examples = EXAMPLES.filter((e) => views.includes(e.needs));
  return (
    <div className="my-auto w-full max-w-2xl">
      <div className="mb-7 text-center">
        <span className="relative mx-auto mb-5 flex h-14 w-14 items-center justify-center">
          <span aria-hidden className="absolute inset-0 rounded-full bg-accent/25 blur-xl" />
          <span className="relative flex h-14 w-14 items-center justify-center rounded-2xl bg-gradient-to-br from-[#5b8def] to-accent-hover text-white shadow-lg shadow-accent/30"><SparkIcon size={26} /></span>
        </span>
        <h1 className="text-2xl font-semibold tracking-tight text-ink sm:text-[28px]">What do you want to know?</h1>
        <p className="mt-2 text-sm text-ink-muted">Ask about orders, uploads, vendor POs, invoices, products or vendors, for {asking}.</p>
      </div>
      <Composer busy={busy} onSend={onAsk} placeholder="Ask anything about your Deere data…" large />
      {examples.length > 0 && (
        <div className="mt-9 flex flex-wrap justify-center gap-2.5">
          {examples.map((e) => {
            const Icon = e.icon;
            return (
              <button key={e.label} type="button" onClick={() => void onAsk(e.text)} disabled={busy} title={e.text}
                      className={`inline-flex items-center gap-1.5 rounded-full border border-current/15 px-3.5 py-1.5 text-[13px] font-medium shadow-sm transition hover:-translate-y-0.5 hover:border-current/40 hover:shadow disabled:opacity-60 ${e.tone}`}>
                <Icon size={14} />{e.label}
              </button>
            );
          })}
        </div>
      )}
    </div>
  );
}

function Avatar() {
  return <span className="mt-0.5 hidden h-7 w-7 shrink-0 sm:flex items-center justify-center rounded-full bg-gradient-to-br from-accent to-accent-hover text-white"><SparkIcon size={14} /></span>;
}

// The data views a step's query read (by name in its SQL), as the page calls them.
function sources(steps: AssistantStep[]) {
  const names = new Set<string>();
  for (const s of steps) {
    for (const key of Object.keys(TOPIC)) if (new RegExp(`\\b(ai\\.)?${key}\\b`, "i").test(s.sql)) names.add(TOPIC[key]);
  }
  return [...names];
}

function Message({ message, latest, onAsk, onRetry, onFeedback }: {
  message: AssistantMessage; latest: boolean; onAsk: (q: string) => void; onRetry?: () => void;
  onFeedback: (rating: "up" | "down" | "", note?: string) => Promise<void>;
}) {
  if (message.role === "user") {
    return (
      <div className="flex justify-end">
        <p className="max-w-[80%] whitespace-pre-wrap rounded-3xl rounded-br-lg bg-accent px-5 py-3 text-[15px] leading-6 text-white shadow-sm shadow-accent/20">{message.content}</p>
      </div>
    );
  }
  const working = message.status === "pending" || message.status === "running";
  return (
    <div className="flex gap-3.5">
      <Avatar />
      <div className="min-w-0 flex-1 space-y-3 text-[15px]">
        {working && <Working message={message} />}
        {message.status === "failed" && <Failed error={message.error} onRetry={onRetry} />}
        {message.status === "done" && <Answer message={message} latest={latest} onAsk={onAsk} onFeedback={onFeedback} />}
      </div>
    </div>
  );
}

// While the answer is worked out: what the assistant is doing, step by step.
function Working({ message }: { message: AssistantMessage }) {
  const steps = message.steps;
  return (
    <div className="space-y-2 pt-1">
      <p className="flex items-center gap-2 text-sm font-medium text-ink">
        <span className="flex gap-1" aria-hidden>
          {[0, 150, 300].map((d) => <span key={d} className="h-1.5 w-1.5 animate-bounce rounded-full bg-accent" style={{ animationDelay: `${d}ms` }} />)}
        </span>
        {message.status === "pending" ? "Starting…" : steps.length ? "Writing the answer…" : "Finding the right data…"}
      </p>
      {steps.length > 0 && (
        <ol className="space-y-1 pl-1">
          {steps.map((s, i) => (
            <li key={i} className="flex items-start gap-2 text-[13px] text-ink-muted">
              {s.error ? <AlertIcon size={13} className="mt-0.5 shrink-0 text-tint-amber-ink" /> : <CheckIcon size={13} className="mt-0.5 shrink-0 text-inc" />}
              <span>{s.purpose || "Looked in the data"}{s.error ? " — fixed and retried" : ` · ${formatCount(s.row_count ?? 0)} row${s.row_count === 1 ? "" : "s"}`}</span>
            </li>
          ))}
        </ol>
      )}
    </div>
  );
}

// A failed answer in plain words (the provider's message under Details), with Ask again.
function Failed({ error, onRetry }: { error: string | null; onRetry?: () => void }) {
  const [details, setDetails] = useState(false);
  const e = error ?? "";
  const { title, text } =
    /HTTP 503|high demand|overloaded|unavailable/i.test(e) ? { title: "The AI service is busy right now", text: "This happens at busy times and usually passes within a few minutes. Try again shortly." }
    : /HTTP 429|quota|rate limit/i.test(e) ? { title: "The AI provider's limit is reached", text: "The plan or quota of this AI key is used up. An administrator can check its billing, or choose another model in Admin Settings → AI assistant." }
    : /HTTP 40[13]|api key|unauthor/i.test(e) ? { title: "The AI key was not accepted", text: "An administrator needs to check the API key in Admin Settings → AI assistant." }
    : /HTTP 404|not found|no longer available/i.test(e) ? { title: "The AI model was not found", text: "An administrator needs to check the model name in Admin Settings → AI assistant." }
    : /not set up/i.test(e) ? { title: "The AI assistant is not set up", text: e }
    : { title: "No answer this time", text: "Something went wrong while working out the answer. Please try again." };
  return (
    <div className="rounded-2xl border border-tint-amber-ink/20 bg-tint-amber/30 px-4 py-3">
      <p className="flex items-center gap-2 text-sm font-semibold text-ink"><AlertIcon size={15} className="text-tint-amber-ink" />{title}</p>
      <p className="mt-1 text-sm text-ink-muted">{text}</p>
      <div className="mt-2.5 flex flex-wrap items-center gap-2">
        {onRetry && <Button size="sm" variant="primary" onClick={onRetry}>Ask again</Button>}
        {e && <button type="button" onClick={() => setDetails((v) => !v)} className="text-xs font-medium text-ink-muted hover:text-ink">{details ? "Hide details" : "Details"}</button>}
      </div>
      {details && <p className="mt-2 break-words rounded-md bg-white/70 px-3 py-2 font-mono text-[11px] leading-4 text-ink-muted">{e}</p>}
    </div>
  );
}

// An answer, as data assistants show it: what was looked at (Analysis), the answer, the data behind it, follow-up
// questions, and feedback.
function Answer({ message, latest, onAsk, onFeedback }: {
  message: AssistantMessage; latest: boolean; onAsk: (q: string) => void; onFeedback: (rating: "up" | "down" | "", note?: string) => Promise<void>;
}) {
  const steps = message.steps;
  const data = [...steps].reverse().find((s) => !s.error && s.columns && s.rows);
  const answerHasTable = /\n\s*\|.*\|\s*\n\s*\|\s*:?-{2,}/.test(`\n${message.content ?? ""}`);
  return (
    <>
      {steps.length > 0 && <Analysis message={message} />}
      {message.content && <div className="max-w-none"><Markdown text={message.content} /></div>}
      {data && <DataBlock step={data} sourceNames={sources([data])} startOpen={!answerHasTable} />}
      {latest && message.suggestions.length > 0 && (
        <div>
          <p className="mb-1.5 text-[11px] font-semibold uppercase tracking-wider text-ink-faint">Ask next</p>
          <div className="flex flex-wrap gap-1.5">
            {message.suggestions.map((q) => (
              <button key={q} type="button" onClick={() => onAsk(q)}
                      className="rounded-full border border-accent/25 bg-white px-3 py-1.5 text-left text-xs font-medium text-accent transition-colors hover:border-accent/50 hover:bg-accent/5">
                {q}
              </button>
            ))}
          </div>
        </div>
      )}
      <AnswerActions message={message} onFeedback={onFeedback} />
    </>
  );
}

// Collapsed by default: which data was read and the queries run, each with its SQL.
function Analysis({ message }: { message: AssistantMessage }) {
  const [open, setOpen] = useState(false);
  const steps = message.steps;
  const names = sources(steps);
  const seconds = Math.max(1, Math.round((Date.parse(message.updated_at) - Date.parse(message.created_at)) / 1000));
  return (
    <div>
      <button type="button" onClick={() => setOpen((v) => !v)} aria-expanded={open}
              className="group inline-flex max-w-full items-center gap-1.5 rounded-md py-0.5 text-[13px] text-ink-muted transition-colors hover:text-ink">
        <CheckIcon size={13} className="shrink-0 text-inc" />
        <span className="truncate">Analysed{names.length > 0 && <> {names.join(", ")}</>} · {formatCount(steps.length)} quer{steps.length === 1 ? "y" : "ies"} · {seconds}s</span>
        <ChevronDownIcon size={13} className={`shrink-0 transition-transform ${open ? "rotate-180" : ""}`} />
      </button>
      {open && <ol className="mt-2 space-y-2">{steps.map((s, i) => <StepRow key={i} index={i} step={s} />)}</ol>}
    </div>
  );
}

function StepRow({ index, step }: { index: number; step: AssistantStep }) {
  const [code, setCode] = useState(false);
  return (
    <li className="rounded-lg border border-line bg-white">
      <div className="flex flex-wrap items-center gap-2 px-3 py-2 text-xs">
        <span className="flex h-5 w-5 items-center justify-center rounded-full bg-subtle text-[10px] font-semibold text-ink-muted">{index + 1}</span>
        <span className="min-w-0 flex-1 font-medium text-ink">{step.purpose || "Query"}</span>
        <span className={step.error ? "text-tint-amber-ink" : "text-ink-faint"}>
          {step.error ? "failed, fixed and retried" : `${formatCount(step.row_count ?? 0)} row${step.row_count === 1 ? "" : "s"}${step.truncated ? " (first 200)" : ""}${step.ms != null ? ` · ${step.ms} ms` : ""}`}
        </span>
        <button type="button" onClick={() => setCode((v) => !v)} className="inline-flex items-center gap-1 font-medium text-accent hover:underline">
          <CodeIcon size={12} />{code ? "Hide code" : "Show code"}
        </button>
      </div>
      {step.error && <p className="border-t border-line px-3 py-1.5 text-xs text-tint-amber-ink">{step.error}</p>}
      {code && <pre className="overflow-x-auto rounded-b-lg border-t border-line bg-neutral-950 px-3 py-2.5 font-mono text-[11px] leading-5 text-neutral-100">{step.sql}</pre>}
    </li>
  );
}

const cellText = (v: string | number | boolean | null) => (v === null ? "" : typeof v === "number" ? v.toLocaleString("en-US", { maximumFractionDigits: 4 }) : String(v));

// The rows the last query returned: a table (first 10, then all kept), its SQL, and a CSV of these rows.
function DataBlock({ step, sourceNames, startOpen }: { step: AssistantStep; sourceNames: string[]; startOpen: boolean }) {
  const [open, setOpen] = useState(startOpen);
  const [all, setAll] = useState(false);
  const [code, setCode] = useState(false);
  const columns = step.columns ?? [];
  const rows = step.rows ?? [];
  const shown = all ? rows : rows.slice(0, 10);
  const numeric = columns.map((_, c) => rows.length > 0 && rows.every((r) => r[c] === null || typeof r[c] === "number"));
  const csv = () => {
    const esc = (v: string | number | boolean | null) => { const t = v === null ? "" : String(v); return /[",\n]/.test(t) ? `"${t.replace(/"/g, '""')}"` : t; };
    const blob = new Blob([[columns.map(esc).join(","), ...rows.map((r) => r.map(esc).join(","))].join("\n")], { type: "text/csv" });
    const a = document.createElement("a");
    a.href = URL.createObjectURL(blob);
    a.download = "ask-ai-result.csv";
    a.click();
    URL.revokeObjectURL(a.href);
  };
  const tool = "inline-flex items-center gap-1 rounded-md px-2 py-1 text-xs font-medium text-ink-muted transition-colors hover:bg-subtle hover:text-ink";
  return (
    <div className="overflow-hidden rounded-xl border border-line bg-white">
      <div className="flex flex-wrap items-center gap-1 border-b border-line bg-neutral-50/70 px-3 py-1.5">
        <button type="button" onClick={() => setOpen((v) => !v)} aria-expanded={open} className="flex min-w-0 flex-1 items-center gap-2 py-1 text-left text-xs">
          <TableIcon size={14} className="shrink-0 text-ink-muted" />
          <span className="font-semibold text-ink">Data</span>
          <span className="truncate text-ink-faint">{formatCount(step.row_count ?? rows.length)} row{(step.row_count ?? rows.length) === 1 ? "" : "s"}{sourceNames.length ? ` · from ${sourceNames.join(", ")}` : ""}</span>
          <ChevronDownIcon size={13} className={`shrink-0 text-ink-faint transition-transform ${open ? "rotate-180" : ""}`} />
        </button>
        {open && (<>
          <button type="button" onClick={() => setCode((v) => !v)} className={tool}><CodeIcon size={13} />{code ? "Hide code" : "Show code"}</button>
          <button type="button" onClick={csv} className={tool} title={`Download these ${rows.length} rows`}><DownloadIcon size={13} />CSV</button>
        </>)}
      </div>
      {open && (<>
        {code && <pre className="overflow-x-auto border-b border-line bg-neutral-950 px-3 py-2.5 font-mono text-[11px] leading-5 text-neutral-100">{step.sql}</pre>}
        {rows.length === 0 ? <p className="px-4 py-3 text-sm text-ink-muted">No rows.</p> : (
          <div className="max-h-96 overflow-auto">
            <table className="w-full border-collapse text-sm">
              <thead className="sticky top-0 bg-subtle">
                <tr>{columns.map((c, i) => <th key={c} className={`whitespace-nowrap border-b border-line px-3 py-2 bg-neutral-50 text-xs font-semibold text-ink-muted first-letter:uppercase ${numeric[i] ? "text-right" : "text-left"}`}>{c.replace(/_/g, " ")}</th>)}</tr>
              </thead>
              <tbody className="divide-y divide-neutral-100">
                {shown.map((r, ri) => (
                  <tr key={ri} className="hover:bg-subtle/60">
                    {columns.map((_, ci) => <td key={ci} className={`whitespace-nowrap px-3 py-1.5 ${numeric[ci] ? "tabular text-right" : ""}`}>{cellText(r[ci] ?? null)}</td>)}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
        {rows.length > 10 && (
          <button type="button" onClick={() => setAll((v) => !v)} className="w-full border-t border-line px-3 py-2 text-xs font-medium text-accent hover:bg-subtle">
            {all ? "Show fewer" : `Show all ${formatCount(rows.length)} rows${step.truncated || (step.row_count ?? 0) > rows.length ? " kept" : ""}`}
          </button>
        )}
      </>)}
    </div>
  );
}

// Copy, and whether the answer was right (a note can say what was wrong).
function AnswerActions({ message, onFeedback }: { message: AssistantMessage; onFeedback: (rating: "up" | "down" | "", note?: string) => Promise<void> }) {
  const notify = useToast();
  const [noting, setNoting] = useState(false);
  const [note, setNote] = useState("");
  const copy = async () => {
    try {
      await navigator.clipboard.writeText(message.content ?? "");
      notify("Answer copied.");
    } catch {
      notify("Could not copy.", "error");
    }
  };
  const icon = (active: boolean) => `rounded-md p-1.5 transition-colors ${active ? "bg-accent/10 text-accent" : "text-ink-faint hover:bg-subtle hover:text-ink"}`;
  return (
    <div>
      <div className="flex items-center gap-0.5">
        <button type="button" onClick={copy} className={icon(false)} aria-label="Copy the answer" title="Copy"><CopyIcon size={14} /></button>
        <span className="mx-1 h-4 w-px bg-line" aria-hidden />
        <button type="button" aria-label="Right answer" title="Right answer" aria-pressed={message.feedback === "up"}
                onClick={() => { setNoting(false); void onFeedback(message.feedback === "up" ? "" : "up"); }} className={icon(message.feedback === "up")}><ThumbUpIcon size={14} /></button>
        <button type="button" aria-label="Not right" title="Not right" aria-pressed={message.feedback === "down"}
                onClick={() => { if (message.feedback === "down") { void onFeedback(""); } else { setNoting(true); void onFeedback("down"); } }}
                className={icon(message.feedback === "down")}><ThumbDownIcon size={14} /></button>
        {message.feedback && <span className="ml-1.5 text-xs text-ink-faint">{message.feedback === "up" ? "Thanks — marked as right" : "Marked as not right"}</span>}
      </div>
      {noting && message.feedback === "down" && (
        <form onSubmit={(e) => { e.preventDefault(); void onFeedback("down", note).then(() => setNoting(false)); }} className="mt-2 flex max-w-xl gap-2">
          <input value={note} onChange={(e) => setNote(e.target.value)} maxLength={2000} placeholder="What was wrong? (optional)" aria-label="What was wrong"
                 className="h-8 flex-1 rounded-md border border-neutral-300 px-2.5 text-sm focus:border-accent focus:outline-none" />
          <Button size="sm" type="submit">Send</Button>
        </form>
      )}
    </div>
  );
}

// The question box: grows with the text (about eight lines at most); Enter sends, Shift + Enter makes a new line.
function Composer({ busy, onSend, placeholder, large = false }: { busy: boolean; onSend: (question: string) => Promise<boolean>; placeholder: string; large?: boolean }) {
  const [text, setText] = useState("");
  const box = useRef<HTMLTextAreaElement>(null);
  useEffect(() => {
    const el = box.current;
    if (!el) return;
    el.style.height = "auto";
    el.style.height = `${Math.min(el.scrollHeight, 200)}px`;
  }, [text]);
  async function submit() {
    const question = text.trim();
    if (!question || busy) return;
    if (await onSend(question)) setText("");
  }
  return (
    <form onSubmit={(e) => { e.preventDefault(); void submit(); }}
          className={`flex items-end gap-2 rounded-3xl border border-accent/25 bg-gradient-to-br from-white via-white to-tint-violet pl-5 pr-2 shadow-[0_4px_20px_rgba(59,114,224,0.14)] ring-4 ring-accent/5 transition focus-within:border-accent/50 focus-within:shadow-[0_6px_26px_rgba(59,114,224,0.22)] focus-within:ring-accent/10 ${large ? "py-3" : "py-2"}`}>
      <textarea ref={box} value={text} onChange={(e) => setText(e.target.value)} rows={large ? 2 : 1} maxLength={4000} aria-label="Your question"
                placeholder={busy ? "Working on the answer…" : placeholder} autoFocus={large}
                onKeyDown={(e) => { if (e.key === "Enter" && !e.shiftKey) { e.preventDefault(); void submit(); } }}
                className="max-h-[200px] flex-1 resize-none bg-transparent py-1.5 text-[15px] leading-6 text-ink placeholder:text-ink-faint focus:outline-none" />
      <button type="submit" disabled={busy || !text.trim()} aria-label="Send" title="Send (Enter)"
              className="mb-0.5 flex h-9 w-9 shrink-0 items-center justify-center rounded-full bg-gradient-to-br from-[#5b8def] to-accent-hover text-white shadow-md shadow-accent/30 transition hover:brightness-110 disabled:bg-none disabled:bg-tint-violet disabled:text-accent/50 disabled:shadow-none">
        {busy ? <Spinner className="h-4 w-4 border-white/40 border-t-white" /> : <SendIcon size={15} />}
      </button>
    </form>
  );
}
