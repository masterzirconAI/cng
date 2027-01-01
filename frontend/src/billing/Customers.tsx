import { Duplicates } from "../crm/Duplicates";
import { useState, type FormEvent } from "react";
import { api } from "../lib/api";
import type { Customer, CustomerInput } from "./types";
import { Alert, Field, useAction, useLoad, useTarget } from "../lib/ui";

const empty: CustomerInput = {
  kind: "company", name: "", email: "", phone: "", siren: "", vat_number: "", address: "", postal_code: "", city: "",
  country_code: "FR", delivery_address: "", einvoice_address: "", payment_terms_days: null, archived: false,
};
const pick = (c: Customer) => Object.fromEntries(Object.keys(empty).map((k) => [k, c[k as keyof CustomerInput]])) as CustomerInput;

export function Customers({ base, canWrite, target, onImport }: { base: string; canWrite: boolean; target?: string | null; onImport?: () => void }) {
  const { data, error, reload } = useLoad<{ items: Customer[] }>(`${base}/customers`);
  const [editing, setEditing] = useState<{ id?: string; form: CustomerInput } | null>(null);
  const [search, setSearch] = useState("");
  const [archived, setArchived] = useState(false);
  const { busy, error: saveError, run } = useAction();
  useTarget(target, data?.items, (c) => { setSearch(c.name); setArchived(c.archived); });

  if (editing) {
    const { id, form } = editing;
    const set = (change: Partial<CustomerInput>) => setEditing({ id, form: { ...form, ...change } });
    const submit = (event: FormEvent) => {
      event.preventDefault();
      run(async () => {
        await api(`${base}/customers${id ? `/${id}` : ""}`, form, id ? "PUT" : "POST");
        setEditing(null);
        reload();
      });
    };
    const company = form.kind === "company";
    return (
      <form className="panel" onSubmit={submit}>
        <h2>{id ? "Modifier le client" : "Nouveau client"}</h2>
        <Alert>{saveError}</Alert>
        <div className="fields">
          <Field label="Type"><select value={form.kind} onChange={(e) => set({ kind: e.target.value as CustomerInput["kind"] })}><option value="company">Entreprise</option><option value="individual">Particulier</option></select></Field>
          <Field label={company ? "Raison sociale" : "Nom et prénom"}><input required value={form.name} onChange={(e) => set({ name: e.target.value })} /></Field>
          <Field label="Adresse" wide><input value={form.address} onChange={(e) => set({ address: e.target.value })} /></Field>
          <Field label="Code postal"><input value={form.postal_code} onChange={(e) => set({ postal_code: e.target.value })} /></Field>
          <Field label="Ville"><input value={form.city} onChange={(e) => set({ city: e.target.value })} /></Field>
          <Field label="Pays (code à 2 lettres)"><input required pattern="[A-Za-z]{2}" maxLength={2} value={form.country_code} onChange={(e) => set({ country_code: e.target.value.toUpperCase() })} /></Field>
          <Field label="Adresse de livraison, si différente"><input value={form.delivery_address} onChange={(e) => set({ delivery_address: e.target.value })} /></Field>
          {company && <Field label="SIREN"><input inputMode="numeric" value={form.siren} onChange={(e) => set({ siren: e.target.value })} /></Field>}
          {company && <Field label="N° de TVA"><input value={form.vat_number} onChange={(e) => set({ vat_number: e.target.value })} /></Field>}
          {company && <Field label="Adresse de facturation électronique (vide : le SIREN)"><input value={form.einvoice_address} onChange={(e) => set({ einvoice_address: e.target.value })} /></Field>}
          <Field label="Email"><input type="email" value={form.email} onChange={(e) => set({ email: e.target.value })} /></Field>
          <Field label="Téléphone"><input type="tel" value={form.phone} onChange={(e) => set({ phone: e.target.value })} /></Field>
          <Field label="Délai de paiement en jours (vide : délai habituel)"><input type="number" min={0} max={60} value={form.payment_terms_days ?? ""} onChange={(e) => set({ payment_terms_days: e.target.value === "" ? null : Number(e.target.value) })} /></Field>
        </div>
        {id && <label className="check"><input type="checkbox" checked={form.archived} onChange={(e) => set({ archived: e.target.checked })} /> Archivé</label>}
        <Duplicates base={base.replace(/\/billing$/, "")} name={form.name} email={form.email} phone={form.phone} siren={company ? form.siren : ""} except={id} />
        <div className="actions"><button disabled={busy}>Enregistrer</button><button type="button" className="secondary" onClick={() => setEditing(null)}>Annuler</button></div>
      </form>
    );
  }

  const rows = data?.items.filter((c) => c.archived === archived && `${c.name} ${c.city} ${c.siren}`.toLowerCase().includes(search.toLowerCase())) ?? [];
  return (
    <>
      <div className="title-row"><h1>Clients</h1>{canWrite && <div className="actions">{onImport && <button className="secondary" onClick={onImport}>Importer</button>}<button className="primary" onClick={() => setEditing({ form: empty })}>Nouveau client</button></div>}</div>
      <Alert>{error}</Alert>
      <section className="panel">
        <div className="filters">
          <input type="search" aria-label="Rechercher un client" placeholder="Rechercher…" value={search} onChange={(e) => setSearch(e.target.value)} />
          <label className="check"><input type="checkbox" checked={archived} onChange={(e) => setArchived(e.target.checked)} /> Archivés</label>
        </div>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Nom</th><th>Ville</th><th>SIREN</th><th>Email</th><th /></tr></thead>
            <tbody>
              {rows.map((c) => <tr key={c.id}><td>{c.name}</td><td>{c.city || "—"}</td><td>{c.siren || "—"}</td><td>{c.email || "—"}</td><td>{canWrite && <button className="link-button" onClick={() => setEditing({ id: c.id, form: pick(c) })}>Modifier</button>}</td></tr>)}
              {!rows.length && <tr><td colSpan={5}>{data ? "Aucun client." : "Chargement…"}</td></tr>}
            </tbody>
          </table>
        </div>
      </section>
    </>
  );
}
