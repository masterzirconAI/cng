import { useState } from "react";
import { Exchange } from "../agents/Agents";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { StructureForm } from "./StructureForm";
import type { Role, SavedStructure } from "./types";

type Mode = "structure" | "workflow";
type Model = { id: string; kind: Mode; name: string; prompt: string; own: boolean };
type Data = { licensed: boolean; refusal: string | null; agents: Partial<Record<Mode, { id: string; available: boolean }>>; models: Model[]; structures: SavedStructure[]; roles: Role[] };
const MODES = {
  structure: { name: "Smart Structure", help: "Décrivez ce que vous voulez suivre ou demander. L'agent prépare l'objet, ses champs, ses droits et, si besoin, sa validation.", example: "Je veux un formulaire de demande de matériel avec l'objet, le prix et l'urgence. À partir de 500 €, le responsable valide." },
  workflow: { name: "Smart Workflow", help: "Décrivez qui doit valider quoi, et à partir de quel montant. L'agent prépare le circuit.", example: "Les commandes de plus de 5 000 € doivent être validées par le responsable, puis par la direction financière." },
};
const blanks = (prompt: string) => [...new Set([...prompt.matchAll(/\[([^\]]+)\]/g)].map((m) => m[1]))];

/** Creates approval circuits and business objects from a description. Nothing is created before the approval. */
export function Builder({ base }: { base: string }) {
  const { data, error, reload } = useLoad<Data>(`${base}/structures/builder`);
  const [exchange, setExchange] = useState<string | null>(null);
  const [form, setForm] = useState<SavedStructure | "new" | null>(null);
  const { busy, error: actionError, run } = useAction();
  if (exchange) return <Exchange key={exchange} path={`${base}/ai`} company={base.split("/").pop()!} id={exchange} back="Créateur" onOpen={(id) => { setExchange(id); if (!id) reload(); }} />;
  if (form && data) return <StructureForm base={base} start={form === "new" ? null : form} roles={data.roles} structures={data.structures} onClose={() => { setForm(null); reload(); }} />;
  return (
    <>
      <h1>Créateur</h1>
      <p className="muted">Décrivez votre besoin avec vos mots. Vous voyez le résultat en entier et rien n'est créé sans votre accord.</p>
      <Alert>{error || actionError}</Alert>
      {!data && !error && <p>Chargement…</p>}
      {data && !data.licensed && <div className="notice banner">L'offre de votre entreprise ne comprend pas les workflows.</div>}
      {data?.licensed && <Prompt base={base} data={data} onOpen={setExchange} onChange={reload} />}
      {data && <section className="panel" aria-label="Vos objets">
        <div className="title-row"><h2>Vos objets</h2>{data.licensed && <button className="secondary" onClick={() => setForm("new")}>Créer à la main</button>}</div>
        <p className="muted">Chaque objet devient un formulaire dans la page Formulaires. Les circuits se retrouvent dans la page Circuits de validation.</p>
        <div className="table-wrap"><table>
          <thead><tr><th>Objet</th><th className="num">Champs</th><th className="num">Fiches</th><th>Validation</th><th /></tr></thead>
          <tbody>
            {data.structures.map((s) => <tr key={s.id}><td className="text">{s.name}{!s.is_active && <> <span className="status neutral">Inactif</span></>}{s.description && <small className="sub muted">{s.description}</small>}</td>
              <td className="num">{s.fields.length}</td><td className="num">{s.records}</td><td>{s.circuits ? "Avec circuit" : "Aucune"}</td>
              <td className="row-actions">{data.licensed && <button className="link-button" aria-label={`Modifier l'objet ${s.name}`} onClick={() => setForm(s)}>Modifier</button>}
                {!s.records && <button className="link-button" disabled={busy} aria-label={`Supprimer l'objet ${s.name}`} onClick={() => run(async () => { await api(`${base}/structures/${s.id}`, undefined, "DELETE"); reload(); })}>Supprimer</button>}</td></tr>)}
            {!data.structures.length && <tr><td colSpan={5}>Aucun objet pour le moment.</td></tr>}
          </tbody>
        </table></div>
      </section>}
    </>
  );
}

function Prompt({ base, data, onOpen, onChange }: { base: string; data: Data; onOpen: (id: string) => void; onChange: () => void }) {
  const [mode, setMode] = useState<Mode>("structure");
  const [prompt, setPrompt] = useState("");
  const [values, setValues] = useState<Record<string, string>>({});
  const [naming, setNaming] = useState<string | null>(null); // the name of a new model
  const { busy, error, run } = useAction();
  const agent = data.agents[mode];
  const asked = blanks(prompt);
  const complete = prompt.replace(/\[([^\]]+)\]/g, (_, name: string) => values[name]?.trim() || `[${name}]`);
  const models = data.models.filter((m) => m.kind === mode);
  const stop = data.refusal ?? (!agent ? `CNG n'a pas encore activé l'agent ${MODES[mode].name}.` : !agent.available ? "Aucun modèle d'IA ne peut répondre pour le moment : le budget ou le quota est atteint, ou CNG n'en a pas activé." : "");
  const choose = (m: Mode) => { setMode(m); setPrompt(""); setValues({}); setNaming(null); };
  return (
    <section className="panel smart" aria-label="Décrire un besoin">
      <div className="smart-modes" role="group" aria-label="Que voulez-vous créer ?">
        {(Object.keys(MODES) as Mode[]).map((m) => <button key={m} type="button" className={m === mode ? "active" : ""} aria-pressed={m === mode} onClick={() => choose(m)}><b>{MODES[m].name}</b><span>{m === "structure" ? "Un objet et son formulaire" : "Un circuit de validation"}</span></button>)}
      </div>
      <p className="muted">{MODES[mode].help}</p>
      <Alert>{error}</Alert>
      {stop && <div className="notice banner">{stop}{mode === "structure" ? " Vous pouvez créer un objet à la main plus bas." : " Vous pouvez créer un circuit à la main dans l'onglet Circuits."}</div>}
      <h2>Partir d'un modèle</h2>
      <ul className="smart-models">{models.map((m) => <li key={m.id}><button type="button" className={m.prompt === prompt ? "active" : ""} onClick={() => { setPrompt(m.prompt); setValues({}); }}>{m.name}</button>
        {m.own && <button type="button" className="link-button" disabled={busy} aria-label={`Supprimer le modèle ${m.name}`} onClick={() => run(async () => { await api(`${base}/prompt-models/${m.id}`, undefined, "DELETE"); onChange(); })}>Supprimer</button>}</li>)}</ul>
      <form onSubmit={(e) => { e.preventDefault(); run(async () => onOpen((await api<{ id: string }>(`${base}/ai/runs`, { agent_id: agent!.id, question: complete })).id)); }}>
        <Field label="Votre besoin"><textarea required maxLength={3000} rows={4} placeholder={MODES[mode].example} value={prompt} onChange={(e) => setPrompt(e.target.value)} /></Field>
        {!!asked.length && <div className="fields">{asked.map((name) => <Field key={name} label={name[0].toUpperCase() + name.slice(1)}><input required maxLength={300} value={values[name] ?? ""} onChange={(e) => setValues({ ...values, [name]: e.target.value })} /></Field>)}</div>}
        {!!asked.length && <p className="smart-result">{complete}</p>}
        <div className="actions"><button disabled={busy || !!stop}>Préparer</button>
          {prompt.trim().length >= 5 && !models.some((m) => m.prompt === prompt) && naming === null && <button type="button" className="secondary" onClick={() => setNaming("")}>Garder comme modèle</button>}</div>
      </form>
      {naming !== null && <form onSubmit={(e) => { e.preventDefault(); run(async () => { await api(`${base}/prompt-models`, { kind: mode, name: naming, prompt }); setNaming(null); onChange(); }); }}>
        <Field label="Nom du modèle"><input required maxLength={200} value={naming} onChange={(e) => setNaming(e.target.value)} /></Field>
        <p className="muted">Mettez entre [crochets] les mots à demander à chaque fois.</p>
        <div className="actions"><button disabled={busy}>Enregistrer le modèle</button><button type="button" className="secondary" onClick={() => setNaming(null)}>Annuler</button></div>
      </form>}
    </section>
  );
}
