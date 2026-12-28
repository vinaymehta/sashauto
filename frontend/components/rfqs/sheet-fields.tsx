"use client";

import { useEffect, useState, type ReactNode } from "react";
import { formatDate, formatDateTime, formatQty } from "@/lib/format";
import type { RfqLine } from "@/lib/types";
import { PencilIcon, SearchIcon } from "@/components/icons";
import { InvoiceNumberLink } from "@/components/invoices/invoice-number-link";
import { Button } from "@/components/ui/button";
import { Field, Input, Select, Textarea } from "@/components/ui/field";
import { FormSection } from "@/components/ui/form-section";
import { Sheet } from "@/components/ui/sheet";
import { useApi } from "@/components/use-api";
import type { SuppliersData } from "./supplier-sender";
import { VendorPicker } from "./vendor-picker";

// The working sheet's cells from the client feedback of 25 Dec 2026: the weight with its source (point 1), the
// supplier's price (2a), the internal comment (2e) and our current invoice rate (point 5). All internal: none of them is
// in anything sent to a supplier.

const CURRENCIES = ["USD", "EUR", "CAD", "GBP", "AUD", "BRL", "INR", "MXN", "ZAR"];
const WEIGHT_UNITS: NonNullable<RfqLine["weight_unit"]>[] = ["kg", "g", "lb", "oz"];
// "28 Dec, 14:05" (IST), as the Online price column shows its lookup time.
const shortDateTime = (iso: string) => new Date(iso).toLocaleString("en-GB", { day: "2-digit", month: "short", hour: "2-digit", minute: "2-digit", hour12: false, timeZone: "Asia/Kolkata" });
const input = "h-9 w-full rounded-md border border-neutral-300 bg-white px-2.5 text-sm";

// Under the weight: its source, a link to the page when there is one ("shop.deere.com ↗"); a typed weight also says who
// typed it and when ("Entered by Name, 28 Dec 14:05").
export function WeightSource({ line }: { line: RfqLine }) {
  if (!line.weight) return null;
  // "shop.deere.com" reads "Deere shop" (shorter, so the narrow column never breaks it mid-word).
  const source = line.weight_source === "shop.deere.com" ? "Deere shop" : line.weight_source ?? "—";
  return (<>
    <span className="block text-xs text-ink-muted">
      {line.weight_url
        ? <a href={line.weight_url} target="_blank" rel="noopener noreferrer" title={`Open the source: ${line.weight_url}`}
             className="font-medium break-words text-accent hover:underline">{source} ↗</a>
        : source}
    </span>
    {line.weight_entered_by && line.weight_at && (
      <span className="mt-0.5 block text-2xs text-ink-faint" title={`Typed in by ${line.weight_entered_by}, ${formatDateTime(line.weight_at)} (IST)`}>
        Entered by {line.weight_entered_by}, {shortDateTime(line.weight_at)}
      </span>
    )}
  </>);
}

// Typing a part's weight (point 1) when the Deere shop has none (or to correct it): the number, its unit, the website it
// came from and the link to the page. Blank weight (Remove weight) takes it off; the next Deere shop lookup may fill it.
export function WeightSheet({ line, onClose, onSave }: { line: RfqLine; onClose: () => void; onSave: (body: object, done: string) => void }) {
  const [weight, setWeight] = useState(line.weight ?? "");
  const [unit, setUnit] = useState<string>(line.weight_unit ?? "kg");
  const [source, setSource] = useState(line.weight_source ?? "");
  const [url, setUrl] = useState(line.weight_url ?? "");
  const n = Number(weight.trim().replace(/,/g, ""));
  const badNumber = weight.trim() !== "" && (!Number.isFinite(n) || n <= 0);
  const ready = weight.trim() !== "" && !badNumber && source.trim() !== "";
  const fromShop = !!line.weight && !line.weight_entered_by;
  return (
    <Sheet open onClose={onClose} title={`Weight · ${line.part_number}`} icon={<PencilIcon size={18} />}
           description="The weight of one piece, with the website it came from and the link, so anyone can check it."
           footer={<>
             {line.weight && <Button variant="ghost" className="mr-auto" onClick={() => onSave({ weight: "" }, `${line.part_number}: weight removed.`)}>Remove weight</Button>}
             <Button variant="ghost" onClick={onClose}>Cancel</Button>
             <Button variant="primary" disabled={!ready}
                     onClick={() => onSave({ weight, weight_unit: unit, weight_source: source, weight_url: url }, `${line.part_number}: weight ${weight} ${unit} saved.`)}>Save weight</Button>
           </>}>
      <div className="space-y-4 text-sm">
        {fromShop && (
          <p className="rounded-lg border border-line bg-subtle px-4 py-3 text-ink-muted">
            Now from the Deere shop lookup{line.weight_at ? ` (${formatDateTime(line.weight_at)})` : ""}. Saving makes it a typed weight, which the lookup no longer changes.
          </p>
        )}
        <div className="grid grid-cols-[1fr_7rem] gap-3">
          <label className="space-y-1"><span className="block font-medium">Weight (1 piece)</span>
            <input value={weight} onChange={(e) => setWeight(e.target.value)} inputMode="decimal" aria-invalid={badNumber || undefined} placeholder="e.g. 1.2"
                   className={`${input} tabular ${badNumber ? "border-dec" : ""}`} /></label>
          <label className="space-y-1"><span className="block font-medium">Unit</span>
            <select value={unit} onChange={(e) => setUnit(e.target.value)} className={input}>
              {WEIGHT_UNITS.map((u) => <option key={u}>{u}</option>)}
            </select></label>
        </div>
        {badNumber && <p className="text-xs text-dec">A number more than 0.</p>}
        <label className="block space-y-1"><span className="block font-medium">Website</span>
          <input value={source} onChange={(e) => setSource(e.target.value)} maxLength={100} className={input} placeholder="e.g. shop.deere.com, partstree.com" /></label>
        <label className="block space-y-1"><span className="block font-medium">Link <span className="font-normal text-ink-muted">(the page with the weight)</span></span>
          <input value={url} onChange={(e) => setUrl(e.target.value)} maxLength={1000} inputMode="url" className={input} placeholder="https://…" /></label>
        {line.weight_entered_by && line.weight_at && <p className="text-xs text-ink-muted">Last saved {formatDateTime(line.weight_at)} by {line.weight_entered_by}.</p>}
      </div>
    </Sheet>
  );
}

// Our current rate (point 5): the part's price on the latest SASH invoice, with the customer and the invoice (it opens
// in a window) and its date. Shown even when a Price is typed; never goes to a supplier.
export function InvoiceRate({ rate, part }: { rate: RfqLine["invoice_rate"]; part: string | null }) {
  if (!rate) return <span className="text-xs text-ink-faint" title="No SASH invoice lists this part">Not invoiced</span>;
  return (<>
    <span className="tabular block font-medium text-ink">{Number(rate.price).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 4 })}</span>
    <span className="block text-xs text-ink-muted">{rate.customer}</span>
    <span className="block text-xs text-ink-muted"><InvoiceNumberLink number={rate.invoice} kind={rate.kind} part={part ?? undefined} /></span>
    {rate.invoice_date && <span className="block text-xs text-ink-muted">{formatDate(rate.invoice_date)}</span>}
  </>);
}

// The part's quote fields, edited in side panels opened from the sheet. Each column opens its own panel (28 Dec 2026):
// MOQ, Price (with our invoice rate beside it), Tooling cost, Supplier price (the supplier the Price is based on — a
// searchable list of our vendors, those the part was sent to first — and the price that supplier quoted, with its
// currency) and Comment. The row's Edit opens them all in one panel (`all`). Save sends only what changed, in one request.
// All internal: none of it is in anything sent to a supplier.
export type QuoteField = "moq" | "price" | "supplier" | "supplier_price" | "tooling" | "comment";
type Panel = "moq" | "price" | "tooling" | "supplier" | "comment";
const PANEL_OF: Record<QuoteField, Panel> = { moq: "moq", price: "price", tooling: "tooling", supplier: "supplier", supplier_price: "supplier", comment: "comment" };
// Each column's panel: its title, the line under it, and the fields Remove clears.
const PANELS: Record<Panel, { title: string; noun: string; description: string; clears: string[] }> = {
  moq: { title: "MOQ", noun: "MOQ", description: "SASH's minimum order quantity for Deere. Internal: never goes to a supplier.", clears: ["sash_moq"] },
  price: { title: "Price", noun: "price", description: "What SASH quotes Deere for one piece, in USD. Internal: never goes to a supplier.", clears: ["sash_price"] },
  tooling: { title: "Tooling cost", noun: "tooling cost", description: "SASH's one-time tooling cost for this part. Internal: never goes to a supplier.", clears: ["sash_tooling_cost"] },
  supplier: { title: "Supplier price", noun: "supplier price", description: "The supplier the Price is based on, and the price that supplier quoted for one piece.", clears: ["supplier_price"] },
  comment: { title: "Comment", noun: "comment", description: "Internal note on this part. Never goes to a supplier.", clears: ["internal_comment"] },
};

const numberProblem = (text: string) => {
  const t = text.trim();
  if (!t) return null;
  const n = Number(t.replace(/,/g, ""));
  return Number.isFinite(n) && n >= 0 ? null : "A number of 0 or more (blank clears it).";
};

export function QuoteSheet({ rfqId, line, focus, all = false, onClose, onSave }: {
  rfqId: number; line: RfqLine; focus: QuoteField; all?: boolean; onClose: () => void; onSave: (body: object, done: string) => Promise<boolean>;
}) {
  const panel = PANEL_OF[focus];
  const show = (p: Panel) => all || panel === p;
  const { data } = useApi<SuppliersData>(show("supplier") ? `/api/rfqs/${rfqId}/suppliers` : null, { only: "vendors" });
  const [moq, setMoq] = useState(line.sash_moq ?? "");
  const [price, setPrice] = useState(line.sash_price ?? "");
  const [tooling, setTooling] = useState(line.sash_tooling_cost ?? "");
  const [vendorId, setVendorId] = useState<number | null>(line.quoted_vendor_id);
  const [supplierPrice, setSupplierPrice] = useState(line.supplier_price ?? "");
  const [currency, setCurrency] = useState(line.supplier_price_currency ?? "USD");
  const [comment, setComment] = useState(line.internal_comment ?? "");
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    const el = document.getElementById(`quote-${focus}`);
    el?.focus();
    if (el instanceof HTMLInputElement) el.select();
  }, [focus]);

  const vendors = data?.data.vendors ?? [];
  const sentIds = new Set((line.supplier_sends ?? []).map((s) => s.vendor_id));
  const sent = [...new Map((line.supplier_sends ?? []).map((s) => [s.vendor_id, vendors.find((v) => v.id === s.vendor_id) ?? { id: s.vendor_id, name: s.vendor_name, code: null }])).values()];
  const others = vendors.filter((v) => !sentIds.has(v.id));
  const vendorName = vendorId == null ? null
    : vendors.find((v) => v.id === vendorId)?.name ?? (vendorId === line.quoted_vendor_id ? line.quoted_vendor_name : null) ?? `Vendor ${vendorId}`;

  const problems = { moq: numberProblem(moq), price: numberProblem(price), tooling: numberProblem(tooling), supplier_price: numberProblem(supplierPrice) };
  const body: Record<string, string> = {};
  if (moq.trim() !== (line.sash_moq ?? "")) body.sash_moq = moq.trim();
  if (price.trim() !== (line.sash_price ?? "")) body.sash_price = price.trim();
  if (tooling.trim() !== (line.sash_tooling_cost ?? "")) body.sash_tooling_cost = tooling.trim();
  if (vendorId !== line.quoted_vendor_id) body.quoted_vendor_id = vendorId?.toString() ?? "";
  if (supplierPrice.trim() !== (line.supplier_price ?? "") || (supplierPrice.trim() !== "" && currency !== (line.supplier_price_currency ?? "USD"))) {
    body.supplier_price = supplierPrice.trim();
    body.supplier_price_currency = currency;
  }
  if (comment.trim() !== (line.internal_comment ?? "")) body.internal_comment = comment;
  const changed = Object.keys(body).length > 0;
  const bad = Object.values(problems).some(Boolean);
  const meta = PANELS[panel];
  const title = all ? "Quote" : meta.title;
  // Remove, on one column's panel: what the column now holds is taken off (blank), as on the Online price panel.
  const current: Record<string, string | null> = { sash_moq: line.sash_moq, sash_price: line.sash_price, sash_tooling_cost: line.sash_tooling_cost,
    supplier_price: line.supplier_price, internal_comment: line.internal_comment };
  const removable = !all && meta.clears.some((k) => current[k]);

  async function submit(payload: Record<string, string>, done: string) {
    if (saving) return;
    setSaving(true);
    await onSave(payload, done);
    setSaving(false);
  }
  const save = () => { if (changed && !bad) void submit(body, `${line.part_number}: ${all ? "quote" : meta.noun} saved.`); };

  const who = (name: string | null, at: string | null) => (at ? `Last saved ${formatDateTime(at)} by ${name ?? "—"}.` : undefined);
  // On Edit (all), each part in its own card; on one column's panel, just its fields.
  const part = (p: Panel, children: ReactNode) => all
    ? <FormSection title={PANELS[p].title} description={PANELS[p].description}>{children}</FormSection>
    : <div className="space-y-4">{children}</div>;
  const sashWho = who(line.sash_entered_by, line.sash_entered_at);
  const numberField = (id: "moq" | "price" | "tooling", label: string, value: string, set: (v: string) => void, placeholder: string) => (
    <Field label={label} htmlFor={`quote-${id}`} error={problems[id]}>
      <Input id={`quote-${id}`} value={value} onChange={(e) => set(e.target.value)} inputMode="decimal" invalid={!!problems[id]} className="tabular w-full" placeholder={placeholder} />
    </Field>
  );
  return (
    <Sheet open onClose={onClose} title={`${title} · ${line.part_number}`} icon={<PencilIcon size={18} />}
           description={all ? <>{line.description}{line.eau ? ` · EAU ${formatQty(line.eau)}` : ""}</> : meta.description}
           footer={<>
             {removable
               ? <Button variant="ghost" className="mr-auto" disabled={saving}
                         onClick={() => void submit(Object.fromEntries(meta.clears.map((k) => [k, ""])), `${line.part_number}: ${meta.noun} removed.`)}>Remove {meta.noun}</Button>
               : <span className="mr-auto text-xs text-ink-muted">{changed ? "Not saved yet" : "No changes"}</span>}
             <Button variant="ghost" onClick={onClose}>Cancel</Button>
             <Button variant="primary" disabled={!changed || bad || saving} onClick={save}>{saving ? "Saving…" : all ? "Save" : `Save ${meta.noun}`}</Button>
           </>}>
      <form className="space-y-4 text-sm" onSubmit={(e) => { e.preventDefault(); save(); }}>
        {!all && <p className="text-ink-muted">{line.description}{line.eau ? ` · EAU ${formatQty(line.eau)}` : ""}</p>}
        {show("moq") && part("moq", <>
          {numberField("moq", "MOQ", moq, setMoq, "e.g. 500")}
          {!all && sashWho && <p className="text-xs text-ink-muted">{sashWho}</p>}
        </>)}
        {show("price") && part("price", <>
          {numberField("price", "Price (USD, 1 piece)", price, setPrice, "e.g. 6.01")}
          {!all && sashWho && <p className="text-xs text-ink-muted">{sashWho}</p>}
          {line.invoice_rate && (
            <p className="rounded-lg border border-line bg-subtle px-3 py-2 text-xs text-ink-muted">
              Invoice rate: <b className="tabular text-ink">{formatQty(line.invoice_rate.price)}</b> · {line.invoice_rate.customer}
              {line.invoice_rate.invoice_date ? ` · ${formatDate(line.invoice_rate.invoice_date)}` : ""}
            </p>
          )}
          {line.online_price && (
            <p className="rounded-lg border border-line bg-subtle px-3 py-2 text-xs text-ink-muted">
              Online price: <b className="tabular text-ink">{formatQty(line.online_price)} {line.price_currency ?? "USD"}</b>
            </p>
          )}
        </>)}
        {show("tooling") && part("tooling", <>
          {numberField("tooling", "Tooling cost (USD)", tooling, setTooling, "e.g. 1200")}
          {!all && sashWho && <p className="text-xs text-ink-muted">{sashWho}</p>}
        </>)}
        {all && sashWho && <p className="text-xs text-ink-muted">{sashWho}</p>}
        {show("supplier") && part("supplier", <>
          <Field label="Supplier" htmlFor="quote-supplier" optional>
            <VendorPicker sections={[{ label: sent.length > 0 ? "Sent to" : undefined, vendors: sent }, { label: sent.length > 0 ? "All vendors" : undefined, vendors: others }]}
                          selectedId={vendorId} onPick={(v) => setVendorId(v)} onClear={() => setVendorId(null)} clearLabel="No supplier (clear)"
                          ariaLabel={`Supplier of the price of ${line.part_number}`} title="Search our vendors by name or code"
                          triggerId="quote-supplier"
                          triggerClassName="flex h-9 w-full items-center gap-2 rounded-md border border-neutral-300 bg-white px-2.5 text-left text-sm hover:border-neutral-400 focus:border-accent focus:outline-none focus:ring-2 focus:ring-accent/20"
                          trigger={<>
                            <span className={`min-w-0 flex-1 truncate ${vendorName ? "text-ink" : "text-ink-faint"}`}>{vendorName ?? "Search our vendors…"}</span>
                            <SearchIcon size={13} className="shrink-0 text-ink-faint" />
                          </>} />
          </Field>
          <div className="grid grid-cols-[1fr_8rem] gap-4 [&>*]:min-w-0">
            <Field label="Supplier price (1 piece)" htmlFor="quote-supplier_price" error={problems.supplier_price}>
              <Input id="quote-supplier_price" value={supplierPrice} onChange={(e) => setSupplierPrice(e.target.value)} inputMode="decimal"
                     invalid={!!problems.supplier_price} className="tabular w-full" placeholder="e.g. 4.20" />
            </Field>
            <Field label="Currency" htmlFor="quote-currency">
              <Select id="quote-currency" value={currency} onChange={(e) => setCurrency(e.target.value)} className="w-full">
                {CURRENCIES.map((c) => <option key={c}>{c}</option>)}
              </Select>
            </Field>
          </div>
          {who(line.supplier_price_by, line.supplier_price_at) && <p className="text-xs text-ink-muted">{who(line.supplier_price_by, line.supplier_price_at)}</p>}
        </>)}
        {show("comment") && part("comment", (
          <Field label="Comment" htmlFor="quote-comment" optional hint={who(line.internal_comment_by, line.internal_comment_at)}>
            <Textarea id="quote-comment" value={comment} onChange={(e) => setComment(e.target.value)} maxLength={2000} rows={all ? 4 : 8} className="w-full" placeholder="e.g. Ask for a second sample" />
          </Field>
        ))}
      </form>
    </Sheet>
  );
}
