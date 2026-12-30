import { useState } from "react";
import { api } from "../lib/api";
import { DocumentView } from "./DocumentView";
import { Editor } from "./Editor";
import { day, KINDS, money, type DocumentRow } from "./types";
import { Alert, Badge, useAction, useLoad } from "../lib/ui";

type Page = { items: DocumentRow[]; has_more: boolean };

/** `kind` is the tab: quotes, or invoices together with their credit notes. */
export function Documents({ base, kind, canWrite }: { base: string; kind: "quote" | "invoice"; canWrite: boolean }) {
  const [open, setOpen] = useState<string | null>(null);
  if (open === "new") return <Editor base={base} kind={kind} onSaved={setOpen} onCancel={() => setOpen(null)} />;
  if (open) return <DocumentView key={open} base={base} id={open} canWrite={canWrite} onOpen={setOpen} onClose={() => setOpen(null)} />;
  return <List base={base} kind={kind} canWrite={canWrite} onOpen={setOpen} />;
}

function List({ base, kind, canWrite, onOpen }: { base: string; kind: "quote" | "invoice"; canWrite: boolean; onOpen: (id: string) => void }) {
  const path = `${base}/documents?kind=${kind}${kind === "invoice" ? "&kind=credit_note" : ""}`;
  const { data, error } = useLoad<Page>(path);
  const [more, setMore] = useState<Page | null>(null);
  const { busy, error: moreError, run } = useAction();
  const items = [...(data?.items ?? []), ...(more?.items ?? [])];
  const quotes = kind === "quote";
  return (
    <>
      <div className="title-row"><h1>{quotes ? "Devis" : "Factures et avoirs"}</h1>{canWrite && <button className="primary" onClick={() => onOpen("new")}>{quotes ? "Nouveau devis" : "Nouvelle facture"}</button>}</div>
      <Alert>{error || moreError}</Alert>
      <section className="panel">
        <div className="table-wrap">
          <table>
            <thead><tr><th>Numéro</th><th>Client</th><th>Émission</th><th>{quotes ? "Validité" : "Échéance"}</th><th className="num">Total TTC</th>{!quotes && <th className="num">Reste à payer</th>}<th>Statut</th></tr></thead>
            <tbody>
              {items.map((d) => (
                <tr key={d.id}>
                  <td><button className="link-button" onClick={() => onOpen(d.id)}>{d.number ?? `${KINDS[d.kind]} (brouillon)`}</button></td>
                  <td>{d.customer_name}</td><td>{day(d.issue_date)}</td><td>{day(d.due_date)}</td>
                  <td className="num">{money(d.kind === "credit_note" ? -d.total_ttc : d.total_ttc)}</td>
                  {!quotes && <td className="num">{d.payment_status ? money(d.balance) : "—"}</td>}
                  <td><Badge doc={d} /></td>
                </tr>
              ))}
              {!items.length && <tr><td colSpan={7}>{data ? "Aucun document." : "Chargement…"}</td></tr>}
            </tbody>
          </table>
        </div>
        {(more ?? data)?.has_more && <button className="secondary" disabled={busy} onClick={() => run(async () => {
          const next = await api<Page>(`${path}&offset=${items.length}`);
          setMore({ items: [...(more?.items ?? []), ...next.items], has_more: next.has_more });
        })}>Afficher plus</button>}
      </section>
    </>
  );
}
