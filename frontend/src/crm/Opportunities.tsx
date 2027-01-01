import { useState } from "react";
import { day, decimal, money, percent, statusLabel } from "../billing/types";
import { api, type EntityAccess } from "../lib/api";
import { Alert, Field, useAction, useLoad, useTarget } from "../lib/ui";
import { STAGES, type Choices, type Opportunity, type Stage } from "./types";

export type Form = {
  id?: string; entity_id: string; customer_id: string; name: string; stage: Stage; expected_value: string; probability: string; expected_close: string; owner_user_id: string; lost_reason: string; notes: string;
};
const OPEN: Stage[] = ["qualification", "proposal", "negotiation"];
export const StageBadge = ({ stage }: { stage: Stage }) => <span className={`status ${STAGES[stage][1]}`}>{STAGES[stage][0]}</span>;
export const newOpportunity = (entity: string, userId: string, customer = ""): Form => ({
  entity_id: entity, customer_id: customer, name: "", stage: "qualification", expected_value: "", probability: "20", expected_close: "", owner_user_id: userId, lost_reason: "", notes: "",
});
export const pick = (o: Opportunity): Form => ({
  id: o.id, entity_id: o.entity_id, customer_id: o.customer_id, name: o.name, stage: o.stage, expected_value: String(o.expected_value).replace(".", ","), probability: String(o.probability),
  expected_close: o.expected_close ?? "", owner_user_id: o.owner_user_id ?? "", lost_reason: o.lost_reason, notes: o.notes,
});

export function OpportunityForm({ base, start, found, writable, choices, onDone, onCancel }: {
  base: string; start: Form; found?: Opportunity; writable: EntityAccess[]; choices: Choices; onDone: () => void; onCancel: () => void;
}) {
  const [form, setForm] = useState(start);
  const [quoted, setQuoted] = useState(false);
  const { busy, error, run } = useAction();
  const set = (change: Partial<Form>) => setForm({ ...form, ...change });
  const save = async () => {
    const { id, ...f } = form;
    await api(`${base}/crm/opportunities${id ? `/${id}` : ""}`, {
      ...f, expected_value: decimal(f.expected_value) || "0", probability: decimal(f.probability) || "0", expected_close: f.expected_close || null, owner_user_id: f.owner_user_id || null,
    }, id ? "PUT" : "POST");
  };
  const changed = JSON.stringify(form) !== JSON.stringify(start);
  const closed = form.stage === "won" || form.stage === "lost";
  return (
    <form className="panel" onSubmit={(e) => { e.preventDefault(); run(async () => { await save(); onDone(); }); }}>
      <h2>{form.id ? "Opportunité" : "Nouvelle opportunité"}</h2>
      <Alert>{error}</Alert>
      {quoted && <div className="notice banner" role="status">Un brouillon de devis est prêt dans Finance, onglet Devis.</div>}
      <div className="fields">
        <Field label="Nom de l'affaire"><input required maxLength={500} value={form.name} onChange={(e) => set({ name: e.target.value })} /></Field>
        <Field label="Client"><select required value={form.customer_id} onChange={(e) => set({ customer_id: e.target.value })}><option value="">Sélectionner…</option>{choices.customers.filter((c) => !c.archived || c.id === form.customer_id).map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></Field>
        {!form.id && writable.length > 1 && <Field label="Société"><select value={form.entity_id} onChange={(e) => set({ entity_id: e.target.value })}>{writable.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}</select></Field>}
        <Field label="Montant HT estimé (€)"><input inputMode="decimal" value={form.expected_value} onChange={(e) => set({ expected_value: e.target.value })} /></Field>
        <Field label="Étape"><select value={form.stage} onChange={(e) => { const stage = e.target.value as Stage; set({ stage, probability: String(STAGES[stage][2]) }); }}>{Object.entries(STAGES).map(([k, [label]]) => <option key={k} value={k}>{label}</option>)}</select></Field>
        {!closed && <Field label="Probabilité (%)"><input required inputMode="decimal" value={form.probability} onChange={(e) => set({ probability: e.target.value })} /></Field>}
        {form.stage === "lost" && <Field label="Raison de la perte"><input required maxLength={2000} value={form.lost_reason} onChange={(e) => set({ lost_reason: e.target.value })} /></Field>}
        <Field label="Signature espérée"><input type="date" value={form.expected_close} onChange={(e) => set({ expected_close: e.target.value })} /></Field>
        <Field label="Suivie par"><select value={form.owner_user_id} onChange={(e) => set({ owner_user_id: e.target.value })}><option value="">Personne</option>{choices.owners.map((o) => <option key={o.id} value={o.id}>{o.email}</option>)}</select></Field>
        <Field label="Notes" wide><textarea rows={3} maxLength={2000} value={form.notes} onChange={(e) => set({ notes: e.target.value })} /></Field>
      </div>
      {!!found?.quotes.length && <ul className="entries">{found.quotes.map((q) => <li key={q.id}>Devis {q.number ?? "(brouillon)"} : {money(q.total_ht)} HT, {statusLabel({ kind: "quote", status: q.status, payment_status: null })[0].toLowerCase()}</li>)}</ul>}
      <div className="actions">
        <button disabled={busy}>Enregistrer</button>
        {found?.can_quote && !quoted && <button type="button" className="secondary" disabled={busy || changed} title={changed ? "Enregistrez d'abord vos changements" : undefined} onClick={() => run(async () => { await api(`${base}/crm/opportunities/${found.id}/quote`, {}); setQuoted(true); })}>Créer un devis</button>}
        <button type="button" className="secondary" onClick={quoted ? onDone : onCancel}>{quoted ? "Fermer" : "Annuler"}</button>
      </div>
    </form>
  );
}

export function Opportunities({ base, entities, writable, userId, target }: { base: string; entities: EntityAccess[]; writable: EntityAccess[]; userId: string; target?: string | null }) {
  const { data, error, reload } = useLoad<{ items: Opportunity[] }>(`${base}/crm/opportunities`);
  const choices = useLoad<Choices>(`${base}/crm/choices`).data;
  const [form, setForm] = useState<Form | null>(null);
  const [owner, setOwner] = useState("");
  useTarget(target, data?.items, (o) => { if (o.can_manage) setForm(pick(o)); });
  const done = () => { setForm(null); reload(); };
  if (!data) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  const items = data.items.filter((o) => !owner || o.owner_user_id === owner);
  const open = items.filter((o) => OPEN.includes(o.stage)), closed = items.filter((o) => o.closed_at).sort((a, b) => b.closed_at!.localeCompare(a.closed_at!));
  const sum = (list: Opportunity[]) => list.reduce((total, o) => total + o.expected_value, 0);
  const won = closed.filter((o) => o.stage === "won").length;
  const canOpen = writable.some((e) => e.is_active);
  const edit = (o: Opportunity) => { setForm(pick(o)); window.scrollTo({ top: 0 }); };
  const title = (o: Opportunity) => o.can_manage && choices ? <button className="link-button" onClick={() => edit(o)}>{o.name}</button> : <b>{o.name}</b>;
  return (
    <>
      <div className="title-row"><h1>Opportunités</h1>{canOpen && choices && !form && <button className="primary" onClick={() => setForm(newOpportunity(writable.find((e) => e.is_active)!.id, userId))}>Nouvelle opportunité</button>}</div>
      <Alert>{error}</Alert>
      {form && choices && <OpportunityForm key={form.id} base={base} start={form} found={data.items.find((o) => o.id === form.id)} writable={writable.filter((e) => e.is_active)} choices={choices} onDone={done} onCancel={() => setForm(null)} />}
      <div className="metrics">
        <article className="metric"><span>Affaires en cours</span><strong>{money(sum(open))}</strong><small>{open.length} opportunité{open.length > 1 && "s"}</small></article>
        <article className="metric"><span>Montant probable</span><strong>{money(open.reduce((total, o) => total + (o.expected_value * o.probability) / 100, 0))}</strong><small>selon la probabilité de chacune</small></article>
        <article className="metric"><span>Affaires gagnées</span><strong>{closed.length ? percent(Math.round((won / closed.length) * 100)) : "—"}</strong><small>{won} sur {closed.length} closes</small></article>
      </div>
      {choices && choices.owners.length > 1 && <div className="filters"><select aria-label="Suivie par" value={owner} onChange={(e) => setOwner(e.target.value)}><option value="">Suivies par tout le monde</option>{choices.owners.map((o) => <option key={o.id} value={o.id}>{o.email}</option>)}</select></div>}
      <div className="board">
        {OPEN.map((stage) => { const list = open.filter((o) => o.stage === stage); return (
          <section key={stage} className="panel" aria-label={STAGES[stage][0]}>
            <h2>{STAGES[stage][0]}</h2><p className="muted">{list.length} · {money(sum(list))}</p>
            {list.map((o) => <article key={o.id} className="deal">{title(o)}<div>{o.customer}</div><div>{money(o.expected_value)} · {percent(o.probability)}</div>
              <div className="muted">{[o.expected_close && `Pour le ${day(o.expected_close)}`, o.owner, entities.length > 1 && entities.find((e) => e.id === o.entity_id)?.name].filter(Boolean).join(" · ")}</div></article>)}
          </section>); })}
      </div>
      {closed.length > 0 && <section className="panel"><h2>Closes</h2><div className="table-wrap"><table>
        <thead><tr><th>Affaire</th><th>Client</th><th className="num">Montant HT</th><th>Résultat</th></tr></thead>
        <tbody>{closed.map((o) => <tr key={o.id}><td>{title(o)}</td><td>{o.customer}</td><td className="num">{money(o.expected_value)}</td><td><StageBadge stage={o.stage} />{o.lost_reason && <div className="muted">{o.lost_reason}</div>}</td></tr>)}</tbody>
      </table></div></section>}
    </>
  );
}
