import { useState } from "react";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { roleName } from "../company/labels";

type Step = { name: string; kind: "manager" | "role" | "person"; role_id: string | null; user_id: string | null };
type Circuit = { id?: string; name: string; subject: string; entity_id: string | null; structure_id: string | null; minimum: number; is_active: boolean; steps: Step[]; pending?: number };
type Data = { licensed: boolean; circuits: Circuit[]; roles: { id: string; name: string; code: string }[]; people: { id: string; email: string }[]; entities: { id: string; name: string }[]; structures: { id: string; name: string; has_amount: boolean }[] };
const SUBJECTS: Record<string, string> = { purchase_order: "Commandes fournisseurs", supplier_invoice: "Factures fournisseurs", expense: "Notes de frais", leave: "Congés" };
const STEP: Step = { name: "", kind: "manager", role_id: null, user_id: null };
const NEW: Circuit = { name: "", subject: "purchase_order", entity_id: null, structure_id: null, minimum: 0, is_active: true, steps: [STEP] };

/** Who must approve what. The order of the steps is the order of the decisions. */
export function Circuits({ base }: { base: string }) {
  const path = `${base}/approvals/circuits`;
  const { data, error, reload } = useLoad<Data>(path);
  const [form, setForm] = useState<Circuit | null>(null);
  const { busy, error: saveError, run } = useAction();
  const set = (change: Partial<Circuit>) => form && setForm({ ...form, ...change });
  const step = (i: number, change: Partial<Step>) => form && set({ steps: form.steps.map((s, n) => (n === i ? { ...s, ...change } : s)) });
  const save = (c: Circuit) => run(async () => {
    const { id, name, subject, entity_id, structure_id, minimum, is_active, steps } = c;
    await api(id ? `${path}/${id}` : path, { name, subject, entity_id, structure_id, minimum, is_active, steps }, id ? "PUT" : "POST");
    setForm(null);
    reload();
  });
  const who = (s: Step) => s.kind === "manager" ? "responsable direct" : s.kind === "role" ? roleName(data!.roles.find((r) => r.id === s.role_id) ?? { code: "" }) : data!.people.find((p) => p.id === s.user_id)?.email ?? "personne partie";
  const from = (c: Circuit) => !Number(c.minimum) ? "Toujours" : `À partir de ${Number(c.minimum).toLocaleString("fr-FR")} ${c.subject === "leave" ? "jour(s)" : c.structure_id ? "" : "€"}`;
  return (
    <>
      <div className="title-row"><h1>Circuits de validation</h1>{data?.licensed && !form && <button className="primary" onClick={() => setForm(NEW)}>Nouveau circuit</button>}</div>
      <p className="muted">Sans circuit, chaque module garde sa règle habituelle. Personne ne valide sa propre demande : si une étape n'a pas de valideur, un administrateur décide.</p>
      <Alert>{error || saveError}</Alert>
      {data && !data.licensed && <div className="notice banner">L'offre de votre entreprise ne comprend pas les circuits de validation.</div>}
      {form && data && <form className="panel" onSubmit={(e) => { e.preventDefault(); save(form); }}>
        <h2>{form.id ? "Modifier le circuit" : "Nouveau circuit"}</h2>
        {!!form.pending && <div className="notice banner">{form.pending} demande{form.pending > 1 ? "s" : ""} en cours garde{form.pending > 1 ? "nt" : ""} les anciennes étapes.</div>}
        <div className="fields">
          <Field label="Nom du circuit"><input required maxLength={200} value={form.name} onChange={(e) => set({ name: e.target.value })} /></Field>
          <Field label="Pour"><select value={form.structure_id ?? form.subject} onChange={(e) => { const s = data.structures.find((x) => x.id === e.target.value); set(s ? { subject: "record", structure_id: s.id, minimum: s.has_amount ? form.minimum : 0 } : { subject: e.target.value, structure_id: null }); }}>{Object.entries(SUBJECTS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}{!!data.structures.length && <optgroup label="Vos objets">{data.structures.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</optgroup>}</select></Field>
          <Field label="Société"><select value={form.entity_id ?? ""} onChange={(e) => set({ entity_id: e.target.value || null })}><option value="">Toutes</option>{data.entities.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}</select></Field>
          {(!form.structure_id || data.structures.find((s) => s.id === form.structure_id)?.has_amount) && <Field label={form.structure_id ? "À partir de" : form.subject === "leave" ? "À partir de (jours)" : form.subject === "expense" ? "À partir de (€)" : "À partir de (€ HT)"}><input type="number" required min={0} max={999999999} step={form.subject === "leave" ? 0.5 : 0.01} value={form.minimum} onChange={(e) => set({ minimum: Number(e.target.value) })} /></Field>}
        </div>
        {form.steps.map((s, i) => <fieldset className="choices" key={i}><legend>Étape {i + 1}</legend>
          <div className="fields">
            <Field label={`Nom de l'étape ${i + 1}`}><input required maxLength={200} value={s.name} onChange={(e) => step(i, { name: e.target.value })} /></Field>
            <Field label={`Valideur de l'étape ${i + 1}`}><select value={s.kind} onChange={(e) => step(i, { kind: e.target.value as Step["kind"], role_id: null, user_id: null })}><option value="manager">Responsable direct</option><option value="role">Un rôle</option><option value="person">Une personne</option></select></Field>
            {s.kind === "role" && <Field label={`Rôle de l'étape ${i + 1}`}><select required value={s.role_id ?? ""} onChange={(e) => step(i, { role_id: e.target.value })}><option value="">Choisir…</option>{data.roles.map((r) => <option key={r.id} value={r.id}>{roleName(r)}</option>)}</select></Field>}
            {s.kind === "person" && <Field label={`Personne de l'étape ${i + 1}`}><select required value={s.user_id ?? ""} onChange={(e) => step(i, { user_id: e.target.value })}><option value="">Choisir…</option>{data.people.map((p) => <option key={p.id} value={p.id}>{p.email}</option>)}</select></Field>}
          </div>
          {form.steps.length > 1 && <button type="button" className="link-button" onClick={() => set({ steps: form.steps.filter((_, n) => n !== i) })}>Retirer l'étape {i + 1}</button>}
        </fieldset>)}
        {form.steps.length < 10 && <div className="actions"><button type="button" className="secondary" onClick={() => set({ steps: [...form.steps, STEP] })}>Ajouter une étape</button></div>}
        <label className="check"><input type="checkbox" checked={form.is_active} onChange={(e) => set({ is_active: e.target.checked })} /> Utiliser ce circuit</label>
        <div className="actions"><button disabled={busy}>Enregistrer</button><button type="button" className="secondary" onClick={() => setForm(null)}>Annuler</button></div>
      </form>}
      <section className="panel"><p className="muted">Si plusieurs circuits conviennent, celui de la société passe avant, puis celui qui a le seuil le plus élevé.</p><div className="table-wrap"><table>
        <thead><tr><th>Circuit</th><th>Pour</th><th>Seuil</th><th>Étapes</th><th className="num">En cours</th><th /></tr></thead>
        <tbody>
          {data?.circuits.map((c) => <tr key={c.id}><td className="text">{c.name}{!c.is_active && <> <span className="status neutral">Inactif</span></>}</td>
            <td>{c.structure_id ? data.structures.find((s) => s.id === c.structure_id)?.name : SUBJECTS[c.subject]}{c.entity_id && <small className="sub muted">{data.entities.find((x) => x.id === c.entity_id)?.name}</small>}</td><td>{from(c)}</td>
            <td className="text">{c.steps.map((s, i) => `${i + 1}. ${s.name} (${who(s)})`).join("\n")}</td><td className="num">{c.pending}</td>
            <td className="row-actions">{data.licensed && <button className="link-button" aria-label={`Modifier le circuit ${c.name}`} onClick={() => setForm(c)}>Modifier</button>}
              <button className="link-button" disabled={busy} aria-label={`Supprimer le circuit ${c.name}`} onClick={() => run(async () => { await api(`${path}/${c.id}`, undefined, "DELETE"); reload(); })}>Supprimer</button></td></tr>)}
          {data && !data.circuits.length && <tr><td colSpan={6}>Aucun circuit pour le moment.</td></tr>}
        </tbody>
      </table></div></section>
    </>
  );
}
