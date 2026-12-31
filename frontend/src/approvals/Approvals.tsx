import { Decide } from "../people/common";
import { Alert, useLoad } from "../lib/ui";

type Request = {
  id: string; title: string; detail: string; circuit: string; author: string | null; status: keyof typeof STATUSES; created_at: string; step: number; steps: string[]; can_decide: boolean;
  waiting_for: string[] | null; decisions: { step: string; person: string | null; approved: boolean; comment: string; at: string }[];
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
        <ol className="entries">{r.steps.map((s, i) => { const d = r.decisions[i]; return <li key={i}>{s}{d && ` : ${d.approved ? "validé" : "refusé"} par ${d.person ?? "un compte supprimé"} le ${day(d.at)}`}{d?.comment && `. ${d.comment}`}</li>; })}</ol>
      </details>
    </li>
  );
}
