import { useState, type FormEvent } from "react";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";

type EntityInput = { code: string; name: string; country_code: string; currency_code: string; is_active: boolean };
type Entity = EntityInput & { id: string };
const empty: EntityInput = { code: "", name: "", country_code: "FR", currency_code: "EUR", is_active: true };

export function Entities({ tenantId, onChange }: { tenantId: string; onChange: () => void }) {
  const path = `/api/v1/tenants/${tenantId}/entities`;
  const { data, error, reload } = useLoad<{ items: Entity[] }>(path);
  const [form, setForm] = useState<EntityInput & { id?: string }>(empty);
  const { busy, error: actionError, run } = useAction();
  const set = (change: Partial<EntityInput>) => setForm({ ...form, ...change });

  const submit = (event: FormEvent) => {
    event.preventDefault();
    const { code, name, country_code, currency_code, is_active, id } = form;
    run(async () => {
      await api(id ? `${path}/${id}` : path, { code, name, country_code, currency_code, is_active }, id ? "PUT" : "POST");
      setForm(empty);
      reload();
      onChange();
    });
  };

  return (
    <>
      <h1>Sociétés</h1>
      <p className="muted">Chaque société a ses propres paramètres, sa numérotation et ses documents. Les clients et les produits sont communs.</p>
      <Alert>{error || actionError}</Alert>
      <form className="panel" onSubmit={submit}>
        <h2>{form.id ? "Modifier la société" : "Ajouter une société"}</h2>
        <div className="fields">
          <Field label="Code"><input required maxLength={20} pattern="[A-Za-z0-9][A-Za-z0-9_\-]*" value={form.code} onChange={(e) => set({ code: e.target.value })} /></Field>
          <Field label="Nom"><input required minLength={2} value={form.name} onChange={(e) => set({ name: e.target.value })} /></Field>
          <Field label="Pays (2 lettres)"><input required pattern="[A-Za-z]{2}" value={form.country_code} onChange={(e) => set({ country_code: e.target.value })} /></Field>
          <Field label="Devise (3 lettres)"><input required pattern="[A-Za-z]{3}" value={form.currency_code} onChange={(e) => set({ currency_code: e.target.value })} /></Field>
        </div>
        {form.id && <label className="check"><input type="checkbox" checked={form.is_active} onChange={(e) => set({ is_active: e.target.checked })} /> Société active</label>}
        <div className="actions"><button disabled={busy}>{form.id ? "Enregistrer" : "Ajouter"}</button>{form.id && <button type="button" className="secondary" onClick={() => setForm(empty)}>Annuler</button>}</div>
      </form>
      <section className="panel">
        <div className="table-wrap">
          <table>
            <thead><tr><th>Code</th><th>Nom</th><th>Pays</th><th>Devise</th><th>Statut</th><th /></tr></thead>
            <tbody>
              {data?.items.map((e) => (
                <tr key={e.id}>
                  <td>{e.code}</td><td>{e.name}</td><td>{e.country_code}</td><td>{e.currency_code}</td>
                  <td><span className={`status ${e.is_active ? "good" : "neutral"}`}>{e.is_active ? "Active" : "Inactive"}</span></td>
                  <td><button className="link-button" onClick={() => setForm(e)}>Modifier</button></td>
                </tr>
              ))}
              {!data && <tr><td colSpan={6}>Chargement…</td></tr>}
            </tbody>
          </table>
        </div>
      </section>
    </>
  );
}
