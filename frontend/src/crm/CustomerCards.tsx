import { useState } from "react";
import { day, KINDS, money, statusLabel } from "../billing/types";
import { api, type EntityAccess } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { ActivityForm, ActivityTable, newActivity } from "./Activities";
import { newOpportunity, OpportunityForm, pick, StageBadge } from "./Opportunities";
import type { Choices, Contact, CustomerCard } from "./types";

type Props = { base: string; writable: EntityAccess[]; userId: string };

export function CustomerCards(props: Props) {
  const { data, error } = useLoad<Choices>(`${props.base}/crm/choices`);
  const [open, setOpen] = useState("");
  const [search, setSearch] = useState("");
  if (!data) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  if (open) return <Card {...props} id={open} choices={data} onClose={() => setOpen("")} />;
  const rows = data.customers.filter((c) => !c.archived && `${c.name} ${c.city}`.toLowerCase().includes(search.toLowerCase()));
  return (
    <>
      <h1>Relation client</h1>
      <section className="panel">
        <div className="filters"><input type="search" aria-label="Rechercher un client" placeholder="Rechercher…" value={search} onChange={(e) => setSearch(e.target.value)} /></div>
        <div className="table-wrap"><table>
          <thead><tr><th>Client</th><th>Ville</th></tr></thead>
          <tbody>{rows.map((c) => <tr key={c.id}><td><button className="link-button" onClick={() => setOpen(c.id)}>{c.name}</button></td><td>{c.city || "—"}</td></tr>)}
            {!rows.length && <tr><td colSpan={2}>Aucun client.</td></tr>}</tbody>
        </table></div>
      </section>
    </>
  );
}

type Editing = { contact: Partial<Contact> } | { opportunity: ReturnType<typeof newOpportunity> } | { activity: ReturnType<typeof newActivity> } | null;

function Card({ base, writable, userId, id, choices, onClose }: Props & { id: string; choices: Choices; onClose: () => void }) {
  const { data: c, error, reload } = useLoad<CustomerCard>(`${base}/crm/customers/${id}`);
  const [editing, setEditing] = useState<Editing>(null);
  if (!c) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  const active = writable.filter((e) => e.is_active);
  const start = (value: Editing) => { setEditing(value); window.scrollTo({ top: 0 }); };
  const done = () => { setEditing(null); reload(); }, cancel = () => setEditing(null);
  return (
    <>
      <button className="link-button back" onClick={onClose}>← Retour à la liste</button>
      <div className="title-row"><h1>{c.name}</h1>{c.can_manage && !editing && <div className="actions">
        <button className="primary" onClick={() => start({ activity: newActivity({ customer_id: id }, userId) })}>Nouvelle activité</button>
        {active.length > 0 && <button className="secondary" onClick={() => start({ opportunity: newOpportunity(active[0].id, userId, id) })}>Nouvelle opportunité</button>}
        <button className="secondary" onClick={() => start({ contact: {} })}>Nouveau contact</button></div>}</div>
      <Alert>{error}</Alert>
      {editing && "contact" in editing && <ContactForm path={`${base}/crm/customers/${id}/contacts`} start={editing.contact} onDone={done} onCancel={cancel} />}
      {editing && "opportunity" in editing && <OpportunityForm base={base} start={editing.opportunity} found={c.opportunities.find((o) => o.id === editing.opportunity.id)} writable={active} choices={choices} onDone={done} onCancel={cancel} />}
      {editing && "activity" in editing && <ActivityForm base={base} start={editing.activity} owners={choices.owners} onDone={done} onCancel={cancel} />}
      <section className="panel">
        <dl className="facts">
          <div><dt>Email</dt><dd>{c.email || "—"}</dd></div><div><dt>Téléphone</dt><dd>{c.phone || "—"}</dd></div>
          <div><dt>Adresse</dt><dd>{[c.address, `${c.postal_code} ${c.city}`.trim()].filter(Boolean).join(", ") || "—"}</dd></div><div><dt>SIREN</dt><dd>{c.siren || "—"}</dd></div>
        </dl>
      </section>
      <section className="panel"><h2>Contacts</h2><div className="table-wrap"><table>
        <thead><tr><th>Nom</th><th>Fonction</th><th>Email</th><th>Téléphone</th><th /></tr></thead>
        <tbody>{c.contacts.map((x) => <tr key={x.id}><td>{`${x.first_name} ${x.last_name}`.trim()}{!x.is_active && <> <span className="status neutral">Inactif</span></>}{x.notes && <div className="muted text">{x.notes}</div>}</td><td>{x.job_title || "—"}</td><td>{x.email || "—"}</td><td>{x.phone || "—"}</td>
          <td>{c.can_manage && <button className="link-button" aria-label={`Modifier : ${x.last_name}`} onClick={() => start({ contact: x })}>Modifier</button>}</td></tr>)}
          {!c.contacts.length && <tr><td colSpan={5}>Aucun contact.</td></tr>}</tbody>
      </table></div></section>
      <section className="panel"><h2>Opportunités</h2><div className="table-wrap"><table>
        <thead><tr><th>Affaire</th><th className="num">Montant HT</th><th>Étape</th></tr></thead>
        <tbody>{c.opportunities.map((o) => <tr key={o.id}><td>{o.can_manage ? <button className="link-button" onClick={() => start({ opportunity: pick(o) })}>{o.name}</button> : o.name}</td><td className="num">{money(o.expected_value)}</td><td><StageBadge stage={o.stage} /></td></tr>)}
          {!c.opportunities.length && <tr><td colSpan={3}>Aucune opportunité.</td></tr>}</tbody>
      </table></div></section>
      <section className="panel"><h2>Activités</h2><ActivityTable base={base} items={c.activities} canWrite={c.can_manage} onEdit={(activity) => start({ activity })} onChange={reload} /></section>
      {c.documents.length > 0 && <section className="panel"><h2>Devis et factures</h2><div className="table-wrap"><table>
        <thead><tr><th>Document</th><th>Date</th><th className="num">Total TTC</th><th>État</th></tr></thead>
        <tbody>{c.documents.map((d) => <tr key={d.id}><td>{KINDS[d.kind]} {d.number}</td><td>{day(d.issue_date)}</td><td className="num">{money(d.kind === "credit_note" ? -d.total_ttc : d.total_ttc)}</td><td>{statusLabel({ ...d, payment_status: null })[0]}</td></tr>)}</tbody>
      </table></div></section>}
    </>
  );
}

const FIELDS: [keyof Omit<Contact, "id" | "is_active" | "notes">, string, string][] = [["first_name", "Prénom", "text"], ["last_name", "Nom", "text"], ["job_title", "Fonction", "text"], ["email", "Email", "email"], ["phone", "Téléphone", "tel"]];
function ContactForm({ path, start, onDone, onCancel }: { path: string; start: Partial<Contact>; onDone: () => void; onCancel: () => void }) {
  const [{ id, ...form }, setForm] = useState({ first_name: "", last_name: "", job_title: "", email: "", phone: "", notes: "", is_active: true, ...start });
  const { busy, error, run } = useAction();
  const set = (change: Partial<Contact>) => setForm({ id, ...form, ...change });
  return (
    <form className="panel" onSubmit={(e) => { e.preventDefault(); run(async () => { await api(`${path}${id ? `/${id}` : ""}`, form, id ? "PUT" : "POST"); onDone(); }); }}>
      <h2>{id ? "Modifier le contact" : "Nouveau contact"}</h2>
      <Alert>{error}</Alert>
      <div className="fields">
        {FIELDS.map(([key, label, type]) => <Field key={key} label={label}><input type={type} required={key === "last_name"} value={form[key]} onChange={(e) => set({ [key]: e.target.value })} /></Field>)}
        <Field label="Notes" wide><textarea rows={2} maxLength={2000} value={form.notes} onChange={(e) => set({ notes: e.target.value })} /></Field>
      </div>
      {id && <label className="check"><input type="checkbox" checked={!form.is_active} onChange={(e) => set({ is_active: !e.target.checked })} /> Inactif</label>}
      <div className="actions"><button disabled={busy}>Enregistrer le contact</button><button type="button" className="secondary" onClick={onCancel}>Annuler</button></div>
    </form>
  );
}
