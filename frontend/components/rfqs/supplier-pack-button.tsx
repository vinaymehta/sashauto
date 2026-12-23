"use client";

import { useState } from "react";
import { api, ApiError } from "@/lib/api";
import { formatCount } from "@/lib/format";
import { DownloadIcon } from "@/components/icons";
import { useToast } from "@/components/toast";
import { Button } from "@/components/ui/button";
import { ConfirmDialog } from "@/components/ui/confirm-dialog";

type Check = { problems: string[]; files: number; left_out: number };

// The Supplier pack of one RFQ (Rfqs::SupplierPack): only the sanitised drawings, named <SASH PN>_<rev>.pdf. Checked by
// the server first: a part whose SASH PN is missing or a Deere number stops it, with the reasons shown here.
// The check, then the dialog (what is in it, or why it is not made): `start()` runs the check, `dialogs` must be
// rendered by the caller. A hook, so a menu item can start it and close (the dialogs stay mounted outside the menu).
export function useSupplierPack(rfqId: number) {
  const notify = useToast();
  const [checking, setChecking] = useState(false);
  const [check, setCheck] = useState<Check | null>(null);

  async function start() {
    setChecking(true);
    try {
      const res = await api.get<{ data: Check }>(`/api/rfqs/${rfqId}/supplier_pack/check`);
      setCheck(res.data);
    } catch (err) {
      notify(err instanceof ApiError ? err.message : "Could not check the Supplier pack.", "error");
    } finally {
      setChecking(false);
    }
  }

  // A file download (the API answers with the ZIP), not a page: a link clicked for the browser.
  function download() {
    setCheck(null);
    const link = document.createElement("a");
    link.href = `/api/rfqs/${rfqId}/supplier_pack`;
    link.download = "";
    link.click();
  }

  const blocked = (check?.problems.length ?? 0) > 0;
  const dialogs = (<>
    {check && blocked && (
      <ConfirmDialog title="Supplier pack not made" tone="primary" confirmLabel="Close" onConfirm={() => setCheck(null)} onCancel={() => setCheck(null)}>
        <p>Every part needs SASH&apos;s own SASH PN, never a Deere number. Correct these on the working sheet (or in Products), then try again:</p>
        <ul className="mt-2 list-disc space-y-1 pl-5">
          {check.problems.map((p) => <li key={p}>{p}</li>)}
        </ul>
      </ConfirmDialog>
    )}
    {check && !blocked && (
      <ConfirmDialog title="Download the Supplier pack?" tone="primary" confirmLabel="Download" onConfirm={download} onCancel={() => setCheck(null)}>
        <p>
          {formatCount(check.files)} sanitised drawing{check.files === 1 ? "" : "s"}, named by SASH PN. No Deere original, JD standard
          or working sheet is in it.
        </p>
        {check.left_out > 0 && (
          <p className="mt-2 text-ink-muted">
            {formatCount(check.left_out)} drawing{check.left_out === 1 ? " is" : "s are"} not sanitised yet (or not clean), so left out.
          </p>
        )}
      </ConfirmDialog>
    )}
  </>);
  return { start, checking, dialogs };
}

export function SupplierPackButton({ rfqId, size = "md" }: { rfqId: number; size?: "sm" | "md" }) {
  const pack = useSupplierPack(rfqId);
  return (
    <>
      <Button size={size} onClick={pack.start} disabled={pack.checking}
              title="Only the sanitised drawings, named by SASH PN: the one file that may go to a supplier">
        <DownloadIcon size={size === "sm" ? 14 : 15} className="text-ink-muted" />{pack.checking ? "Checking…" : "Supplier pack (.zip)"}
      </Button>
      {pack.dialogs}
    </>
  );
}
