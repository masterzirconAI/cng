import { useState, type FormEvent } from "react";
import { api, download, type EntityAccess } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { Collaboration } from "./Collaboration";
import { Signatures } from "./Signatures";
import { MODULES } from "./labels";
import { Reading } from "./Reading";
import { Keeping, Retention } from "./Retention";

type Classification = "internal" | "confidential";
type Row = {
  id: string; entity_id: string; module: string; title: string; file_name: string; file_size: number; mime_type: string; classification: Classification;
  current_version: number; updated_at: string; archived: boolean; can_manage: boolean; can_edit: boolean; review_status: string | null;
};
type Page = { items: Row[]; has_more: boolean };
type Place = { entity_id: string; module: string; can_manage: boolean };
type Version = { version: number; file_name: string; file_size: number; mime_type: string; created_at: string; created_by: string | null };
type Details = Omit<Row, "review_status" | "file_name" | "file_size" | "updated_at"> & { versions: Version[]; due_on: string | null; keep_until: string | null; hold_reason: string | null; can_destroy: boolean };

const CLASSIFICATIONS: Record<Classification, string> = { internal: "Interne", confidential: "Confidentiel" };
const ACCEPTED = ".pdf,.png,.jpg,.jpeg,.docx,.xlsx,.pptx,.txt,.csv,.xml";
const size = (bytes: number) => (bytes < 1024 * 1024 ? `${Math.ceil(bytes / 1024)} Ko` : `${(bytes / 1024 / 1024).toLocaleString("fr-FR", { maximumFractionDigits: 1 })} Mo`);
const date = (value: string) => new Date(value).toLocaleString("fr-FR", { dateStyle: "short", timeStyle: "short" });
const unique = (values: string[]) => [...new Set(values)];

export function Files({ tenantId, entities, licensed, admin, target }: { tenantId: string; entities: EntityAccess[]; licensed: boolean; admin: boolean; target: string | null }) {
  const path = `/api/v1/tenants/${tenantId}/documents`;
  const places = useLoad<{ items: Place[]; meaning: boolean }>(`${path}/modules`);
  const [filter, setFilter] = useState({ search: "", module: "", entity_id: "", archived: false, to_review: false });
  const [open, setOpen] = useState<string | null>(target);
  const [adding, setAdding] = useState(false);
  const [keeping, setKeeping] = useState(false);
  if (open) return <FileDetails path={path} id={open} entities={entities} licensed={licensed} onClose={() => setOpen(null)} />;

  if (keeping) return <Retention path={path} onOpen={setOpen} onClose={() => setKeeping(false)} />;
  const query = new URLSearchParams({ search: filter.search, archived: String(filter.archived), to_review: String(filter.to_review) });
  if (filter.module) query.set("module", filter.module);
  if (filter.entity_id) query.set("entity_id", filter.entity_id);
  const writable = licensed ? places.data?.items.filter((p) => p.can_manage) ?? [] : [];
  const set = (change: Partial<typeof filter>) => setFilter({ ...filter, ...change });
  return (
    <>
      <div className="title-row"><h1>Documents</h1><div className="actions">{admin && licensed && <button className="secondary" onClick={() => setKeeping(true)}>Conservation</button>}{writable.length > 0 && !adding && <button className="primary" onClick={() => setAdding(true)}>Ajouter un document</button>}</div></div>
      {!licensed && <div className="notice banner">L'offre de votre entreprise ne comprend pas les documents. Ceux qui existent restent consultables.</div>}
      <Alert>{places.error}</Alert>
      {adding && <Upload path={path} places={writable} entities={entities} onDone={setOpen} onCancel={() => setAdding(false)} />}
      {places.data?.meaning && <Meaning path={path} onOpen={setOpen} />}
      <section className="panel">
        <div className="filters">
          <input type="search" aria-label="Rechercher un document" placeholder="Titre ou texte du document" value={filter.search} onChange={(e) => set({ search: e.target.value })} />
          <select aria-label="Module" value={filter.module} onChange={(e) => set({ module: e.target.value })}>
            <option value="">Tous les modules</option>
            {unique(places.data?.items.map((p) => p.module) ?? []).map((m) => <option key={m} value={m}>{MODULES[m]}</option>)}
          </select>
          {entities.length > 1 && <select aria-label="Société" value={filter.entity_id} onChange={(e) => set({ entity_id: e.target.value })}>
            <option value="">Toutes les sociétés</option>
            {entities.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}
          </select>}
          <label className="check"><input type="checkbox" checked={filter.archived} onChange={(e) => set({ archived: e.target.checked })} /> Archivés</label>
          <label className="check"><input type="checkbox" checked={filter.to_review} onChange={(e) => set({ to_review: e.target.checked })} /> Lecture à vérifier</label>
        </div>
        <List key={query.toString()} path={`${path}?${query}`} entities={entities} onOpen={setOpen} />
      </section>
    </>
  );
}

type Close = { id: string; title: string; module: string; classification: Classification; passage: string; closeness: number };

/** The start of the passage, on one line and without the title that precedes it. */
const extract = (d: Close) => {
  const text = d.passage.replace(`${d.title}\n`, "").replace(/\s+/g, " ");
  return text.length > 320 ? `${text.slice(0, 320)}…` : text;
};

/** Finds documents that say the same thing with other words. */
function Meaning({ path, onOpen }: { path: string; onOpen: (id: string) => void }) {
  const [found, setFound] = useState<Close[] | null>(null);
  const { busy, error, run } = useAction();
  return (
    <section className="panel" aria-label="Recherche par le sens">
      <form className="filters" onSubmit={(e) => { e.preventDefault(); const query = new FormData(e.currentTarget).get("query"); run(async () => setFound((await api<{ items: Close[] }>(`${path}/meaning`, { query })).items)); }}>
        <input type="search" name="query" required maxLength={500} aria-label="Ce que dit le document" placeholder="Décrivez ce que vous cherchez : qui paie les réparations du local ?" />
        <button className="secondary" disabled={busy}>{busy ? "Recherche…" : "Chercher par le sens"}</button>
        {found && <button type="button" className="link-button" onClick={() => setFound(null)}>Effacer</button>}
      </form>
      <Alert>{error}</Alert>
      {found && <ul className="talk">{found.map((d) => <li key={d.id}><header><button className="link-button" onClick={() => onOpen(d.id)}>{d.title}</button> <span>{MODULES[d.module]}</span>{d.classification === "confidential" && <span className="status bad">Confidentiel</span>}</header><p>{extract(d)}</p></li>)}
        {!found.length && <li>Aucun document proche.</li>}</ul>}
    </section>
  );
}

function List({ path, entities, onOpen }: { path: string; entities: EntityAccess[]; onOpen: (id: string) => void }) {
  const { data, error } = useLoad<Page>(path);
  const [more, setMore] = useState<Page | null>(null);
  const { busy, error: moreError, run } = useAction();
  const items = [...(data?.items ?? []), ...(more?.items ?? [])];
  return (
    <>
      <Alert>{error || moreError}</Alert>
      <div className="table-wrap">
        <table>
          <thead><tr><th>Titre</th><th>Module</th>{entities.length > 1 && <th>Société</th>}<th>Version</th><th className="num">Taille</th><th>Modifié le</th></tr></thead>
          <tbody>
            {items.map((d) => (
              <tr key={d.id}>
                <td><button className="link-button" onClick={() => onOpen(d.id)}>{d.title}</button>{d.classification === "confidential" && <> <span className="status bad">Confidentiel</span></>}{d.review_status === "to_review" && <> <span className="status info">À vérifier</span></>}</td>
                <td>{MODULES[d.module]}</td>{entities.length > 1 && <td>{entities.find((e) => e.id === d.entity_id)?.name}</td>}
                <td>{d.current_version}</td><td className="num">{size(d.file_size)}</td><td>{date(d.updated_at)}</td>
              </tr>
            ))}
            {!items.length && <tr><td colSpan={6}>{data ? "Aucun document." : "Chargement…"}</td></tr>}
          </tbody>
        </table>
      </div>
      {(more ?? data)?.has_more && <button className="secondary" disabled={busy} onClick={() => run(async () => {
        const next = await api<Page>(`${path}&offset=${items.length}`);
        setMore({ items: [...(more?.items ?? []), ...next.items], has_more: next.has_more });
      })}>Afficher plus</button>}
    </>
  );
}

function Upload({ path, places, entities, onDone, onCancel }: { path: string; places: Place[]; entities: EntityAccess[]; onDone: (id: string) => void; onCancel: () => void }) {
  const [entity, setEntity] = useState(places[0].entity_id);
  const { busy, error, run } = useAction();
  const modules = places.filter((p) => p.entity_id === entity).map((p) => p.module);
  const choices = unique(places.map((p) => p.entity_id));
  const submit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    const form = new FormData(event.currentTarget);
    form.set("entity_id", entity);
    if (!String(form.get("title")).trim()) form.delete("title"); // the file name is used
    run(async () => onDone((await api<{ id: string }>(path, form)).id));
  };
  return (
    <form className="panel" onSubmit={submit}>
      <h2>Ajouter un document</h2>
      <Alert>{error}</Alert>
      <div className="fields">
        <Field label="Fichier"><input type="file" name="file" required accept={ACCEPTED} /></Field>
        <Field label="Titre (facultatif)"><input name="title" maxLength={200} /></Field>
        {choices.length > 1 && <Field label="Société"><select value={entity} onChange={(e) => setEntity(e.target.value)}>{choices.map((id) => <option key={id} value={id}>{entities.find((e) => e.id === id)?.name}</option>)}</select></Field>}
        <Field label="Module"><select key={entity} name="module" defaultValue={modules.includes("GED") ? "GED" : modules[0]}>{modules.map((m) => <option key={m} value={m}>{MODULES[m]}</option>)}</select></Field>
        <Field label="Confidentialité"><select name="classification">{Object.entries(CLASSIFICATIONS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>
      </div>
      <p className="muted">Un document confidentiel n'est visible que par les personnes qui gèrent ce module, par celle qui l'a ajouté et par celles à qui il est partagé.</p>
      <div className="actions"><button disabled={busy}>{busy ? "Envoi…" : "Ajouter"}</button><button type="button" className="secondary" onClick={onCancel}>Annuler</button></div>
    </form>
  );
}

function FileDetails({ path, id, entities, licensed, onClose }: { path: string; id: string; entities: EntityAccess[]; licensed: boolean; onClose: () => void }) {
  const { data: doc, error, reload } = useLoad<Details>(`${path}/${id}`);
  const [editing, setEditing] = useState(false);
  const { busy, error: actionError, run } = useAction();
  if (!doc) return error ? <><button className="link-button back" onClick={onClose}>← Retour à la liste</button><Alert>{error}</Alert></> : <p>Chargement…</p>;
  const canManage = licensed && doc.can_manage;
  const save = (change: Partial<Details>) => run(async () => {
    const { title, classification, archived } = { ...doc, ...change };
    await api(`${path}/${id}`, { title, classification, archived }, "PUT");
    setEditing(false);
    reload();
  });
  return (
    <>
      <button className="link-button back" onClick={onClose}>← Retour à la liste</button>
      <div className="title-row">
        <h1>{doc.title}{doc.archived && <span className="status neutral">Archivé</span>}{doc.classification === "confidential" && <span className="status bad">Confidentiel</span>}</h1>
        {canManage && <div className="actions">
          {!editing && <button className="secondary" onClick={() => setEditing(true)}>Modifier</button>}
          <button className="secondary" disabled={busy} onClick={() => save({ archived: !doc.archived })}>{doc.archived ? "Restaurer" : "Archiver"}</button>
        </div>}
      </div>
      <Alert>{actionError}</Alert>
      {editing && <form className="panel" onSubmit={(event) => { event.preventDefault(); const f = new FormData(event.currentTarget); save({ title: String(f.get("title")), classification: f.get("classification") as Classification }); }}>
        <div className="fields">
          <Field label="Titre"><input name="title" required maxLength={200} defaultValue={doc.title} /></Field>
          <Field label="Confidentialité"><select name="classification" defaultValue={doc.classification}>{Object.entries(CLASSIFICATIONS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>
        </div>
        <div className="actions"><button disabled={busy}>Enregistrer</button><button type="button" className="secondary" onClick={() => setEditing(false)}>Annuler</button></div>
      </form>}
      <section className="panel">
        <dl className="facts">
          <div><dt>Module</dt><dd>{MODULES[doc.module]}</dd></div>
          {entities.length > 1 && <div><dt>Société</dt><dd>{entities.find((e) => e.id === doc.entity_id)?.name}</dd></div>}
          <div><dt>Identifiant</dt><dd><code>{doc.id}</code></dd></div>
        </dl>
        <h2>Versions</h2>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Version</th><th>Fichier</th><th className="num">Taille</th><th>Ajoutée le</th><th>Par</th><th /></tr></thead>
            <tbody>{doc.versions.map((v) => (
              <tr key={v.version}><td>{v.version}</td><td>{v.file_name}</td><td className="num">{size(v.file_size)}</td><td>{date(v.created_at)}</td><td>{v.created_by ?? "—"}</td>
                <td><button className="link-button" disabled={busy} aria-label={`Télécharger la version ${v.version}`} onClick={() => run(() => download(`${path}/${id}/content?version=${v.version}`, v.file_name))}>Télécharger</button></td></tr>
            ))}</tbody>
          </table>
        </div>
        {doc.can_edit && !doc.archived && (
          <form key={doc.current_version} onSubmit={(event) => { event.preventDefault(); const form = new FormData(event.currentTarget); run(async () => { await api(`${path}/${id}/versions`, form); reload(); }); }}>
            <Field label="Nouvelle version"><input type="file" name="file" required accept={ACCEPTED} /></Field>
            <div className="actions"><button disabled={busy}>Ajouter la version</button></div>
          </form>
        )}
      </section>
      {doc.versions[0].mime_type === "application/pdf" && <Signatures path={`${path}/${id}/signatures`} version={doc.current_version} archived={doc.archived} onSigned={reload} />}
      <Collaboration key={`${doc.current_version} ${doc.archived}`} path={`${path}/${id}`} archived={doc.archived} />
      <Keeping path={path} doc={doc} canManage={canManage} onChange={reload} onDestroyed={onClose} />
      <Reading key={doc.current_version} path={`${path}/${id}/reading`} canManage={canManage && !doc.archived} />
    </>
  );
}
