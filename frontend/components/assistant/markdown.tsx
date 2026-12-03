import { Fragment, type ReactNode } from "react";

// The small part of Markdown the AI assistant answers in: headings, paragraphs, bullet / numbered lists, tables, **bold**,
// *italic* and `code`. Rendered as React elements (never as HTML), so text from the data cannot inject markup.
export function Markdown({ text }: { text: string }) {
  const lines = text.replace(/\r\n/g, "\n").split("\n");
  const blocks: ReactNode[] = [];
  let i = 0;
  while (i < lines.length) {
    const line = lines[i];
    if (!line.trim()) { i++; continue; }

    // Table: a | row followed by a |---| separator.
    if (line.trim().startsWith("|") && /^\s*\|?\s*:?-{2,}/.test(lines[i + 1] ?? "")) {
      const head = cells(line);
      const rows: string[][] = [];
      i += 2;
      while (i < lines.length && lines[i].trim().startsWith("|")) rows.push(cells(lines[i++]));
      const numeric = head.map((_, c) => rows.length > 0 && rows.every((r) => /^-?[\d,.]+%?$|^—?$/.test((r[c] ?? "").trim())));
      blocks.push(
        <div key={blocks.length} className="my-2 overflow-x-auto rounded-lg border border-line bg-white">
          <table className="w-full border-collapse text-sm">
            <thead><tr>{head.map((h, c) => <th key={c} className={`whitespace-nowrap border-b border-line bg-neutral-50 px-3 py-2 text-xs font-semibold text-ink-muted ${numeric[c] ? "text-right" : "text-left"}`}>{inline(h)}</th>)}</tr></thead>
            <tbody className="divide-y divide-neutral-100">
              {rows.map((r, ri) => <tr key={ri}>{head.map((_, c) => <td key={c} className={`px-3 py-1.5 align-top ${numeric[c] ? "tabular text-right" : ""}`}>{inline(r[c] ?? "")}</td>)}</tr>)}
            </tbody>
          </table>
        </div>,
      );
      continue;
    }

    const heading = /^(#{1,4})\s+(.*)$/.exec(line);
    if (heading) {
      blocks.push(<p key={blocks.length} className={`mt-3 mb-1 font-semibold text-ink ${heading[1].length <= 2 ? "text-base" : "text-sm"}`}>{inline(heading[2])}</p>);
      i++;
      continue;
    }

    const bullet = /^\s*[-*•]\s+/;
    const numbered = /^\s*\d+[.)]\s+/;
    if (bullet.test(line) || numbered.test(line)) {
      const ordered = numbered.test(line);
      const items: string[] = [];
      while (i < lines.length && (ordered ? numbered : bullet).test(lines[i])) items.push(lines[i++].replace(ordered ? numbered : bullet, ""));
      const List = ordered ? "ol" : "ul";
      blocks.push(
        <List key={blocks.length} className={`my-1.5 space-y-0.5 pl-5 ${ordered ? "list-decimal" : "list-disc"}`}>
          {items.map((item, k) => <li key={k}>{inline(item)}</li>)}
        </List>,
      );
      continue;
    }

    const para: string[] = [];
    while (i < lines.length && lines[i].trim() && !lines[i].trim().startsWith("|") && !/^#{1,4}\s/.test(lines[i]) && !bullet.test(lines[i]) && !numbered.test(lines[i])) para.push(lines[i++]);
    blocks.push(<p key={blocks.length} className="my-1.5">{para.map((p, k) => <Fragment key={k}>{k > 0 && <br />}{inline(p)}</Fragment>)}</p>);
  }
  return <div className="text-[15px] leading-7 text-ink">{blocks}</div>;
}

function cells(row: string) {
  return row.trim().replace(/^\|/, "").replace(/\|$/, "").split("|").map((c) => c.trim());
}

// **bold**, *italic* and `code` inside a line.
function inline(text: string): ReactNode[] {
  const out: ReactNode[] = [];
  const pattern = /(\*\*[^*]+\*\*|`[^`]+`|\*[^*\s][^*]*\*)/g;
  let last = 0;
  for (const match of text.matchAll(pattern)) {
    const at = match.index ?? 0;
    if (at > last) out.push(text.slice(last, at));
    const token = match[0];
    if (token.startsWith("**")) out.push(<strong key={at} className="font-semibold">{token.slice(2, -2)}</strong>);
    else if (token.startsWith("`")) out.push(<code key={at} className="rounded bg-subtle px-1 py-0.5 text-[0.85em]">{token.slice(1, -1)}</code>);
    else out.push(<em key={at}>{token.slice(1, -1)}</em>);
    last = at + token.length;
  }
  if (last < text.length) out.push(text.slice(last));
  return out;
}
