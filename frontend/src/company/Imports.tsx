import { useEffect, useRef, useState } from "react";
import { api, download, type EntityAccess } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";

type Column = { key: string; label: string; required: boolean; help: string };
type Kind = { code: string; label: string; matched_by: string; columns: Column[] };
type Result = {
  titles: string[]; columns: Record<string, number>; missing: string[]; lines: number; sample: string[][];
  created: number; updated: number; known: number; wrong: number; errors: { line: number; message: string }[];
};
const count = (n: number, one: string, many: string) => `${n.toLocaleString("fr-FR")} ${n > 1 ? many : one}`;

/** Loads the files a company already has. Nothing is saved before the person has seen what will be. */
export function Imports({ base, entities, target }: { base: string; entities: EntityAccess[]; target: string | null }) {
  const { data, error } = useLoad<{ items: Kind[] }>(`${base}/imports`);
  const [code, setCode] = useState(target ?? "");
  if (!data) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  const kind = data.items.find((k) => k.code === code) ?? data.items[0];
  return (
    <>
      <h1>Importer des données</h1>
      <p className="muted">Reprenez vos fichiers Excel ou CSV. CNG vérifie chaque ligne et vous montre le résultat avant d'enregistrer.</p>
      {data.items.length > 1 && <div className="tabs" role="group" aria-label="Type de fichier">{data.items.map((k) => <button key={k.code} className={k === kind ? "active" : ""} aria-pressed={k === kind} onClick={() => setCode(k.code)}>{k.label}</button>)}</div>}
      {kind ? <Loader key={kind.code} base={base} kind={kind} entities={entities.filter((e) => e.is_active && e.permissions.includes("hr.employee.manage"))} /> : <p>Aucun import n'est disponible avec votre rôle.</p>}
    </>
  );
}

function Loader({ base, kind, entities }: { base: string; kind: Kind; entities: EntityAccess[] }) {
  const path = `${base}/imports/${kind.code}`;
  const [file, setFile] = useState<File | null>(null);
  const [columns, setColumns] = useState<Record<string, number> | null>(null); // null: those the server guesses
  const [update, setUpdate] = useState(false);
  const [entity, setEntity] = useState(entities[0]?.id ?? "");
  const [found, setFound] = useState<Result | null>(null);
  const [done, setDone] = useState<Result | null>(null);
  const input = useRef<HTMLInputElement>(null);
  const { busy, error, run } = useAction();
  const staff = kind.code === "employees";

  const send = (confirm: boolean, mapping: Record<string, number> | null, change = update, place = entity, chosen = file) => {
    const body = new FormData();
    body.set("file", chosen!);
    if (mapping) body.set("columns", JSON.stringify(mapping));
    if (staff) body.set("entity_id", place);
    body.set("update", String(change));
    body.set("confirm", String(confirm));
    return api<Result>(path, body, "POST");
  };
  const check = (mapping: Record<string, number> | null, change = update, place = entity, chosen = file) =>
    run(async () => { const r = await send(false, mapping, change, place, chosen); setFound(r); setColumns(r.columns); });
  const clear = () => { setFile(null); setFound(null); setColumns(null); if (input.current) input.current.value = ""; };
  useEffect(() => { if (done) window.scrollTo({ top: 0 }); }, [done]);

  const place = (key: string, at: string) => {
    const next = Object.fromEntries(Object.entries(columns!).filter(([k, v]) => k !== key && String(v) !== at));
    check(at === "" ? next : { ...next, [key]: Number(at) });
  };
  const ready = found && !found.missing.length ? found.created + found.updated : 0;
  const ignored = found ? found.titles.filter((t, i) => t && !Object.values(found.columns).includes(i)) : [];
  return (
    <>
      {done && <section className="panel" role="status">
        <h2>{done.created + done.updated ? "Import terminé" : "Rien à enregistrer"}</h2>
        <p>{[done.created > 0 && count(done.created, "fiche créée", "fiches créées"), done.updated > 0 && count(done.updated, "fiche modifiée", "fiches modifiées"), done.known > 0 && count(done.known, "déjà présente, inchangée", "déjà présentes, inchangées"),
          done.wrong > 0 && count(done.wrong, "ligne laissée de côté", "lignes laissées de côté")].filter(Boolean).join(", ")}.</p>
        <Problems found={done} />
      </section>}
      <section className="panel">
        <h2>1. Votre fichier</h2>
        <p className="muted">Première ligne : les titres des colonnes. 2 000 lignes au plus par fichier.</p>
        <div className="fields">
          <Field label={`Fichier ${kind.label.toLowerCase()} (.xlsx ou .csv)`}><input ref={input} type="file" accept=".xlsx,.csv,.txt" onChange={(e) => {
            const chosen = e.target.files?.[0] ?? null;
            setFile(chosen); setFound(null); setColumns(null); setDone(null);
            if (chosen) check(null, update, entity, chosen);
          }} /></Field>
          {staff && entities.length > 1 && <Field label="Société des nouveaux salariés"><select value={entity} onChange={(e) => { setEntity(e.target.value); if (file) check(columns, update, e.target.value); }}>{entities.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}</select></Field>}
        </div>
        <label className="check"><input type="checkbox" checked={update} onChange={(e) => { setUpdate(e.target.checked); if (file) check(columns, e.target.checked); }} /> Modifier aussi les fiches déjà présentes (reconnues par {kind.matched_by}). Une case vide ne change rien.</label>
        <Alert>{error}</Alert>
        <div className="actions">
          <button className="secondary" disabled={busy} onClick={() => run(() => download(`${path}/template`))}>Télécharger un modèle</button>
          <button className="secondary" disabled={busy} onClick={() => run(() => download(`${path}/xlsx`))}>Exporter les fiches actuelles</button>
        </div>
      </section>
      {busy && file && !found && <p role="status">Vérification du fichier…</p>}
      {found && columns && <>
        <section className="panel">
          <h2>2. Les colonnes</h2>
          <p className="muted">Vérifiez à quelle colonne de votre fichier correspond chaque information.</p>
          <div className="fields">{kind.columns.map((c) => (
            <Field key={c.key} label={`${c.label}${c.required ? " (obligatoire)" : ""}`}>
              <select value={columns[c.key] ?? ""} disabled={busy} title={c.help} onChange={(e) => place(c.key, e.target.value)}>
                <option value="">{c.required ? "Choisir…" : "Pas dans le fichier"}</option>
                {found.titles.map((t, i) => <option key={i} value={i}>{t || `Colonne ${i + 1}`}{found.sample[0]?.[i] ? ` (ex. ${found.sample[0][i].slice(0, 30)})` : ""}</option>)}
              </select>
            </Field>))}</div>
          {ignored.length > 0 && <p className="muted">Colonnes non reprises : {ignored.join(", ")}.</p>}
        </section>
        <section className="panel" aria-label="Résultat de la vérification" aria-busy={busy}>
          <h2>3. Le résultat</h2>
          {found.missing.length > 0 ? <p className="warning">Choisissez la colonne de : {found.missing.join(", ")}.</p> : <>
            <div className="metrics">
              <article className="metric"><span>À créer</span><strong>{found.created}</strong></article>
              <article className="metric"><span>À modifier</span><strong>{found.updated}</strong></article>
              <article className="metric"><span>Déjà présentes</span><strong>{found.known}</strong><small>laissées telles quelles</small></article>
              <article className={found.wrong ? "metric late" : "metric"}><span>À corriger</span><strong>{found.wrong}</strong><small>ne seront pas reprises</small></article>
            </div>
            <Problems found={found} />
          </>}
          <div className="actions">
            <button className="primary" disabled={busy || !ready} onClick={() => run(async () => { setDone(await send(true, columns)); clear(); })}>{busy ? "En cours…" : ready ? `Enregistrer ${count(ready, "fiche", "fiches")}` : "Rien à enregistrer"}</button>
            <button className="secondary" disabled={busy} onClick={clear}>Annuler</button>
          </div>
        </section>
      </>}
    </>
  );
}

function Problems({ found }: { found: Result }) {
  if (!found.errors.length) return null;
  return (
    <div className="table-wrap"><table>
      <thead><tr><th>Ligne</th><th>À corriger dans le fichier</th></tr></thead>
      <tbody>{found.errors.map((e) => <tr key={e.line}><td>{e.line}</td><td className="text">{e.message}</td></tr>)}
        {found.wrong > found.errors.length && <tr><td colSpan={2}>Et {found.wrong - found.errors.length} autres lignes.</td></tr>}</tbody>
    </table></div>
  );
}
