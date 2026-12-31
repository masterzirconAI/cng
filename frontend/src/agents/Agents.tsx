import { useEffect, useState } from "react";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { euros, STATUSES } from "./labels";

type Status = keyof typeof STATUSES;
type Schedule = { id: string; agent_id: string; agent: string; question: string; frequency: string; hour: number; next_run_at: string; is_active: boolean };
type Overview = {
  refusal: string | null; agents: { id: string; name: string; purpose: string; available: boolean }[];
  runs: { id: string; agent: string; status: Status; question: string; created_at: string; scheduled: boolean; pending: number }[]; schedules: Schedule[];
  usage: { budget: number; paid_allowed: boolean; people: { name: string | null; runs: number; tokens: number; cost: number }[] } | null;
};
type Source = { n: number; readable: boolean; document_id?: string; title?: string; page?: number | null; heading?: string; passage?: string };
type Run = {
  sources: Source[]; doubts: { uncited?: boolean; figures?: string[] };
  id: string; agent_id: string; agent: string; status: Status; question: string; answer: string | null; error: string | null; model: string | null; provider: string | null;
  history: { question: string; answer: string }[]; steps: { kind: string; agent: string | null; name: string; ok: boolean; cost: number }[];
  proposals: { id: string; summary: string; status: keyof typeof PROPOSALS; message: string | null }[];
};
const PROPOSALS = { pending: "Attend votre accord", running: "En cours", done: "Fait", refused: "Refusée", failed: "Échec" };
const FREQUENCIES = { daily: "Tous les jours", weekly: "Tous les lundis", monthly: "Le premier du mois" };
const when = (d: string) => new Date(d).toLocaleString("fr-FR", { dateStyle: "short", timeStyle: "short" });
const Badge = ({ status }: { status: Status }) => <span className={`status ${STATUSES[status][1]}`}>{STATUSES[status][0]}</span>;

export function Agents({ base, target }: { base: string; target: string | null }) {
  const [open, setOpen] = useState(target);
  return open ? <Exchange key={open} path={`${base}/ai`} company={base.split("/").pop()!} id={open} onOpen={setOpen} /> : <Home path={`${base}/ai`} onOpen={setOpen} />;
}

function Home({ path, onOpen }: { path: string; onOpen: (id: string) => void }) {
  const { data, error, reload } = useLoad<Overview>(path);
  const [agent, setAgent] = useState("");
  const [question, setQuestion] = useState("");
  const { busy, error: askError, run } = useAction();
  const chosen = data?.agents.find((a) => a.id === agent) ?? data?.agents.find((a) => a.available) ?? data?.agents[0];
  return (
    <>
      <h1>Agents IA</h1>
      <p className="muted">Un agent voit seulement ce que vous pouvez voir. Il ne modifie rien sans votre accord.</p>
      <Alert>{error || askError}</Alert>
      {!data && !error && <p>Chargement…</p>}
      {data?.refusal && <div className="notice banner">{data.refusal}</div>}
      {data && !data.refusal && !chosen && <div className="notice banner">CNG n'a pas encore ouvert d'agent.</div>}
      {data && !data.refusal && chosen && (
        <form className="panel" onSubmit={(e) => { e.preventDefault(); run(async () => onOpen((await api<{ id: string }>(`${path}/runs`, { agent_id: chosen.id, question })).id)); }}>
          <h2>Poser une question</h2>
          <Field label="Agent"><select value={chosen.id} onChange={(e) => setAgent(e.target.value)}>{data.agents.map((a) => <option key={a.id} value={a.id}>{a.name}{!a.available && " (indisponible)"}</option>)}</select></Field>
          <p className="muted">{chosen.purpose}{!chosen.available && " Aucun modèle ne peut répondre pour le moment : le budget ou le quota est atteint, ou CNG n'a pas activé de modèle."}</p>
          <Field label="Votre question"><textarea required maxLength={4000} rows={3} value={question} onChange={(e) => setQuestion(e.target.value)} /></Field>
          <div className="actions"><button disabled={busy || !chosen.available}>Envoyer</button></div>
        </form>
      )}
      {data && <>
        <section className="panel" aria-label="Vos échanges">
          <h2>Vos échanges</h2>
          <p className="muted">Vous êtes la seule personne à pouvoir les lire.</p>
          <div className="table-wrap"><table>
            <thead><tr><th>Question</th><th>Agent</th><th>Date</th><th>État</th></tr></thead>
            <tbody>
              {data.runs.map((r) => <tr key={r.id}><td className="text"><button className="link-button" onClick={() => onOpen(r.id)}>{r.question}</button></td><td>{r.agent}</td>
                <td>{when(r.created_at)}{r.scheduled && <small className="sub muted">Planifiée</small>}</td><td><Badge status={r.status} />{!!r.pending && <small className="sub">{r.pending} à approuver</small>}</td></tr>)}
              {!data.runs.length && <tr><td colSpan={4}>Aucun échange pour le moment.</td></tr>}
            </tbody>
          </table></div>
        </section>
        <Schedules path={path} data={data} onChange={reload} />
        {data.usage && <section className="panel" aria-label="Usage de l'entreprise">
          <h2>Usage de l'entreprise ce mois-ci</h2>
          <p className="muted">{data.usage.paid_allowed ? `Budget : ${euros(data.usage.budget)}. Vous pouvez le changer dans Réglages.` : "Seuls les modèles gratuits sont autorisés par CNG."}</p>
          <div className="table-wrap"><table>
            <thead><tr><th>Personne</th><th className="num">Demandes</th><th className="num">Jetons</th><th className="num">Coût</th></tr></thead>
            <tbody>
              {data.usage.people.map((p) => <tr key={p.name}><td>{p.name ?? "Compte supprimé"}</td><td className="num">{p.runs}</td><td className="num">{p.tokens.toLocaleString("fr-FR")}</td><td className="num">{euros(p.cost)}</td></tr>)}
              {!data.usage.people.length && <tr><td colSpan={4}>Aucune demande ce mois-ci.</td></tr>}
            </tbody>
          </table></div>
        </section>}
      </>}
    </>
  );
}

function Schedules({ path, data, onChange }: { path: string; data: Overview; onChange: () => void }) {
  const [form, setForm] = useState<Partial<Schedule> | null>(null);
  const { busy, error, run } = useAction();
  const set = (change: Partial<Schedule>) => setForm({ ...form, ...change });
  const save = (s: Partial<Schedule>) => run(async () => {
    const { id, agent_id, question, frequency, hour, is_active } = s;
    await api(`${path}/schedules${id ? `/${id}` : ""}`, { agent_id, question, frequency, hour, is_active }, id ? "PUT" : "POST");
    setForm(null);
    onChange();
  });
  if (!data.schedules.length && (data.refusal || !data.agents.length)) return null;
  return (
    <section className="panel" aria-label="Demandes planifiées">
      <div className="title-row"><h2>Demandes planifiées</h2>{!form && !data.refusal && !!data.agents.length && <button className="secondary" onClick={() => setForm({ agent_id: data.agents[0].id, question: "", frequency: "weekly", hour: 8, is_active: true })}>Planifier une demande</button>}</div>
      <Alert>{error}</Alert>
      {form && <form onSubmit={(e) => { e.preventDefault(); save(form); }} aria-label="Demande planifiée">
        <div className="fields">
          <Field label="Agent à interroger"><select value={form.agent_id} onChange={(e) => set({ agent_id: e.target.value })}>{data.agents.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></Field>
          <Field label="Fréquence"><select value={form.frequency} onChange={(e) => set({ frequency: e.target.value })}>{Object.entries(FREQUENCIES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>
          <Field label="Heure (Paris)"><select value={form.hour} onChange={(e) => set({ hour: Number(e.target.value) })}>{Array.from({ length: 24 }, (_, h) => <option key={h} value={h}>{h} h</option>)}</select></Field>
          <Field label="Demande" wide><textarea required maxLength={4000} rows={2} value={form.question} onChange={(e) => set({ question: e.target.value })} /></Field>
        </div>
        <div className="actions"><button disabled={busy}>Enregistrer</button><button type="button" className="secondary" onClick={() => setForm(null)}>Annuler</button></div>
      </form>}
      <p className="muted">Vous recevez une notification quand la réponse est prête.</p>
      {!!data.schedules.length && <div className="table-wrap"><table>
        <thead><tr><th>Demande</th><th>Agent</th><th>Fréquence</th><th>Prochaine fois</th><th /></tr></thead>
        <tbody>{data.schedules.map((s) => <tr key={s.id}><td className="text">{s.question}</td><td>{s.agent}</td><td>{FREQUENCIES[s.frequency as "daily"]} à {s.hour} h</td><td>{s.is_active ? when(s.next_run_at) : "En pause"}</td>
          <td className="row-actions"><button className="link-button" disabled={busy} onClick={() => setForm(s)}>Modifier</button>
            <button className="link-button" disabled={busy} onClick={() => save({ ...s, is_active: !s.is_active })}>{s.is_active ? "Mettre en pause" : "Reprendre"}</button>
            <button className="link-button" disabled={busy} onClick={() => run(async () => { await api(`${path}/schedules/${s.id}`, undefined, "DELETE"); onChange(); })}>Supprimer</button></td></tr>)}</tbody>
      </table></div>}
    </section>
  );
}

/** The answer, where each number leads to its passage. */
function Answer({ text, sources }: { text: string; sources: Source[] }) {
  return <p className="text">{text.split(/(\[\d+\])/).map((part, i) => {
    const n = Number(part.slice(1, -1));
    return i % 2 && sources.some((s) => s.n === n) ? <a key={i} className="reference" href={`#source-${n}`} aria-label={`Source ${n}`}>{n}</a> : part;
  })}</p>;
}

function Sources({ sources, company }: { sources: Source[]; company: string }) {
  return (
    <section className="panel" aria-label="Sources">
      <h2>Sources</h2>
      <ol className="talk">{sources.map((s) => <li key={s.n} id={`source-${s.n}`}>
        <header><span className="reference">{s.n}</span>{s.readable
          ? <><a href={`/?company=${company}&tab=documents&open=${s.document_id}`} target="_blank" rel="noreferrer">{s.title}</a> <span>{[s.page && `page ${s.page}`, !s.passage?.startsWith(s.heading ?? "") && s.heading].filter(Boolean).join(", ")}</span></>
          : <span>Document supprimé, ou que vous ne pouvez plus lire.</span>}</header>
        {s.passage && <p>{s.passage}</p>}
      </li>)}</ol>
    </section>
  );
}

export function Exchange({ path, company, id, back = "Agents IA", onOpen }: { path: string; company: string; id: string; back?: string; onOpen: (id: string | null) => void }) {
  const { data, error, reload } = useLoad<Run>(`${path}/runs/${id}`);
  const [question, setQuestion] = useState("");
  const { busy, error: actionError, run } = useAction();
  const waiting = data?.status === "queued" || data?.status === "running";
  useEffect(() => {
    if (!waiting) return;
    const timer = setTimeout(reload, 2000);
    return () => clearTimeout(timer);
  }, [data]);
  const decide = (proposal: string, approved: boolean) => run(async () => { try { await api(`${path}/proposals/${proposal}/decision`, { approved }); } finally { reload(); } });
  const cost = data?.steps.reduce((sum, s) => sum + Number(s.cost), 0) ?? 0;
  const tools = data?.steps.filter((s) => s.kind === "tool" && s.name !== "ask_agent").length ?? 0;
  const others = [...new Set(data?.steps.map((s) => s.agent).filter((a) => a && a !== data.agent))];
  return (
    <>
      <button className="link-button back" onClick={() => onOpen(null)}>← {back}</button>
      <Alert>{error || actionError}</Alert>
      {!data && !error && <p>Chargement…</p>}
      {data && <>
        <div className="title-row"><h1>{data.agent} <Badge status={data.status} /></h1>
          <div className="actions">
            {waiting && <button className="secondary" disabled={busy} onClick={() => run(async () => { await api(`${path}/runs/${id}/cancel`, {}); reload(); })}>Annuler la demande</button>}
            {!waiting && <button className="secondary" disabled={busy} onClick={() => run(async () => { await api(`${path}/runs/${id}`, undefined, "DELETE"); onOpen(null); })}>Effacer cet échange</button>}
          </div>
        </div>
        <section className="panel exchange" aria-label="Échange" aria-live="polite">
          {[...data.history, { question: data.question, answer: data.answer }].map((x, i) => <div key={i}><p className="question text">{x.question}</p>{x.answer && <Answer text={x.answer} sources={i === data.history.length ? data.sources : []} />}</div>)}
          {waiting && <p className="muted">L'agent prépare sa réponse…</p>}
          {data.error && <Alert>{data.error}</Alert>}
          {data.doubts.uncited && <p className="notice banner">L'agent a lu des documents mais ne cite aucun passage : vérifiez cette réponse avant de vous y fier.</p>}
          {!!data.doubts.figures?.length && <p className="notice banner">À vérifier : {data.doubts.figures.join(" ; ")}. {data.doubts.figures.length > 1 ? "Ces nombres ne figurent" : "Ce nombre ne figure"} pas dans les données lues par l'agent. Il peut s'agir d'un calcul ou d'une erreur.</p>}
          {data.model && <p className="muted">Réponse de {data.model} ({data.provider}){tools > 0 && `, ${tools} recherche${tools > 1 ? "s" : ""}`}{others.length > 0 && `, après avoir consulté ${others.join(", ")}`}{cost > 0 && `, ${euros(cost)}`}. Une IA peut se tromper : vérifiez ce qui compte.</p>}
        </section>
        {!!data.sources.length && <Sources sources={data.sources} company={company} />}
        {!!data.proposals.length && <section className="panel" aria-label="Propositions">
          <h2>Propositions</h2>
          <ul className="talk">{data.proposals.map((p) => <li key={p.id}>
            <p className="text">{p.summary}</p>
            {p.status === "pending"
              ? <div className="actions"><button className="primary" disabled={busy} onClick={() => decide(p.id, true)}>Approuver</button><button className="secondary" disabled={busy} onClick={() => decide(p.id, false)}>Refuser</button></div>
              : <p className="muted">{PROPOSALS[p.status]}{p.message && ` : ${p.message}`}</p>}
          </li>)}</ul>
        </section>}
        {data.status === "done" && <form className="panel" onSubmit={(e) => { e.preventDefault(); run(async () => onOpen((await api<{ id: string }>(`${path}/runs`, { agent_id: data.agent_id, question, previous_id: id })).id)); }}>
          <Field label="Continuer l'échange"><textarea required maxLength={4000} rows={2} value={question} onChange={(e) => setQuestion(e.target.value)} /></Field>
          <div className="actions"><button disabled={busy}>Envoyer</button></div>
        </form>}
      </>}
    </>
  );
}
