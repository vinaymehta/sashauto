"use client";

import { useRef } from "react";
import { PrintIcon } from "../icons";
import { ViewerWindow } from "./viewer-window";

// In-app PDF viewer: the document on a white page in the viewers' window. Print opens the browser's print dialog for
// the document; `downloadUrl` adds a Download button.
export function PdfViewer({ url, title, downloadUrl, onClose }: { url: string; title: string; downloadUrl?: string; onClose: () => void }) {
  const frame = useRef<HTMLIFrameElement>(null);
  // The browser's own PDF toolbar and side panel are hidden so only the page shows.
  const src = `${url}${url.includes("#") ? "&" : "#"}toolbar=0&navpanes=0&view=FitH`;

  return (
    <ViewerWindow title={title} sizeKey="pdf-viewer-size" defaultWidth={896} downloadUrl={downloadUrl} onClose={onClose}
      actions={
        <button type="button" onClick={() => { frame.current?.contentWindow?.focus(); frame.current?.contentWindow?.print(); }}
                className="inline-flex h-8 items-center gap-1.5 rounded-md px-2.5 text-sm font-medium text-ink-muted hover:bg-subtle hover:text-ink">
          <PrintIcon size={15} />Print
        </button>
      }>
      <iframe ref={frame} src={src} title={title} className="min-h-0 w-full flex-1 bg-neutral-100" />
    </ViewerWindow>
  );
}
