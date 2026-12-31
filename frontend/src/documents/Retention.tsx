import { useState } from "react";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { MODULES } from "./labels";

type Rule = { module: string; years: number | null };
type Due = { id: string; title: string; module: string; due_on: string; hold_reason: string | null };
type Problem = { document_id: string; title: string; version: number; problem: "missing" | "altered" | "unfinished_upload" };
const day = (value: string) => new Date(`${value}T00:00`).toLocaleDateString("fr-FR");
const PROBLEMS = { missing: "Fichier absent", altered: "Fichier modifié hors de CNG", unfinished_upload: "Envoi interrompu" };

/** How long documents are kept, those past their date, and a check of the stored files. */
export function Retention({ path, onOpen, onClose }: { path: string; onOpen: (id: string) => void; onClose: () => void }) {
  const { data, error, reload } = useLoad<{ rules: Rule[]; due: Due[] }>(`${path}/retention`);
  const { busy, error: actionError, run } = useAction();
  const [rules, setRules] = useState<Rule[] | null>(null);
  const [chosen, setChosen] = useState<string[]>([]);
  const [sure, setSure] = useState(false);
  const back = <button className="link-button back" onClick={onClose}>← Retour à la liste</button>;
  if (!data) return <>{back}<Alert>{error}</Alert></>;
  const shown = rules ?? data.rules;
  return (
    <>
      {back}
      <h1>Conservation des documents</h1>
      <Alert>{actionError}</Alert>
      <form className="panel" onSubmit={(e) => { e.preventDefault(); run(async () => { await api(`${path}/retention`, shown, "PUT"); setRules(null); reload(); }); }}>
        <h2>Durée par module</h2>
        <p className="muted">En années depuis la dernière version. Vide : gardé sans limite. Rien n'est supprimé sans votre accord. En France, les pièces comptables se gardent dix ans et les bulletins de paie cinq ans : faites confirmer les autres durées.</p>
        <div className="fields">{shown.map((r, i) => <Field key={r.module} label={MODULES[r.module]}><input type="number" min={1} max={100} value={r.years ?? ""} onChange={(e) => setRules(shown.map((x, n) => (n === i ? { ...x, years: e.target.value ? Number(e.target.value) : null } : x)))} /></Field>)}</div>
        <div className="actions"><button disabled={busy || !rules}>Enregistrer les durées</button></div>
      </form>
      <section className="panel" aria-label="Fin de conservation">
        <h2>Arrivés en fin de conservation</h2>
        <div className="table-wrap"><table>
          <thead><tr><th /><th>Titre</th><th>Module</th><th>À garder jusqu'au</th></tr></thead>
          <tbody>{data.due.map((d) => <tr key={d.id}>
            <td><input type="checkbox" aria-label={`Choisir ${d.title}`} disabled={!!d.hold_reason} checked={chosen.includes(d.id)} onChange={(e) => { setSure(false); setChosen(e.target.checked ? [...chosen, d.id] : chosen.filter((x) => x !== d.id)); }} /></td>
            <td><button className="link-button" onClick={() => onOpen(d.id)}>{d.title}</button>{d.hold_reason && <> <span className="status bad">Bloqué : {d.hold_reason}</span></>}</td><td>{MODULES[d.module]}</td><td>{day(d.due_on)}</td></tr>)}
            {!data.due.length && <tr><td colSpan={4}>Aucun document.</td></tr>}</tbody>
        </table></div>
        {chosen.length > 0 && (sure
          ? <div className="notice banner" role="alert"><p>Supprimer {chosen.length} document(s) et leurs fichiers ? Personne ne pourra les récupérer dans CNG.</p>
              <div className="actions"><button className="primary" disabled={busy} onClick={() => run(async () => { await api(`${path}/destroy`, { ids: chosen }); setChosen([]); setSure(false); reload(); })}>Supprimer définitivement</button><button className="secondary" onClick={() => setSure(false)}>Annuler</button></div></div>
          : <div className="actions"><button className="secondary" onClick={() => setSure(true)}>Supprimer la sélection</button></div>)}
      </section>
      <Integrity path={path} onOpen={onOpen} />
    </>
  );
}

function Integrity({ path, onOpen }: { path: string; onOpen: (id: string) => void }) {
  const [result, setResult] = useState<{ checked: number; problems: Problem[]; finished: boolean } | null>(null);
  const { busy, error, run } = useAction();
  const check = () => run(async () => {
    let state = { checked: 0, problems: [] as Problem[], finished: false };
    while (!state.finished) {
      const next = await api<{ checked: number; problems: Problem[]; has_more: boolean }>(`${path}/integrity-check?offset=${state.checked}`, undefined, "POST");
      state = { checked: state.checked + next.checked, problems: [...state.problems, ...next.problems], finished: !next.has_more };
      setResult(state);
    }
  });
  return (
    <section className="panel" aria-label="Contrôle des fichiers">
      <div className="title-row"><h2>Contrôle des fichiers</h2><button className="secondary" disabled={busy} onClick={check}>{busy ? "Contrôle en cours…" : "Contrôler tous les fichiers"}</button></div>
      <Alert>{error}</Alert>
      <p className="muted">Chaque fichier est relu et comparé avec son empreinte d'origine.</p>
      {result && <p role="status">{result.checked} fichier(s) contrôlé(s), {result.problems.length ? `${result.problems.length} problème(s).` : "aucun problème."}</p>}
      {!!result?.problems.length && <ul>{result.problems.map((p, i) => <li key={i}><button className="link-button" onClick={() => onOpen(p.document_id)}>{p.title}</button>, version {p.version} : {PROBLEMS[p.problem]}</li>)}</ul>}
    </section>
  );
}

type Kept = { id: string; archived: boolean; due_on: string | null; keep_until: string | null; hold_reason: string | null; can_destroy: boolean };

/** The date of one document, what blocks it, and its deletion. */
export function Keeping({ path, doc, canManage, onChange, onDestroyed }: { path: string; doc: Kept; canManage: boolean; onChange: () => void; onDestroyed: () => void }) {
  const [editing, setEditing] = useState(false);
  const [sure, setSure] = useState(false);
  const { busy, error, run } = useAction();
  const past = doc.due_on !== null && doc.due_on <= new Date().toLocaleDateString("sv");
  const deletable = doc.can_destroy && !doc.hold_reason && (past || (doc.archived && !doc.due_on));
  return (
    <section className="panel" aria-label="Conservation">
      <div className="title-row"><h2>Conservation</h2><div className="actions">
        {canManage && !editing && <button className="secondary" onClick={() => setEditing(true)}>Changer la conservation</button>}
        {deletable && !sure && <button className="secondary" onClick={() => setSure(true)}>Supprimer définitivement</button>}</div></div>
      <Alert>{error}</Alert>
      <p>{doc.due_on ? `À garder jusqu'au ${day(doc.due_on)}${doc.keep_until ? ", date choisie pour ce document" : ""}.` : "Gardé sans limite de durée."}{doc.hold_reason && ` Suppression bloquée : ${doc.hold_reason}`}</p>
      {sure && <div className="notice banner" role="alert"><p>Supprimer ce document, toutes ses versions et ses commentaires ? Personne ne pourra les récupérer dans CNG.</p>
        <div className="actions"><button className="primary" disabled={busy} onClick={() => run(async () => { await api(`${path}/destroy`, { ids: [doc.id] }); onDestroyed(); })}>Oui, supprimer</button><button className="secondary" onClick={() => setSure(false)}>Annuler</button></div></div>}
      {editing && <form onSubmit={(e) => { e.preventDefault(); const f = new FormData(e.currentTarget); run(async () => { await api(`${path}/${doc.id}/retention`, { keep_until: f.get("keep_until") || null, hold_reason: f.get("hold_reason") }, "PUT"); setEditing(false); onChange(); }); }}>
        <div className="fields"><Field label="À garder jusqu'au (vide : règle du module)"><input type="date" name="keep_until" defaultValue={doc.keep_until ?? ""} /></Field>
          <Field label="Bloquer la suppression, motif"><input name="hold_reason" maxLength={300} placeholder="Litige, contrôle en cours" defaultValue={doc.hold_reason ?? ""} /></Field></div>
        <div className="actions"><button disabled={busy}>Enregistrer</button><button type="button" className="secondary" onClick={() => setEditing(false)}>Annuler</button></div>
      </form>}
    </section>
  );
}
