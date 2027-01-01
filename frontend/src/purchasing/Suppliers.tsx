import { useState } from "react";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad, useTarget } from "../lib/ui";
import type { Supplier } from "./types";

type Form = Omit<Supplier, "id">;
const empty: Form = {
  code: "", name: "", email: "", phone: "", siren: "", vat_number: "", iban: "", address: "", postal_code: "", city: "", country_code: "FR", payment_terms_days: 30, vat_on_payment: false, is_active: true,
};

export function Suppliers({ base, canWrite, target, onImport }: { base: string; canWrite: boolean; target?: string | null; onImport?: () => void }) {
  const { data, error, reload } = useLoad<{ items: Supplier[] }>(`${base}/suppliers`);
  const [editing, setEditing] = useState<{ id?: string; form: Form } | null>(null);
  const [search, setSearch] = useState("");
  const [inactive, setInactive] = useState(false);
  const { busy, error: saveError, run } = useAction();
  useTarget(target, data?.items, (s) => { setSearch(s.name); setInactive(!s.is_active); });

  if (editing) {
    const { id, form } = editing;
    const text = (key: keyof Form, label: string, props = {}) => (
      <Field label={label}><input value={String(form[key])} onChange={(e) => setEditing({ id, form: { ...form, [key]: e.target.value } })} {...props} /></Field>
    );
    return (
      <form className="panel" onSubmit={(e) => { e.preventDefault(); run(async () => {
        await api(`${base}/suppliers${id ? `/${id}` : ""}`, { ...form, payment_terms_days: Number(form.payment_terms_days) }, id ? "PUT" : "POST");
        setEditing(null);
        reload();
      }); }}>
        <h2>{id ? "Modifier le fournisseur" : "Nouveau fournisseur"}</h2>
        <Alert>{saveError}</Alert>
        <div className="fields">
          {text("code", "Code", { required: true, maxLength: 20, pattern: "[A-Za-z0-9_\\-]+" })}{text("name", "Raison sociale", { required: true })}{text("siren", "SIREN")}{text("vat_number", "N° de TVA")}
          {text("address", "Adresse")}{text("postal_code", "Code postal")}{text("city", "Ville")}{text("country_code", "Pays (code à 2 lettres)", { required: true, maxLength: 2, pattern: "[A-Za-z]{2}" })}
          {text("email", "Email", { type: "email" })}{text("phone", "Téléphone", { type: "tel" })}{text("iban", "IBAN")}
          {text("payment_terms_days", "Délai de paiement en jours", { type: "number", min: 0, max: 120, required: true })}
        </div>
        <label className="check"><input type="checkbox" checked={form.vat_on_payment} onChange={(e) => setEditing({ id, form: { ...form, vat_on_payment: e.target.checked } })} /> Prestataire de services : TVA déduite au paiement de ses factures</label>
        {id && <label className="check"><input type="checkbox" checked={!form.is_active} onChange={(e) => setEditing({ id, form: { ...form, is_active: !e.target.checked } })} /> Inactif</label>}
        <div className="actions"><button disabled={busy}>Enregistrer</button><button type="button" className="secondary" onClick={() => setEditing(null)}>Annuler</button></div>
      </form>
    );
  }
  const rows = data?.items.filter((s) => s.is_active !== inactive && `${s.code} ${s.name} ${s.city} ${s.siren}`.toLowerCase().includes(search.toLowerCase())) ?? [];
  return (
    <>
      <div className="title-row"><h1>Fournisseurs</h1>{canWrite && <div className="actions">{onImport && <button className="secondary" onClick={onImport}>Importer</button>}<button className="primary" onClick={() => setEditing({ form: empty })}>Nouveau fournisseur</button></div>}</div>
      <Alert>{error}</Alert>
      <section className="panel">
        <div className="filters">
          <input type="search" aria-label="Rechercher un fournisseur" placeholder="Rechercher…" value={search} onChange={(e) => setSearch(e.target.value)} />
          <label className="check"><input type="checkbox" checked={inactive} onChange={(e) => setInactive(e.target.checked)} /> Inactifs</label>
        </div>
        <div className="table-wrap"><table>
          <thead><tr><th>Code</th><th>Nom</th><th>Ville</th><th>Email</th><th>Délai</th><th /></tr></thead>
          <tbody>
            {rows.map(({ id, ...s }) => <tr key={id}><td>{s.code}</td><td>{s.name}</td><td>{s.city || "—"}</td><td>{s.email || "—"}</td><td>{s.payment_terms_days} jours</td>
              <td>{canWrite && <button className="link-button" aria-label={`Modifier ${s.name}`} onClick={() => setEditing({ id, form: s })}>Modifier</button>}</td></tr>)}
            {!rows.length && <tr><td colSpan={6}>{data ? "Aucun fournisseur." : "Chargement…"}</td></tr>}
          </tbody>
        </table></div>
      </section>
    </>
  );
}
