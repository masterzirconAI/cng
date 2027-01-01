import { useState, type FormEvent } from "react";
import { day as date } from "../billing/types";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { Decide } from "../people/common";
import { today } from "../purchasing/types";

type Request = {
  id: string; title: string; detail: string; circuit: string; author: string | null; status: keyof typeof STATUSES; created_at: string; step: number; steps: string[]; can_decide: boolean;
  waiting_for: string[] | null; decisions: { step: string; person: string | null; for: string | null; approved: boolean; comment: string; at: string }[];
};
type Overview = { manages: boolean; waiting: Request[]; others: Request[]; mine: Request[]; decided: Request[] };
const STATUSES = { pending: ["En attente", "info"], approved: ["Validée", ""], rejected: ["Refusée", "bad"], cancelled: ["Annulée", "neutral"] } as const;
const day = (d: string) => new Date(d).toLocaleDateString("fr-FR");

/** Requests that follow a circuit of the company. The others are decided in their own module. */
export function Approvals({ base, target }: { base: string; target: string | null }) {
  const path = `${base}/approvals`;
  const { data, error, reload } = useLoad<Overview>(path);
  const list = (title: string, items: Request[], empty: string) => (
    <section className="panel" aria-label={title}>
      <h2>{title}</h2>
      {!items.length && <p className="muted">{empty}</p>}
      <ul className="talk">{items.map((r) => <Line key={r.id} request={r} path={path} open={r.id === target} onDone={reload} />)}</ul>
    </section>
  );
  return (
    <>
      <h1>Validations</h1>
      <p className="muted">Les demandes qui suivent un circuit de validation de votre entreprise.</p>
      <Alert>{error}</Alert>
      {!data && !error && <p>Chargement…</p>}
      {data && <>
        {list("À valider", data.waiting, "Rien n'attend votre décision.")}
        {!!data.others.length && list("En attente d'une autre personne", data.others, "")}
        {list("Vos demandes", data.mine.filter((r) => !r.can_decide), "Aucune de vos demandes ne suit un circuit.")}
        {!!data.decided.length && list("Déjà traitées par vous", data.decided, "")}
        <Delegations path={`${path}/delegations`} onDone={reload} />
      </>}
    </>
  );
}

function Line({ request: r, path, open, onDone }: { request: Request; path: string; open: boolean; onDone: () => void }) {
  const [label, tone] = STATUSES[r.status];
  return (
    <li>
      <div className="title-row"><b>{r.title}</b><span className={`status ${tone}`}>{label}</span></div>
      <p className="text">{r.detail}</p>
      <p className="muted">{r.author ?? "Compte supprimé"}, le {day(r.created_at)}. {r.status === "pending" && <>Étape {r.step} sur {r.steps.length} : {r.steps[r.step - 1]}{!r.can_decide && r.waiting_for && `, attend ${r.waiting_for.join(" ou ")}`}.</>}</p>
      {r.can_decide && <Decide path={`${path}/requests/${r.id}`} subject={r.title} onDone={onDone} />}
      <details open={open || undefined}><summary>Étapes</summary>
        <ol className="entries">{r.steps.map((s, i) => { const d = r.decisions[i]; return <li key={i}>{s}{d && ` : ${d.approved ? "validé" : "refusé"} par ${d.person ?? "un compte supprimé"}${d.for ? `, à la place de ${d.for},` : ""} le ${day(d.at)}`}{d?.comment && `. ${d.comment}`}</li>; })}</ol>
      </details>
    </li>
  );
}

type Delegations = { me: string; manages: boolean; people: { id: string; name: string }[]; items: { id: string; from: string; to: string; starts_on: string; ends_on: string }[] };

/** Someone else takes the decisions while a person is away. */
function Delegations({ path, onDone }: { path: string; onDone: () => void }) {
  const { data, error, reload } = useLoad<Delegations>(path);
  const [adding, setAdding] = useState(false);
  const { busy, error: actionError, run } = useAction();
  if (!data) return <Alert>{error}</Alert>;
  const name = (id: string) => (id === data.me ? "vous" : data.people.find((p) => p.id === id)?.name ?? "un ancien compte");
  const act = (action: () => Promise<unknown>) => run(async () => { await action(); setAdding(false); reload(); onDone(); });
  const submit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    const f = new FormData(event.currentTarget);
    act(() => api(path, { from_user_id: f.get("from") || null, to_user_id: f.get("to"), starts_on: f.get("starts_on"), ends_on: f.get("ends_on") }));
  };
  return (
    <section className="panel" aria-label="Remplacements">
      <h2>Remplacements</h2>
      <p className="muted">Pendant une absence, une autre personne peut valider à votre place : circuits, congés, temps, frais et achats. Elle ne valide jamais ses propres demandes. Pour les achats, elle doit déjà pouvoir les consulter.</p>
      <Alert>{error || actionError}</Alert>
      <ul className="entries">{data.items.map((d) => <li key={d.id}>Du {date(d.starts_on)} au {date(d.ends_on)} : <b>{name(d.to)}</b> à la place de <b>{name(d.from)}</b>{d.starts_on <= today() && <> <span className="status">En cours</span></>} <button className="link-button" disabled={busy} aria-label={`Arrêter le remplacement du ${date(d.starts_on)} au ${date(d.ends_on)}`} onClick={() => act(() => api(`${path}/${d.id}`, undefined, "DELETE"))}>Arrêter</button></li>)}</ul>
      {!data.items.length && <p className="muted">Aucun remplacement prévu.</p>}
      {!adding ? <div className="actions"><button className="secondary" onClick={() => setAdding(true)}>Prévoir un remplacement</button></div> : (
        <form onSubmit={submit}>
          <div className="fields">
            {data.manages && <Field label="Personne absente"><select name="from"><option value="">Moi</option>{data.people.filter((p) => p.id !== data.me).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></Field>}
            <Field label="Remplacée par"><select name="to" required><option value="">Choisir…</option>{data.people.filter((p) => data.manages || p.id !== data.me).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></Field>
            <Field label="Premier jour"><input type="date" name="starts_on" required defaultValue={today()} /></Field>
            <Field label="Dernier jour"><input type="date" name="ends_on" required min={today()} /></Field>
          </div>
          <div className="actions"><button disabled={busy}>Enregistrer le remplacement</button><button type="button" className="secondary" onClick={() => setAdding(false)}>Annuler</button></div>
        </form>
      )}
    </section>
  );
}
