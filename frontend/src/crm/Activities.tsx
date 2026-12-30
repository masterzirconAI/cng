import { useState } from "react";
import { day } from "../billing/types";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { today } from "../purchasing/types";
import { ACTIVITY_KINDS, type Activity, type ActivityKind, type Choices, type Person } from "./types";

type Form = { id?: string; kind: ActivityKind; subject: string; notes: string; due_on: string; assigned_to: string; customer_id: string; opportunity_id: string | null; lead_id: string | null; done: boolean };
export type About = { customer_id?: string; opportunity_id?: string; lead_id?: string };

const body = (a: Omit<Form, "id">) => ({
  kind: a.kind, subject: a.subject, notes: a.notes, due_on: a.due_on, done: a.done, assigned_to: a.assigned_to || null,
  customer_id: a.customer_id || null, opportunity_id: a.opportunity_id, lead_id: a.lead_id,
});
const pick = (a: Activity): Form => ({ ...a, customer_id: a.customer_id ?? "", assigned_to: a.assigned_to ?? "", done: !!a.done_at });
export const newActivity = (about: About, userId: string): Form => ({
  kind: "call", subject: "", notes: "", due_on: today(), assigned_to: userId, customer_id: about.customer_id ?? "", opportunity_id: about.opportunity_id ?? null, lead_id: about.lead_id ?? null, done: false,
});

/** `customers` is given when the activity is not yet about something. */
export function ActivityForm({ base, start, owners, customers, onDone, onCancel }: { base: string; start: Form; owners: Person[]; customers?: Choices["customers"]; onDone: () => void; onCancel: () => void }) {
  const [form, setForm] = useState(start);
  const { busy, error, run } = useAction();
  const set = (change: Partial<Form>) => setForm({ ...form, ...change });
  return (
    <form className="panel" onSubmit={(e) => { e.preventDefault(); run(async () => { await api(`${base}/crm/activities${form.id ? `/${form.id}` : ""}`, body(form), form.id ? "PUT" : "POST"); onDone(); }); }}>
      <h2>{form.id ? "Modifier l'activité" : "Nouvelle activité"}</h2>
      <Alert>{error}</Alert>
      <div className="fields">
        {customers && <Field label="Client"><select required value={form.customer_id} onChange={(e) => set({ customer_id: e.target.value })}><option value="">Sélectionner…</option>{customers.filter((c) => !c.archived).map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></Field>}
        <Field label="Type"><select value={form.kind} onChange={(e) => set({ kind: e.target.value as ActivityKind })}>{Object.entries(ACTIVITY_KINDS).map(([k, label]) => <option key={k} value={k}>{label}</option>)}</select></Field>
        <Field label="Objet"><input required maxLength={500} value={form.subject} onChange={(e) => set({ subject: e.target.value })} /></Field>
        <Field label="Date"><input type="date" required value={form.due_on} onChange={(e) => set({ due_on: e.target.value })} /></Field>
        <Field label="Confiée à"><select value={form.assigned_to} onChange={(e) => set({ assigned_to: e.target.value })}><option value="">Personne</option>{owners.map((o) => <option key={o.id} value={o.id}>{o.email}</option>)}</select></Field>
        <Field label="Notes" wide><textarea rows={2} maxLength={2000} value={form.notes} onChange={(e) => set({ notes: e.target.value })} /></Field>
      </div>
      <label className="check"><input type="checkbox" checked={form.done} onChange={(e) => set({ done: e.target.checked })} /> Déjà fait</label>
      <div className="actions"><button disabled={busy}>Enregistrer l'activité</button><button type="button" className="secondary" onClick={onCancel}>Annuler</button></div>
    </form>
  );
}

export function ActivityTable({ base, items, canWrite, showAbout, onEdit, onChange }: { base: string; items: Activity[]; canWrite: boolean; showAbout?: boolean; onEdit: (form: Form) => void; onChange: () => void }) {
  const { busy, error, run } = useAction();
  return (
    <>
      <Alert>{error}</Alert>
      <div className="table-wrap"><table>
        <thead><tr><th>Date</th><th>Activité</th>{showAbout && <th>Client ou prospect</th>}<th>Confiée à</th><th /></tr></thead>
        <tbody>
          {items.map((a) => <tr key={a.id}>
            <td>{day(a.due_on)}{a.is_late && <> <span className="status bad">En retard</span></>}{a.done_at && <> <span className="status good">Fait</span></>}</td>
            <td><b>{ACTIVITY_KINDS[a.kind]}</b> : {a.subject}{a.notes && <div className="muted text">{a.notes}</div>}</td>
            {showAbout && <td>{a.about}{a.opportunity && <div className="muted">{a.opportunity}</div>}</td>}
            <td>{a.assignee ?? "—"}</td>
            <td>{canWrite && <div className="row-actions">
              <button className="link-button" disabled={busy} aria-label={`${a.done_at ? "Rouvrir" : "Marquer comme fait"} : ${a.subject}`} onClick={() => run(async () => { await api(`${base}/crm/activities/${a.id}`, { ...body(pick(a)), done: !a.done_at }, "PUT"); onChange(); })}>{a.done_at ? "Rouvrir" : "Fait"}</button>
              <button className="link-button" aria-label={`Modifier : ${a.subject}`} onClick={() => onEdit(pick(a))}>Modifier</button></div>}</td>
          </tr>)}
          {!items.length && <tr><td colSpan={5}>Aucune activité.</td></tr>}
        </tbody>
      </table></div>
    </>
  );
}

export function Activities({ base, canWrite, userId }: { base: string; canWrite: boolean; userId: string }) {
  const { data, error, reload } = useLoad<{ items: Activity[] }>(`${base}/crm/activities`);
  const choices = useLoad<Choices>(`${base}/crm/choices`).data;
  const [mine, setMine] = useState(false);
  const [form, setForm] = useState<Form | null>(null);
  const done = () => { setForm(null); reload(); };
  return (
    <>
      <div className="title-row"><h1>Activités à faire</h1>{canWrite && choices && !form && <button className="primary" onClick={() => setForm(newActivity({}, userId))}>Nouvelle activité</button>}</div>
      <Alert>{error}</Alert>
      {form && choices && <ActivityForm key={form.id} base={base} start={form} owners={choices.owners} customers={form.id ? undefined : choices.customers} onDone={done} onCancel={() => setForm(null)} />}
      <section className="panel">
        <div className="filters"><label className="check"><input type="checkbox" checked={mine} onChange={(e) => setMine(e.target.checked)} /> Seulement les miennes</label></div>
        {data ? <ActivityTable base={base} showAbout canWrite={canWrite} items={data.items.filter((a) => !mine || a.is_mine)} onEdit={setForm} onChange={reload} /> : !error && <p>Chargement…</p>}
      </section>
    </>
  );
}
