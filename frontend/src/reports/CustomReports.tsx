import { useState } from "react";
import { decimal } from "../billing/types";
import { api, download, type EntityAccess } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { Sending } from "./Sending";
import { isNumber, show, type Type, type Value } from "./values";

type FieldInfo = { key: string; label: string; kind: "text" | "date" | "money" | "number"; choices: string[] | null };
type Source = { code: string; domain: string; label: string; permission: string; day_label: string | null; fields: FieldInfo[] };
type Column = { field: string; by: string | null; total: string | null };
type Filter = { field: string; test: string; value: string };
type Definition = { source: string; columns: Column[]; count: boolean; filters: Filter[]; sort: number | null; descending: boolean; period: string; from: string | null; to: string | null; chart: boolean };
type Saved = { id: string; name: string; definition: Definition; shared: boolean; mine: boolean; author: string; updated_at: string };
type Draft = { id: string | null; name: string; shared: boolean; mine: boolean; definition: Definition };
type Result = { columns: { label: string; type: Type; measure: boolean }[]; rows: Value[][]; totals: Record<string, number>; total_rows: number; from: string | null; to: string | null };

const PERIODS = {
  all: "Toutes les dates", this_month: "Ce mois-ci", last_month: "Le mois dernier", this_quarter: "Ce trimestre", last_quarter: "Le trimestre dernier", this_year: "Cette année", last_year: "L'année dernière",
  last_12_months: "Les 12 derniers mois", custom: "Du… au…",
};
const USES: Record<string, string> = { "": "Afficher", "by:month": "Regrouper par mois", "by:quarter": "Regrouper par trimestre", "by:year": "Regrouper par année", "total:sum": "Additionner", "total:avg": "Moyenne", "total:min": "Minimum", "total:max": "Maximum" };
const usesOf = (kind: FieldInfo["kind"]) => ["", ...(kind === "date" ? ["by:month", "by:quarter", "by:year", "total:min", "total:max"] : kind === "text" ? [] : ["total:sum", "total:avg", "total:min", "total:max"])];
const TESTS: Record<string, string> = { is: "est égal à", is_not: "est différent de", contains: "contient", at_least: "au moins", at_most: "au plus", empty: "est vide", not_empty: "est rempli" };
const testsOf = (kind: FieldInfo["kind"]) => (kind === "text" ? ["is", "is_not", "contains", "empty", "not_empty"] : ["at_least", "at_most", "is", "is_not", "empty", "not_empty"]);
const startWith = (source: Source): Definition => ({
  source: source.code, columns: source.fields.slice(0, 3).map((f) => ({ field: f.key, by: null, total: null })), count: false, filters: [], sort: null, descending: false, period: source.day_label ? "this_year" : "all", from: null, to: null, chart: false,
});

export function CustomReports({ base, entities, canManage }: { base: string; entities: EntityAccess[]; canManage: boolean }) {
  const path = `${base}/reports/custom`;
  const { data, error, reload } = useLoad<{ sources: Source[]; items: Saved[] }>(path);
  const [draft, setDraft] = useState<Draft | null>(null);
  const { busy, error: actionError, run } = useAction();
  if (!data) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  if (draft) return <Report key={draft.id ?? "new"} path={path} sources={data.sources} entities={entities} start={draft} onClose={() => { setDraft(null); reload(); }} />;
  const label = (code: string) => data.sources.find((s) => s.code === code)?.label;
  const create = () => setDraft({ id: null, name: "", shared: false, mine: true, definition: startWith(data.sources[0]) });
  return (
    <section className="panel" aria-label="Rapports sur mesure">
      <div className="title-row"><h2>Rapports sur mesure</h2><button className="secondary" onClick={create}>Créer un rapport</button></div>
      <Alert>{actionError}</Alert>
      <div className="table-wrap"><table>
        <thead><tr><th>Rapport</th><th>Données</th><th>Créé par</th><th /></tr></thead>
        <tbody>
          {data.items.map((r) => <tr key={r.id}>
            <td><button className="link-button" onClick={() => setDraft(r)}>{r.name}</button></td><td>{label(r.definition.source)}</td>
            <td>{r.mine ? "Vous" : r.author}{r.shared && <small className="sub muted">Partagé dans l'entreprise</small>}</td>
            <td>{(r.mine || canManage) && <button className="link-button" disabled={busy} aria-label={`Supprimer ${r.name}`} onClick={() => run(async () => { await api(`${path}/${r.id}`, undefined, "DELETE"); reload(); })}>Supprimer</button>}</td>
          </tr>)}
          {!data.items.length && <tr><td colSpan={4}>Aucun rapport pour l'instant. Choisissez vos données, vos colonnes et vos calculs, puis enregistrez.</td></tr>}
        </tbody>
      </table></div>
    </section>
  );
}

function Report({ path, sources, entities, start, onClose }: { path: string; sources: Source[]; entities: EntityAccess[]; start: Draft; onClose: () => void }) {
  const [saved, setSaved] = useState(start);
  const [definition, setDefinition] = useState(start.definition);
  const [name, setName] = useState(start.name);
  const [shared, setShared] = useState(start.shared);
  const [editing, setEditing] = useState(!start.id);
  const [entity, setEntity] = useState("");
  const { busy, error, run } = useAction();
  const source = sources.find((s) => s.code === definition.source)!;
  const readable = entities.filter((e) => e.permissions.includes(source.permission));
  const place = readable.some((e) => e.id === entity) ? `?entity_id=${entity}` : "";
  const set = (change: Partial<Definition>) => setDefinition({ ...definition, ...change });
  const field = (key: string) => source.fields.find((f) => f.key === key)!;
  const clean = { ...definition, filters: definition.filters.map((f) => (["money", "number"].includes(field(f.field).kind) ? { ...f, value: decimal(f.value) } : f)) };
  const ready = (definition.columns.length > 0 || definition.count) && (definition.period !== "custom" || (!!definition.from && !!definition.to));

  const column = (i: number, change: Partial<Column>) => set({ columns: definition.columns.map((c, n) => (n === i ? { ...c, ...change } : c)) });
  const filter = (i: number, change: Partial<Filter>) => set({ filters: definition.filters.map((c, n) => (n === i ? { ...c, ...change } : c)) });
  const move = (i: number) => set({ columns: definition.columns.map((c, n, all) => (n === i - 1 ? all[i] : n === i ? all[i - 1] : c)), sort: null });
  const use = (c: Column) => (c.by ? `by:${c.by}` : c.total ? `total:${c.total}` : "");
  const names = [...definition.columns.map((c) => field(c.field).label + (use(c) ? ` (${USES[use(c)].toLowerCase()})` : "")), ...(definition.count ? ["Nombre"] : [])];
  const save = () => run(async () => {
    const body = { name, shared, definition: clean };
    const id = saved.id ?? (await api<{ id: string }>(path, body)).id;
    if (saved.id) await api(`${path}/${id}`, body, "PUT");
    setSaved({ ...saved, id, name });
    setEditing(false);
  });

  return (
    <>
      <button className="link-button back" onClick={onClose}>← Rapports sur mesure</button>
      <div className="title-row"><h2>{saved.name || "Nouveau rapport"}</h2><div className="actions">
        {readable.length > 1 && <select aria-label="Société" value={entity} onChange={(e) => setEntity(e.target.value)}><option value="">Toutes les sociétés</option>{readable.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}</select>}
        {!editing && <button className="secondary" onClick={() => { if (!saved.mine) { setSaved({ ...saved, id: null, mine: true }); setName(`${saved.name} (copie)`); setShared(false); } setEditing(true); }}>{saved.mine ? "Modifier" : "Copier et modifier"}</button>}
        {["xlsx", "csv"].map((f) => <button key={f} className="secondary" disabled={busy || !ready} onClick={() => run(() => download(`${path}/${f}${place}`, `${saved.name || "rapport"}.${f}`, clean))}>{f === "xlsx" ? "Exporter vers Excel" : "CSV"}</button>)}
      </div></div>
      {editing && <form className="panel" onSubmit={(e) => { e.preventDefault(); save(); }}>
        <div className="fields">
          <Field label="Données"><select value={source.code} onChange={(e) => setDefinition(startWith(sources.find((s) => s.code === e.target.value)!))}>
            {[...new Set(sources.map((s) => s.domain))].map((d) => <optgroup key={d} label={d}>{sources.filter((s) => s.domain === d).map((s) => <option key={s.code} value={s.code}>{s.label}</option>)}</optgroup>)}
          </select></Field>
          {source.day_label && <Field label={`Période (${source.day_label.toLowerCase()})`}><select value={definition.period} onChange={(e) => set({ period: e.target.value })}>{Object.entries(PERIODS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>}
          {definition.period === "custom" && <><Field label="Du"><input type="date" required value={definition.from ?? ""} onChange={(e) => set({ from: e.target.value || null })} /></Field><Field label="Au"><input type="date" required value={definition.to ?? ""} onChange={(e) => set({ to: e.target.value || null })} /></Field></>}
        </div>
        <fieldset className="builder"><legend>Colonnes</legend>
          {definition.columns.map((c, i) => <div className="line" key={i}>
            <select aria-label={`Colonne ${i + 1}`} value={c.field} onChange={(e) => column(i, { field: e.target.value, by: null, total: null })}>{source.fields.map((f) => <option key={f.key} value={f.key}>{f.label}</option>)}</select>
            <select aria-label={`Usage de la colonne ${i + 1}`} value={use(c)} onChange={(e) => { const [kind, value] = e.target.value.split(":"); column(i, { by: kind === "by" ? value : null, total: kind === "total" ? value : null }); }}>{usesOf(field(c.field).kind).map((u) => <option key={u} value={u}>{USES[u]}</option>)}</select>
            {i > 0 && <button type="button" className="link-button" aria-label={`Monter la colonne ${i + 1}`} onClick={() => move(i)}>Monter</button>}
            <button type="button" className="link-button" aria-label={`Retirer la colonne ${i + 1}`} onClick={() => set({ columns: definition.columns.filter((_, n) => n !== i), sort: null })}>Retirer</button>
          </div>)}
          {definition.columns.length < 15 && <button type="button" className="link-button" onClick={() => set({ columns: [...definition.columns, { field: (source.fields.find((f) => !definition.columns.some((c) => c.field === f.key)) ?? source.fields[0]).key, by: null, total: null }], sort: null })}>Ajouter une colonne</button>}
          <label className="check"><input type="checkbox" checked={definition.count} onChange={(e) => set({ count: e.target.checked, sort: null })} /> Compter les lignes</label>
          <p className="muted">Dès qu'une colonne est calculée ou que les lignes sont comptées, les autres colonnes servent à regrouper.</p>
        </fieldset>
        <fieldset className="builder"><legend>Filtres</legend>
          {definition.filters.map((f, i) => { const info = field(f.field); return <div className="line" key={i}>
            <select aria-label={`Filtre ${i + 1}`} value={f.field} onChange={(e) => filter(i, { field: e.target.value, test: testsOf(field(e.target.value).kind)[0], value: "" })}>{source.fields.map((x) => <option key={x.key} value={x.key}>{x.label}</option>)}</select>
            <select aria-label={`Condition du filtre ${i + 1}`} value={f.test} onChange={(e) => filter(i, { test: e.target.value })}>{testsOf(info.kind).map((t) => <option key={t} value={t}>{TESTS[t]}</option>)}</select>
            {!f.test.endsWith("empty") && (info.choices && f.test !== "contains"
              ? <select required aria-label={`Valeur du filtre ${i + 1}`} value={f.value} onChange={(e) => filter(i, { value: e.target.value })}><option value="">Choisir…</option>{info.choices.map((c) => <option key={c}>{c}</option>)}</select>
              : <input required aria-label={`Valeur du filtre ${i + 1}`} type={info.kind === "date" ? "date" : "text"} inputMode={info.kind === "text" || info.kind === "date" ? undefined : "decimal"} maxLength={200} value={f.value} onChange={(e) => filter(i, { value: e.target.value })} />)}
            <button type="button" className="link-button" aria-label={`Retirer le filtre ${i + 1}`} onClick={() => set({ filters: definition.filters.filter((_, n) => n !== i) })}>Retirer</button>
          </div>; })}
          {definition.filters.length < 10 && <button type="button" className="link-button" onClick={() => set({ filters: [...definition.filters, { field: source.fields[0].key, test: "is", value: "" }] })}>Ajouter un filtre</button>}
        </fieldset>
        <div className="fields">
          <Field label="Trier par"><select value={definition.sort ?? ""} onChange={(e) => set({ sort: e.target.value === "" ? null : Number(e.target.value) })}><option value="">Première colonne</option>{names.map((n, i) => <option key={i} value={i}>{n}</option>)}</select></Field>
          <Field label="Ordre"><select disabled={definition.sort === null} value={definition.descending ? "desc" : "asc"} onChange={(e) => set({ descending: e.target.value === "desc" })}><option value="asc">Croissant</option><option value="desc">Décroissant</option></select></Field>
          <Field label="Nom du rapport"><input required maxLength={120} value={name} onChange={(e) => setName(e.target.value)} /></Field>
        </div>
        <label className="check"><input type="checkbox" checked={definition.chart} onChange={(e) => set({ chart: e.target.checked })} /> Afficher aussi un graphique (une colonne qui regroupe et un calcul)</label>
        <label className="check"><input type="checkbox" checked={shared} onChange={(e) => setShared(e.target.checked)} /> Partager dans l'entreprise. Chacun n'y voit que les données auxquelles il a droit.</label>
        <div className="actions"><button disabled={busy || !ready}>Enregistrer</button>{saved.id && <button type="button" className="secondary" onClick={() => { setDefinition(start.id ? saved.definition : definition); setEditing(false); }}>Fermer</button>}</div>
      </form>}
      <Alert>{error}</Alert>
      {ready && <Rows path={`${path}/run${place}`} definition={clean} />}
      {saved.id && !editing && <Sending path={`${path}/${saved.id}/schedule`} />}
    </>
  );
}

function Rows({ path, definition }: { path: string; definition: Definition }) {
  const complete = definition.filters.every((f) => f.value !== "" || f.test.endsWith("empty"));
  const { data, error } = useLoad<Result>(complete ? path : "", definition);
  if (error) return <Alert>{error}</Alert>;
  if (!data) return complete ? <p>Chargement…</p> : null;
  const groups = data.columns.map((c, i) => i).filter((i) => !data.columns[i].measure);
  const measure = data.columns.findIndex((c) => c.measure && isNumber(c.type));
  return (
    <section className="panel" aria-label="Résultat">
      {data.from && <p className="muted">Du {show(data.from, "date")} au {show(data.to, "date")}.</p>}
      {definition.chart && groups.length === 1 && measure >= 0 && data.rows.length > 0 && <Bars data={data} group={groups[0]} measure={measure} />}
      <div className="table-wrap"><table>
        <thead><tr>{data.columns.map((c, i) => <th key={i} className={isNumber(c.type) ? "num" : ""}>{c.label}</th>)}</tr></thead>
        <tbody>
          {data.rows.map((r, n) => <tr key={n}>{r.map((v, i) => <td key={i} className={isNumber(data.columns[i].type) ? "num" : ""}>{show(v, data.columns[i].type)}</td>)}</tr>)}
          {!data.rows.length && <tr><td colSpan={data.columns.length}>Aucune donnée.</td></tr>}
        </tbody>
        {data.total_rows > 1 && Object.keys(data.totals).length > 0 && <tfoot><tr>{data.columns.map((c, i) => <th key={i} className={isNumber(c.type) ? "num" : ""}>{i in data.totals ? show(data.totals[i], c.type) : i === 0 ? "Total" : ""}</th>)}</tr></tfoot>}
      </table></div>
      <p className="muted">{data.total_rows > data.rows.length ? `Les ${data.rows.length} premières lignes sur ${data.total_rows.toLocaleString("fr-FR")}. Le total compte toutes les lignes, et l'export les contient toutes.` : `${data.total_rows} ligne${data.total_rows > 1 ? "s" : ""}.`}</p>
    </section>
  );
}

const MOST = 20; // bars

/** One bar for each group, from a common zero. The table below holds the same values. */
function Bars({ data, group, measure }: { data: Result; group: number; measure: number }) {
  const { label, type } = data.columns[measure];
  const rows = data.rows.slice(0, MOST).map((r) => ({ name: show(r[group], data.columns[group].type), value: Number(r[measure] ?? 0) }));
  const low = Math.min(0, ...rows.map((r) => r.value)), span = Math.max(0, ...rows.map((r) => r.value)) - low || 1;
  const at = (value: number) => ((value - low) / span) * 100;
  return (
    <figure className="bars" aria-label={`${label} par ${data.columns[group].label}`}>
      <figcaption>{label} par {data.columns[group].label.toLowerCase()}{data.total_rows > MOST && `, ${MOST} premières lignes`}</figcaption>
      {rows.map((r, i) => <div key={i} className="bar" title={`${r.name} : ${show(r.value, type)}`}>
        <span className="name">{r.name}</span>
        <span className="track"><i className={r.value < 0 ? "below" : ""} style={{ left: `${at(Math.min(0, r.value))}%`, width: `${Math.abs(at(r.value) - at(0))}%` }} /></span>
        <span className="value">{show(r.value, type)}</span>
      </div>)}
    </figure>
  );
}
