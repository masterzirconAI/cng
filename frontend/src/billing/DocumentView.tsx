import { useState, type FormEvent } from "react";
import { api, download, type EntityAccess } from "../lib/api";
import { ProjectLink } from "../projects/ProjectLink";
import { Editor } from "./Editor";
import { DocumentMails } from "./Mails";
import { day, decimal, KINDS, METHODS, money, percent, type Document } from "./types";
import { Alert, Badge, Field, useAction, useLoad } from "../lib/ui";

const today = () => new Date().toLocaleDateString("sv-SE");

export function DocumentView({ base, id, entities, writable, projects, onOpen, onClose }: {
  base: string; id: string; entities: EntityAccess[]; writable: EntityAccess[]; projects: boolean; onOpen: (id: string) => void; onClose: () => void;
}) {
  const path = `${base}/documents/${id}`;
  const { data: doc, error, reload } = useLoad<Document>(path);
  const [editing, setEditing] = useState(false);
  const [confirming, setConfirming] = useState(false);
  const { busy, error: actionError, run } = useAction();

  if (!doc) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  const canWrite = writable.some((e) => e.id === doc.entity_id);
  if (editing) return <Editor base={base} kind={doc.kind} document={doc} entities={entities.filter((e) => e.id === doc.entity_id)} onSaved={() => { setEditing(false); reload(); }} onCancel={() => setEditing(false)} />;

  const act = (action: () => Promise<unknown>) => run(async () => { await action(); reload(); });
  const openNew = (step: string) => run(async () => onOpen((await api<{ id: string }>(`${path}/${step}`, {})).id));
  const draft = doc.status === "draft";
  const invoiced = doc.kind === "quote" && doc.related.length > 0;

  return (
    <>
      <button className="link-button back" onClick={onClose}>← Retour à la liste</button>
      <div className="title-row">
        <h1>{KINDS[doc.kind]} {doc.number ?? "(brouillon)"} <Badge doc={doc} /></h1>
        <div className="actions">
          {!draft && <button className="primary" disabled={busy} onClick={() => run(() => download(`${path}/pdf`, `${doc.number}.pdf`))}>Télécharger le PDF</button>}
          {!draft && doc.kind !== "quote" && !doc.einvoice_obstacle && <button className="secondary" disabled={busy} onClick={() => run(() => download(`${path}/xml`, `${doc.number}.xml`))}>Télécharger le XML</button>}
          {canWrite && draft && <>
            <button className="primary" disabled={busy} onClick={() => setConfirming(true)}>Émettre</button>
            <button className="secondary" onClick={() => setEditing(true)}>Modifier</button>
            <button className="secondary" disabled={busy} onClick={() => run(async () => { await api(path, undefined, "DELETE"); onClose(); })}>Supprimer</button>
          </>}
          {canWrite && doc.kind === "quote" && !draft && !invoiced && <>
            {doc.status !== "refused" && <button className="primary" disabled={busy} onClick={() => openNew("invoice")}>Facturer</button>}
            {doc.status !== "accepted" && <button className="secondary" disabled={busy} onClick={() => act(() => api(`${path}/answer`, { accepted: true }))}>Accepté</button>}
            {doc.status !== "refused" && <button className="secondary" disabled={busy} onClick={() => act(() => api(`${path}/answer`, { accepted: false }))}>Refusé</button>}
          </>}
          {canWrite && doc.kind === "invoice" && !draft && doc.credited < doc.total_ttc && <button className="secondary" disabled={busy} onClick={() => openNew("credit-note")}>Créer un avoir</button>}
        </div>
      </div>
      <Alert>{actionError}</Alert>
      {confirming && draft && (
        <div className="banner notice" role="alertdialog" aria-label="Confirmer l'émission">
          <p>Le document recevra son numéro définitif et ne pourra plus être modifié ni supprimé.</p>
          <div className="actions">
            <button className="primary" disabled={busy} onClick={() => act(async () => { try { await api(`${path}/issue`, {}); } finally { setConfirming(false); } })}>Confirmer l'émission</button>
            <button className="secondary" onClick={() => setConfirming(false)}>Annuler</button>
          </div>
        </div>
      )}
      {projects && <ProjectLink base={base.replace(/\/billing$/, "")} kind="document" id={doc.id} name={doc.number ?? "ce brouillon"} />}
      <section className="panel">
        <dl className="facts">
          {entities.length > 1 && <div><dt>Société</dt><dd>{entities.find((e) => e.id === doc.entity_id)?.name}</dd></div>}
          <div><dt>Client</dt><dd>{doc.customer_name}</dd></div>
          <div><dt>Émission</dt><dd>{day(doc.issue_date)}</dd></div>
          {doc.kind !== "credit_note" && <div><dt>{doc.kind === "quote" ? "Valable jusqu'au" : "Échéance"}</dt><dd>{day(doc.due_date)}</dd></div>}
          {doc.source_id && <div><dt>{doc.kind === "invoice" ? "Devis" : "Facture"}</dt><dd><button className="link-button" onClick={() => onOpen(doc.source_id!)}>{doc.source_number}</button></dd></div>}
          {doc.related.map((r) => <div key={r.id}><dt>{KINDS[r.kind]}</dt><dd><button className="link-button" onClick={() => onOpen(r.id)}>{r.number ?? "Brouillon"} ({money(r.total_ttc)})</button></dd></div>)}
        </dl>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Désignation</th><th className="num">Quantité</th><th className="num">Prix HT</th><th className="num">Remise</th><th className="num">TVA</th><th className="num">Total HT</th></tr></thead>
            <tbody>
              {doc.lines.map((l) => <tr key={l.id}><td className="text">{l.description}</td><td className="num">{Number(l.quantity).toLocaleString("fr-FR")} {l.unit}</td><td className="num">{money(Number(l.unit_price))}</td><td className="num">{Number(l.discount_percent) ? percent(l.discount_percent) : ""}</td><td className="num">{percent(l.vat_rate)}</td><td className="num">{money(l.total_ht)}</td></tr>)}
              {!doc.lines.length && <tr><td colSpan={6}>Aucune ligne.</td></tr>}
            </tbody>
          </table>
        </div>
        <p className="total">{money(doc.total_ht)} HT · TVA {money(doc.total_vat)} · <b>{money(doc.total_ttc)} TTC</b></p>
        {doc.notes && <p className="text">{doc.notes}</p>}
        {!draft && doc.kind !== "quote" && <p className="muted">{doc.einvoice_obstacle ?? "Le PDF contient les données de la facture électronique, au format Factur-X."}</p>}
      </section>
      {!draft && <DocumentMails key={doc.balance} path={path} doc={doc} canWrite={canWrite} />}
      {doc.kind === "invoice" && !draft && <Payments base={base} path={path} doc={doc} canWrite={canWrite} onChange={reload} />}
    </>
  );
}

function Payments({ base, path, doc, canWrite, onChange }: { base: string; path: string; doc: Document; canWrite: boolean; onChange: () => void }) {
  const [form, setForm] = useState({ amount: "", paid_on: today(), method: "transfer", reference: "" });
  const { busy, error, run } = useAction();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      await api(`${path}/payments`, { ...form, amount: decimal(form.amount) });
      setForm({ ...form, amount: "", reference: "" });
      onChange();
    });
  };
  return (
    <section className="panel">
      <div className="title-row"><h2>Paiements</h2><b>{doc.balance < 0 ? `À rembourser : ${money(-doc.balance)}` : `Reste à payer : ${money(doc.balance)}`}</b></div>
      <Alert>{error}</Alert>
      {doc.payments.length > 0 && <div className="table-wrap"><table>
        <thead><tr><th>Date</th><th>Moyen</th><th>Référence</th><th className="num">Montant</th><th /></tr></thead>
        <tbody>{doc.payments.map((p) => (
          <tr key={p.id} className={p.voided_at ? "voided" : ""}><td>{day(p.paid_on)}</td><td>{METHODS[p.method]}</td><td>{p.reference || "—"}</td><td className="num">{money(p.amount)}</td>
            <td>{p.voided_at ? "Annulé" : canWrite && <button className="link-button" disabled={busy} onClick={() => run(async () => { await api(`${base}/payments/${p.id}`, undefined, "DELETE"); onChange(); })}>Annuler ce paiement</button>}</td></tr>
        ))}</tbody>
      </table></div>}
      {canWrite && doc.balance > 0 && (
        <form onSubmit={submit}>
          <div className="fields">
            <Field label="Montant (€)"><input required inputMode="decimal" value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} placeholder={String(doc.balance).replace(".", ",")} /></Field>
            <Field label="Date"><input type="date" required max={today()} value={form.paid_on} onChange={(e) => setForm({ ...form, paid_on: e.target.value })} /></Field>
            <Field label="Moyen"><select value={form.method} onChange={(e) => setForm({ ...form, method: e.target.value })}>{Object.entries(METHODS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>
            <Field label="Référence"><input value={form.reference} onChange={(e) => setForm({ ...form, reference: e.target.value })} /></Field>
          </div>
          <div className="actions"><button disabled={busy}>Enregistrer le paiement</button></div>
        </form>
      )}
    </section>
  );
}
