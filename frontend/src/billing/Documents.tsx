import { useState } from "react";
import { api, type EntityAccess } from "../lib/api";
import { DocumentView } from "./DocumentView";
import { Editor } from "./Editor";
import { day, KINDS, money, type DocumentRow } from "./types";
import { Alert, Badge, useAction, useLoad } from "../lib/ui";

type Page = { items: DocumentRow[]; has_more: boolean };

type Props = { base: string; kind: "quote" | "invoice"; entity: string; entities: EntityAccess[]; writable: EntityAccess[]; projects: boolean; target?: string | null };

/** `kind` is the tab: quotes, or invoices together with their credit notes. `entity` is empty for all the entities. */
export function Documents(props: Props) {
  const { base, kind, entity, writable } = props;
  const [open, setOpen] = useState<string | null>(props.target ?? null);
  if (open === "new") return <Editor base={base} kind={kind} entities={writable.filter((e) => e.is_active && (!entity || e.id === entity))} onSaved={setOpen} onCancel={() => setOpen(null)} />;
  if (open) return <DocumentView key={open} base={base} id={open} entities={props.entities} writable={writable} projects={props.projects} onOpen={setOpen} onClose={() => setOpen(null)} />;
  return <List {...props} onOpen={setOpen} />;
}

function List({ base, kind, entity, entities, writable, onOpen }: Props & { onOpen: (id: string) => void }) {
  const canWrite = writable.some((e) => e.is_active && (!entity || e.id === entity));
  const showEntity = !entity && entities.length > 1;
  const path = `${base}/documents?kind=${kind}${kind === "invoice" ? "&kind=credit_note" : ""}${entity && `&entity_id=${entity}`}`;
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
            <thead><tr><th>Numéro</th>{showEntity && <th>Société</th>}<th>Client</th><th>Émission</th><th>{quotes ? "Validité" : "Échéance"}</th><th className="num">Total TTC</th>{!quotes && <th className="num">Reste à payer</th>}<th>Statut</th></tr></thead>
            <tbody>
              {items.map((d) => (
                <tr key={d.id}>
                  <td><button className="link-button" onClick={() => onOpen(d.id)}>{d.number ?? `${KINDS[d.kind]} (brouillon)`}</button></td>
                  {showEntity && <td>{entities.find((e) => e.id === d.entity_id)?.name}</td>}
                  <td>{d.customer_name}</td><td>{day(d.issue_date)}</td><td>{day(d.due_date)}</td>
                  <td className="num">{money(d.kind === "credit_note" ? -d.total_ttc : d.total_ttc)}</td>
                  {!quotes && <td className="num">{d.payment_status ? money(d.balance) : "—"}</td>}
                  <td><Badge doc={d} /></td>
                </tr>
              ))}
              {!items.length && <tr><td colSpan={8}>{data ? "Aucun document." : "Chargement…"}</td></tr>}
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
