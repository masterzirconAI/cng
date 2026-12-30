import { useState } from "react";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";

const MODULES: Record<string, string> = {
  finance: "Finance", hr: "Ressources humaines", time_tracking: "Temps", payroll: "Paie", procurement: "Achats", inventory: "Stock", crm: "CRM", projects: "Projets",
  documents: "Documents", workflows: "Workflows", ai: "Agents IA",
};
type Package = { id?: string; code: string; name: string; max_users: number; features: string[]; is_active: boolean; tenants?: number };
const NEW: Package = { code: "", name: "", max_users: 10, features: [], is_active: true };

export function Packages() {
  const path = "/api/v1/package-settings";
  const { data, error, reload } = useLoad<{ items: Package[] }>(path);
  const [form, setForm] = useState<Package | null>(null);
  const { busy, error: saveError, run } = useAction();
  const set = (change: Partial<Package>) => form && setForm({ ...form, ...change });
  return (
    <>
      <div className="title-row"><h1>Offres</h1>{!form && <button className="primary" onClick={() => setForm(NEW)}>Nouvelle offre</button>}</div>
      <Alert>{error || saveError}</Alert>
      {form && <form className="panel" onSubmit={(e) => { e.preventDefault(); run(async () => {
        const { id, code, name, max_users, features, is_active } = form;
        await api(id ? `${path}/${id}` : path, { code, name, max_users, features, is_active }, id ? "PUT" : "POST");
        setForm(null);
        reload();
      }); }}>
        <h2>{form.id ? `Modifier ${form.name}` : "Nouvelle offre"}</h2>
        {!!form.tenants && <div className="notice banner">Ce changement s'applique tout de suite à {form.tenants} entreprise{form.tenants > 1 ? "s" : ""}. Les données d'un module retiré restent consultables.</div>}
        <div className="fields">
          <Field label="Code"><input required pattern="[A-Za-z0-9_\-]{2,30}" value={form.code} onChange={(e) => set({ code: e.target.value.toUpperCase() })} /></Field>
          <Field label="Nom"><input required minLength={2} maxLength={60} value={form.name} onChange={(e) => set({ name: e.target.value })} /></Field>
          <Field label="Utilisateurs au maximum"><input type="number" required min={1} max={1000000} value={form.max_users} onChange={(e) => set({ max_users: Number(e.target.value) })} /></Field>
        </div>
        <fieldset className="choices"><legend>Modules compris</legend>
          {Object.entries(MODULES).map(([k, v]) => <label className="check" key={k}><input type="checkbox" checked={form.features.includes(k)} onChange={(e) => set({ features: e.target.checked ? [...form.features, k] : form.features.filter((f) => f !== k) })} /> {v}</label>)}
        </fieldset>
        <label className="check"><input type="checkbox" checked={form.is_active} onChange={(e) => set({ is_active: e.target.checked })} /> Proposer cette offre</label>
        <div className="actions"><button disabled={busy}>Enregistrer</button><button type="button" className="secondary" onClick={() => setForm(null)}>Annuler</button></div>
      </form>}
      <section className="panel"><div className="table-wrap"><table>
        <thead><tr><th>Offre</th><th>Code</th><th className="num">Utilisateurs</th><th>Modules</th><th className="num">Entreprises</th><th /></tr></thead>
        <tbody>
          {data?.items.map((p) => <tr key={p.id}><td>{p.name}{!p.is_active && <> <span className="status neutral">Retirée</span></>}</td><td>{p.code}</td><td className="num">{p.max_users?.toLocaleString("fr-FR")}</td>
            <td className="text">{p.features.map((f) => MODULES[f]).join(", ") || "Aucun"}</td><td className="num">{p.tenants}</td>
            <td><button className="link-button" aria-label={`Modifier l'offre ${p.name}`} onClick={() => setForm(p)}>Modifier</button></td></tr>)}
          {!data && <tr><td colSpan={6}>Chargement…</td></tr>}
        </tbody>
      </table></div></section>
    </>
  );
}

type Addon = { code: string; name: string; seats: number; user_ids: string[] };

/** How many people of a company can hold each licence. */
export function Seats({ tenant, onClose }: { tenant: { id: string; legal_name: string }; onClose: () => void }) {
  const path = `/api/v1/tenant-licences/${tenant.id}`;
  const { data, error, reload } = useLoad<{ items: Addon[] }>(path);
  const [notice, setNotice] = useState("");
  const { busy, error: saveError, run } = useAction();
  return (
    <section className="panel" aria-label="Licences">
      <div className="title-row"><h2>Licences de {tenant.legal_name}</h2><button className="secondary" onClick={onClose}>Fermer</button></div>
      <Alert>{error || saveError}</Alert>
      {notice && <div className="success banner" role="status">{notice}</div>}
      {data?.items.map((a) => (
        <form key={a.code} onSubmit={(e) => { e.preventDefault(); const seats = Number(new FormData(e.currentTarget).get("seats")); run(async () => { setNotice(""); await api(`${path}/${a.code}`, { seats }, "PUT"); setNotice("Licences enregistrées."); reload(); }); }}>
          <Field label={`${a.name} (${a.user_ids.length} attribuée${a.user_ids.length > 1 ? "s" : ""})`}><input name="seats" type="number" required min={a.user_ids.length} max={1000000} defaultValue={a.seats} /></Field>
          <div className="actions"><button disabled={busy}>Enregistrer les licences</button></div>
        </form>
      ))}
    </section>
  );
}
