import { useState } from "react";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import type { StructureField } from "./types";

type Item = { id: string; name: string };
type Structure = { id: string; name: string; description: string; fields: StructureField[]; is_active: boolean; entities: Item[] };
type Value = string | number | boolean | null;
type Row = { id: string; number: number; title: string; entity_id: string; status: keyof typeof STATUSES; decision_comment: string; data: Record<string, Value>; shown: Record<string, string | null>; author: string | null; created_at: string; can_edit: boolean };
type Choices = { people: Item[]; links: Record<string, Item[]> };
const STATUSES = { open: ["Enregistrée", "neutral"], pending: ["À valider", "info"], approved: ["Validée", ""], rejected: ["Refusée", "bad"] } as const;
const PAGE = 50;
const Badge = ({ status }: { status: Row["status"] }) => <span className={`status ${STATUSES[status][1]}`}>{STATUSES[status][0]}</span>;

/** The forms made in the « Créateur », for the people who use them. */
export function Forms({ base }: { base: string }) {
  const { data, error } = useLoad<Structure[]>(`${base}/structures`);
  const [chosen, setChosen] = useState<string | null>(null);
  const structure = data?.find((s) => s.id === chosen);
  if (structure) return <Records key={structure.id} path={`${base}/structures/${structure.id}`} structure={structure} onClose={() => setChosen(null)} />;
  return (
    <>
      <h1>Formulaires</h1>
      <p className="muted">Les demandes et les registres propres à votre entreprise.</p>
      <Alert>{error}</Alert>
      {!data && !error && <p>Chargement…</p>}
      {data && !data.length && <section className="panel"><p>Aucun formulaire pour le moment. Un gestionnaire peut en ajouter dans le Créateur.</p></section>}
      <div className="smart-cards">{data?.map((s) => <button key={s.id} onClick={() => setChosen(s.id)}><b>{s.name}</b>{s.description && <span>{s.description}</span>}{!s.entities.length && <span>Consultation seulement</span>}</button>)}</div>
    </>
  );
}

function Records({ path, structure, onClose }: { path: string; structure: Structure; onClose: () => void }) {
  const [search, setSearch] = useState("");
  const [status, setStatus] = useState("");
  const [page, setPage] = useState(0);
  const query = new URLSearchParams({ search, offset: String(page * PAGE), limit: String(PAGE), ...(status && { status }) });
  const { data, error, reload } = useLoad<{ total: number; items: Row[] }>(`${path}/records?${query}`);
  const [open, setOpen] = useState<Row | "new" | null>(null);
  const columns = structure.fields.slice(1).filter((f) => f.kind !== "long_text").slice(0, 4);
  const done = () => { setOpen(null); reload(); };
  if (open) return <Sheet path={path} structure={structure} row={open === "new" ? null : open} onClose={done} />;
  return (
    <>
      <button className="link-button back" onClick={onClose}>← Formulaires</button>
      <div className="title-row"><h1>{structure.name}</h1>{!!structure.entities.length && <button className="primary" onClick={() => setOpen("new")}>Nouvelle fiche</button>}</div>
      {structure.description && <p className="muted">{structure.description}</p>}
      <Alert>{error}</Alert>
      <section className="panel" aria-label="Fiches">
        <div className="fields">
          <Field label="Rechercher"><input type="search" maxLength={100} value={search} onChange={(e) => { setSearch(e.target.value); setPage(0); }} /></Field>
          <Field label="État"><select value={status} onChange={(e) => { setStatus(e.target.value); setPage(0); }}><option value="">Tous</option>{Object.entries(STATUSES).map(([k, [v]]) => <option key={k} value={k}>{v}</option>)}</select></Field>
        </div>
        <div className="table-wrap"><table>
          <thead><tr><th>N°</th><th>{structure.fields[0].label}</th>{columns.map((f) => <th key={f.code} className={f.kind === "amount" || f.kind === "number" ? "num" : ""}>{f.label}</th>)}<th>État</th></tr></thead>
          <tbody>
            {data?.items.map((r) => <tr key={r.id}><td>{r.number}</td><td className="text"><button className="link-button" onClick={() => setOpen(r)}>{r.shown[structure.fields[0].code] ?? r.title}</button><small className="sub muted">{r.author ?? "Compte supprimé"}</small></td>
              {columns.map((f) => <td key={f.code} className={f.kind === "amount" || f.kind === "number" ? "num" : ""}>{r.shown[f.code]}</td>)}<td><Badge status={r.status} /></td></tr>)}
            {data && !data.items.length && <tr><td colSpan={columns.length + 3}>Aucune fiche.</td></tr>}
          </tbody>
        </table></div>
        {data && data.total > PAGE && <div className="actions"><button className="secondary" disabled={!page} onClick={() => setPage(page - 1)}>Précédentes</button><button className="secondary" disabled={(page + 1) * PAGE >= data.total} onClick={() => setPage(page + 1)}>Suivantes</button></div>}
      </section>
    </>
  );
}

function Sheet({ path, structure, row, onClose }: { path: string; structure: Structure; row: Row | null; onClose: () => void }) {
  const [editing, setEditing] = useState(!row);
  const [values, setValues] = useState<Record<string, Value>>(row?.data ?? {});
  const [entity, setEntity] = useState(row?.entity_id ?? structure.entities[0]?.id ?? "");
  const pointing = structure.fields.some((f) => f.kind === "person" || f.kind === "link");
  const { data: choices, error: choicesError } = useLoad<Choices>(editing && pointing ? `${path}/choices` : "");
  const { busy, error, run } = useAction();
  const back = <button className="link-button back" onClick={onClose}>← {structure.name}</button>;
  if (!editing && row) return (
    <>
      {back}
      <div className="title-row"><h1>N° {row.number} <Badge status={row.status} /></h1></div>
      <Alert>{error}</Alert>
      {row.decision_comment && <div className="notice banner">{row.decision_comment}</div>}
      <section className="panel" aria-label="Fiche"><dl className="smart-sheet">{structure.fields.map((f) => <div key={f.code}><dt>{f.label}</dt><dd>{row.shown[f.code] ?? "Non renseigné"}</dd></div>)}</dl>
        <p className="muted">Ajoutée par {row.author ?? "un compte supprimé"} le {new Date(row.created_at).toLocaleDateString("fr-FR")}.</p>
        {row.can_edit && <div className="actions"><button className="primary" onClick={() => setEditing(true)}>Modifier</button>
          <button className="secondary" disabled={busy} onClick={() => run(async () => { await api(`${path}/records/${row.id}`, undefined, "DELETE"); onClose(); })}>Supprimer</button></div>}
      </section>
    </>
  );
  const input = (f: StructureField) => {
    const value = values[f.code];
    const text = value === null || value === undefined ? "" : String(value);
    const common = { required: f.required, value: text, onChange: (e: { target: { value: string } }) => setValues({ ...values, [f.code]: e.target.value || null }) };
    const current = row?.data[f.code], known = f.kind === "person" ? choices?.people : choices?.links[f.code];
    const items = known && current && !known.some((x) => x.id === current) ? [{ id: String(current), name: row?.shown[f.code] ?? "" }, ...known] : known ?? [];
    switch (f.kind) {
      case "long_text": return <textarea rows={4} maxLength={5000} {...common} />;
      case "number": return <input type="number" step="any" {...common} />;
      case "amount": return <input type="number" step="0.01" {...common} />;
      case "date": return <input type="date" {...common} />;
      case "email": return <input type="email" maxLength={200} {...common} />;
      case "choice": return <select {...common}><option value="">Choisir…</option>{[...new Set([...f.options, ...(text ? [text] : [])])].map((o) => <option key={o}>{o}</option>)}</select>;
      case "person": case "link": return <select {...common}><option value="">Choisir…</option>{items.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}</select>;
      default: return <input maxLength={200} {...common} />;
    }
  };
  return (
    <>
      {back}
      <h1>{row ? `Modifier la fiche n° ${row.number}` : "Nouvelle fiche"}</h1>
      {row?.status === "pending" && <div className="notice banner">Une modification fait recommencer la validation depuis la première étape.</div>}
      <form className="panel" onSubmit={(e) => { e.preventDefault(); run(async () => {
        const data = Object.fromEntries(structure.fields.map((f) => [f.code, values[f.code] ?? null]));
        await api(`${path}/records${row ? `/${row.id}` : ""}`, { entity_id: entity, data }, row ? "PUT" : "POST");
        onClose();
      }); }}>
        <Alert>{error || choicesError}</Alert>
        <div className="fields">
          {structure.entities.length > 1 && <Field label="Société"><select value={entity} onChange={(e) => setEntity(e.target.value)}>{structure.entities.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}</select></Field>}
          {structure.fields.map((f) => f.kind === "boolean"
            ? <label className="check" key={f.code}><input type="checkbox" required={f.required} checked={values[f.code] === true} onChange={(e) => setValues({ ...values, [f.code]: e.target.checked })} /> {f.label}</label>
            : <Field key={f.code} label={f.required ? `${f.label} (obligatoire)` : f.label} wide={f.kind === "long_text"}>{input(f)}</Field>)}
        </div>
        <div className="actions"><button disabled={busy || (pointing && !choices)}>Enregistrer</button><button type="button" className="secondary" onClick={onClose}>Annuler</button></div>
      </form>
    </>
  );
}
