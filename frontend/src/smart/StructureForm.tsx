import { useState } from "react";
import { roleName } from "../company/labels";
import { api } from "../lib/api";
import { Alert, Field, useAction } from "../lib/ui";
import { KINDS, type Kind, type Role, type SavedStructure, type Structure, type StructureField } from "./types";

type Line = StructureField & { key: number; text: string }; // text: the options as they are typed, one per line
const FIELD: StructureField = { code: "", label: "", kind: "text", required: false, options: [], structure_id: null };
const NEW: Structure = { name: "", description: "", fields: [{ ...FIELD, label: "Nom", required: true }], amount_field: null, read_access: "author", read_roles: [], write_roles: [], is_active: true };

/** A code without accents, different from the others. An existing field keeps its own. */
function codeFor(label: string, taken: string[]) {
  const start = label.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase().replace(/[^a-z0-9]+/g, "_").replace(/^[^a-z]+|_+$/g, "").slice(0, 35) || "champ";
  let code = start;
  for (let i = 2; taken.includes(code); i++) code = `${start}_${i}`;
  return code;
}

export function StructureForm({ base, start, roles, structures, onClose }: { base: string; start: SavedStructure | null; roles: Role[]; structures: SavedStructure[]; onClose: () => void }) {
  const [form, setForm] = useState<Structure>(start ?? NEW);
  const [lines, setLines] = useState<Line[]>(() => (start ?? NEW).fields.map((f, key) => ({ ...f, key, text: f.options.join("\n") })));
  const [amount, setAmount] = useState<number | null>(() => lines.find((l) => l.code && l.code === start?.amount_field)?.key ?? null);
  const { busy, error, run } = useAction();
  const set = (change: Partial<Structure>) => setForm({ ...form, ...change });
  const line = (key: number, change: Partial<Line>) => setLines(lines.map((l) => (l.key === key ? { ...l, ...change } : l)));
  const move = (i: number) => setLines(lines.map((l, n) => (n === i - 1 ? lines[i] : n === i ? lines[i - 1] : l)));
  const measures = lines.filter((l) => l.kind === "number" || l.kind === "amount");
  const locked = (l: Line) => !!start?.records && !!l.code;
  const toggle = (list: string[], id: string) => (list.includes(id) ? list.filter((x) => x !== id) : [...list, id]);
  const save = () => run(async () => {
    const taken = [...(start?.fields.map((f) => f.code) ?? [])];
    const coded = lines.map((l) => { const code = l.code || codeFor(l.label, taken); taken.push(code); return { ...l, code }; });
    const fields = coded.map(({ code, label, kind, required, structure_id, text }) => ({ code, label, kind, required, structure_id: kind === "link" ? structure_id : null, options: kind === "choice" ? [...new Set(text.split("\n").map((o) => o.trim()).filter(Boolean))] : [] }));
    const { name, description, read_access, read_roles, write_roles, is_active } = form;
    const amount_field = coded.find((l) => l.key === amount && (l.kind === "number" || l.kind === "amount"))?.code ?? null;
    await api(`${base}/structures${start ? `/${start.id}` : ""}`, { name, description, fields, amount_field, read_access, read_roles: read_access === "roles" ? read_roles : [], write_roles, is_active }, start ? "PUT" : "POST");
    onClose();
  });
  const choices = (label: string, list: string[], change: (list: string[]) => void) => <fieldset className="choices"><legend>{label}</legend>
    {roles.map((r) => <label className="check" key={r.id}><input type="checkbox" checked={list.includes(r.id)} onChange={() => change(toggle(list, r.id))} /> {roleName(r)}</label>)}</fieldset>;
  return (
    <>
      <button className="link-button back" onClick={onClose}>← Créateur</button>
      <h1>{start ? `Modifier « ${start.name} »` : "Nouvel objet"}</h1>
      <form className="panel smart-form" onSubmit={(e) => { e.preventDefault(); save(); }}>
        <div className="fields">
          <Field label="Nom de l'objet"><input required minLength={2} maxLength={80} value={form.name} onChange={(e) => set({ name: e.target.value })} /></Field>
          <Field label="Description"><input maxLength={1000} value={form.description} onChange={(e) => set({ description: e.target.value })} /></Field>
        </div>
        <h2>Champs</h2>
        <p className="muted">Le premier champ sert de titre à chaque fiche.{!!start?.records && " Des fiches existent : le type des champs actuels ne change plus, et retirer un champ le masque sans effacer ses valeurs."}</p>
        {lines.map((l, i) => <fieldset className="smart-field" key={l.key}><legend>Champ {i + 1}</legend>
          <div className="fields">
            <Field label={`Libellé du champ ${i + 1}`}><input required maxLength={200} value={l.label} onChange={(e) => line(l.key, { label: e.target.value })} /></Field>
            <Field label={`Type du champ ${i + 1}`}><select disabled={locked(l)} value={l.kind} onChange={(e) => line(l.key, { kind: e.target.value as Kind })}>{Object.entries(KINDS).filter(([k]) => k !== "link" || structures.length > 0).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>
            {l.kind === "choice" && <Field label={`Choix du champ ${i + 1}, un par ligne`} wide><textarea required rows={3} value={l.text} onChange={(e) => line(l.key, { text: e.target.value })} /></Field>}
            {l.kind === "link" && <Field label={`Objet lié au champ ${i + 1}`}><select required disabled={locked(l)} value={l.structure_id ?? ""} onChange={(e) => line(l.key, { structure_id: e.target.value })}><option value="">Choisir…</option>{structures.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></Field>}
          </div>
          <label className="check"><input type="checkbox" checked={l.required} onChange={(e) => line(l.key, { required: e.target.checked })} /> Obligatoire</label>
          <div className="actions">
            {i > 0 && <button type="button" className="link-button" onClick={() => move(i)} aria-label={`Monter le champ ${i + 1}`}>Monter</button>}
            {lines.length > 1 && <button type="button" className="link-button" onClick={() => setLines(lines.filter((x) => x.key !== l.key))} aria-label={`Retirer le champ ${i + 1}`}>Retirer</button>}
          </div>
        </fieldset>)}
        {lines.length < 40 && <div className="actions"><button type="button" className="secondary" onClick={() => setLines([...lines, { ...FIELD, key: Math.max(...lines.map((l) => l.key)) + 1, text: "" }])}>Ajouter un champ</button></div>}
        <h2>Droits et validation</h2>
        <div className="fields">
          <Field label="Qui voit toutes les fiches"><select value={form.read_access} onChange={(e) => set({ read_access: e.target.value as Structure["read_access"] })}><option value="author">Les gestionnaires. Chacun voit les siennes</option><option value="roles">Certains rôles</option><option value="everyone">Tous les membres</option></select></Field>
          {!!measures.length && <Field label="Montant comparé aux seuils des circuits"><select value={amount ?? ""} onChange={(e) => setAmount(e.target.value === "" ? null : Number(e.target.value))}><option value="">Aucun</option>{measures.map((l) => <option key={l.key} value={l.key}>{l.label || "Sans libellé"}</option>)}</select></Field>}
        </div>
        {form.read_access === "roles" && choices("Rôles qui voient toutes les fiches", form.read_roles, (read_roles) => set({ read_roles }))}
        {choices("Qui peut ajouter une fiche (aucun rôle coché : tous les membres)", form.write_roles, (write_roles) => set({ write_roles }))}
        <label className="check"><input type="checkbox" checked={form.is_active} onChange={(e) => set({ is_active: e.target.checked })} /> Utiliser cet objet</label>
        <Alert>{error}</Alert>
        <div className="actions"><button disabled={busy}>Enregistrer</button><button type="button" className="secondary" onClick={onClose}>Annuler</button></div>
      </form>
    </>
  );
}
