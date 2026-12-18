"use client";

import { useState } from "react";
import type { Vendor, VendorProduct } from "@/lib/types";
import { formatCount, formatQty } from "@/lib/format";
import { RelatedLink } from "../orders/related-popover";
import { useApi, useDebounced } from "../use-api";
import { Alert } from "../ui/feedback";
import { SearchInput } from "../ui/search-input";
import { Skeleton } from "../ui/skeleton";
import { SortTh, type SortDirection } from "../ui/sort-header";
import { formatAmount } from "./price-format";
import { VendorDetails } from "./vendor-details-panel";
import { ColumnsMenu } from "../ui/columns-menu";
import { useTableColumns, type ColumnDef } from "../use-table-columns";

// The columns of the vendor's Parts table (Columns chooses and orders them per user); `sort`: the key the header sorts by.
const PART_COLUMNS: ColumnDef[] = [
  { key: "part_number", label: "Part Number", sort: "part_number" },
  { key: "description", label: "Description", sort: "description" },
  { key: "price", label: "Price per piece", sort: "price", align: "right" },
  { key: "moq", label: "MOQ (pcs)", sort: "moq", align: "right" },
  { key: "inventory", label: "Current Inventory", sort: "inventory", align: "right" },
];
// A cell's side padding: the first and last columns line up with the card's title.
const edgePad = (n: number, count: number) => (n === 0 || n === count - 1 ? "px-5" : "px-3");

// Vendor summary (opened from a vendor name link): the vendor's code, place of supply and part count, its parts with
// price per piece, MOQ and Current Inventory (a Part Number opens its Product summary in the same panel), then its
// contact, tax and address details. Read only; the vendor is edited on the Vendors page.
export function VendorSummaryPanel({ vendorId, uploadId }: { vendorId: number; uploadId?: number }) {
  const vendor = useApi<{ data: Vendor }>(`/api/vendors/${vendorId}`);
  const [search, setSearch] = useState("");
  const [sort, setSort] = useState<string>("part_number");
  const [direction, setDirection] = useState<SortDirection>("asc");
  const columns = useTableColumns("vendor_summary_parts", PART_COLUMNS);

  const toggleSort = (key: string) => {
    if (sort === key) setDirection((d) => (d === "asc" ? "desc" : "asc"));
    else {
      setSort(key);
      setDirection(key === "price" || key === "moq" || key === "inventory" ? "desc" : "asc");
    }
  };

  const q = useDebounced(search.trim());
  const parts = useApi<{ data: VendorProduct[] }>(`/api/vendors/${vendorId}/products`, { q });
  if (vendor.error) return <Alert title="Could not load the vendor">{vendor.error.message}</Alert>;
  if (!vendor.data) return <Skeleton className="h-96 w-full" />;
  const v = vendor.data.data;
  const items = parts.data?.data ?? [];
  const dash = <span className="text-ink-faint">—</span>;

  const sortedItems = (() => {
    return [...items].sort((a, b) => {
      let cmp = 0;
      if (sort === "part_number") cmp = a.part_number.localeCompare(b.part_number);
      else if (sort === "description") cmp = (a.description || "").localeCompare(b.description || "");
      else if (sort === "price") cmp = (Number(a.price_amount) || 0) - (Number(b.price_amount) || 0);
      else if (sort === "moq") cmp = (Number(a.moq) || 0) - (Number(b.moq) || 0);
      else if (sort === "inventory") cmp = (Number(a.available_qty) || 0) - (Number(b.available_qty) || 0);
      return direction === "desc" ? -cmp : cmp;
    });
  })();

  return (
    <div className="space-y-4">
      <section className="rounded-lg border border-line bg-gradient-to-br from-tint-violet/70 via-white to-white px-5 py-4 shadow-card">
        <h3 className="text-xl font-semibold tracking-tight text-ink">{v.name}</h3>
        <div className="mt-3 flex flex-wrap gap-2 text-xs">
          {([["Code", v.code || "—"], ["Place of supply", v.place_of_supply || "—"], ["Parts", formatCount(v.product_count)]] as [string, string][]).map(([label, value]) => (
            <span key={label} className="rounded-md bg-white px-2 py-1 text-ink-muted ring-1 ring-line">
              {label} <span className="font-semibold text-ink">{value}</span>
            </span>
          ))}
        </div>
      </section>

      <section className="overflow-hidden rounded-lg border border-line bg-white shadow-card">
        <div className="flex flex-wrap items-center justify-between gap-3 border-b border-neutral-100 px-5 py-3">
          <h3 className="text-sm font-semibold text-ink">Parts</h3>
          <div className="flex w-full flex-wrap items-center gap-1 sm:w-auto">
            <SearchInput label="Search parts" placeholder="Search part, SASH or vendor part" value={search} onSearch={setSearch} className="w-full sm:w-72" />
            <ColumnsMenu {...columns.menu} />
          </div>
        </div>
        {parts.error ? <div className="p-4"><Alert title="Could not load the parts">{parts.error.message}</Alert></div> : parts.loading && !parts.data ? (
          <Skeleton className="m-4 h-40" />
        ) : items.length === 0 ? (
          <p className="px-5 py-6 text-sm text-ink-muted">{q ? "No parts match." : "No parts yet."}</p>
        ) : (
          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <thead>
                <tr className="text-left text-2xs font-semibold uppercase tracking-wider text-ink-faint">
                  {columns.shown.map((c, n) => columns.head(c, (
                    <SortTh key={c.key} label={c.label} sortKey={c.sort!} align={c.align} sort={sort} direction={direction} onSort={toggleSort}
                            className={`${edgePad(n, columns.shown.length)} py-2 font-semibold ${c.align === "right" ? "text-right" : ""}`} />
                  )))}
                </tr>
              </thead>
              <tbody className="divide-y divide-neutral-100">
                {sortedItems.map((item) => (
                  <tr key={item.id} className="hover:bg-neutral-50">
                    {columns.shown.map((c, n) => {
                      const pad = `${edgePad(n, columns.shown.length)} py-2`;
                      switch (c.key) {
                        case "part_number": return <td key={c.key} className={pad}><RelatedLink kind="part" value={item.part_number} uploadId={uploadId} /></td>;
                        case "description": return <td key={c.key} className={`max-w-64 truncate ${pad} text-ink-muted`} title={item.description ?? undefined}>{item.description ?? dash}</td>;
                        case "price": return <td key={c.key} className={`${pad} text-right tabular font-medium text-ink`}>{formatAmount(item.price_amount, item.price_currency) ?? (item.price_text || dash)}</td>;
                        case "moq": return <td key={c.key} className={`${pad} text-right tabular`}>{item.moq !== null ? formatQty(item.moq) : dash}</td>;
                        default: return <td key={c.key} className={`${pad} text-right tabular`}>{item.available_qty !== null ? formatQty(item.available_qty) : dash}</td>;
                      }
                    })}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      <VendorDetails vendor={v} />
    </div>
  );
}
