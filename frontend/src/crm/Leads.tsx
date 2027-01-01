import { useState } from "react";
import { decimal } from "../billing/types";
import { api, type EntityAccess } from "../lib/api";
import { Alert, Field, useAction, useLoad, useTarget } from "../lib/ui";
import { ActivityForm, newActivity } from "./Activities";
import { Duplicates } from "./Duplicates";
import { LEAD_STATUSES, type Choices, type Lead } from "./types";

type Form = Omit<Lead, "id" | "owner" | "customer_id" | "created_at" | "owner_user_id"> & { id?: string; owner_user_id: string };

export function Leads({ base, writable, userId, target, onImport }: { base: string; writable: EntityAccess[]; userId: string; target?: string | null; onImport?: () => void }) {
  const { data, error, reload } = useLoad<{ items: Lead[] }>(`${base}/crm/leads`);
  const choices = useLoad<Choices>(`${base}/crm/choices`).data;
  const [form, setForm] = useState<Form | null>(null);
  const [converting, setConverting] = useState<Lead | null>(null);
  const [planning, setPlanning] = useState<Lead | null>(null);
  const [status, setStatus] = useState("");
  const [search, setSearch] = useState("");
  useTarget(target, data?.items, (l) => { setSearch(l.company_name); setStatus(l.status); });
  const { busy, error: saveError, run } = useAction();
  const active = writable.filter((e) => e.is_active);
  const close = () => { setForm(null); setConverting(null); setPlanning(null); };
  const done = () => { close(); reload(); };
  const set = (change: Partial<Form>) => form && setForm({ ...form, ...change });
  const edit = ({ id, company_name, contact_name, email, phone, source, notes, status, owner_user_id }: Lead) => { close(); setForm({ id, company_name, contact_name, email, phone, source, notes, status, owner_user_id: owner_user_id ?? "" }); };
  const rows = data?.items.filter((l) => (status ? l.status === status : l.status === "new" || l.status === "contacted") && `${l.company_name} ${l.contact_name ?? ""} ${l.email ?? ""}`.toLowerCase().includes(search.toLowerCase())) ?? [];
  return (
    <>
      <div className="title-row"><h1>Prospects</h1>{writable.length > 0 && !form && <div className="actions">{onImport && <button className="secondary" onClick={onImport}>Importer</button>}<button className="primary" onClick={() => { close(); setForm({ company_name: "", contact_name: "", email: "", phone: "", source: "", notes: "", status: "new", owner_user_id: userId }); }}>Nouveau prospect</button></div>}</div>
      <Alert>{error}</Alert>
      {form && <form className="panel" onSubmit={(e) => { e.preventDefault(); const { id, ...f } = form; run(async () => { await api(`${base}/crm/leads${id ? `/${id}` : ""}`, { ...f, owner_user_id: f.owner_user_id || null }, id ? "PUT" : "POST"); done(); }); }}>
        <h2>{form.id ? "Modifier le prospect" : "Nouveau prospect"}</h2>
        <Alert>{saveError}</Alert>
        <div className="fields">
          <Field label="Entreprise"><input required maxLength={500} value={form.company_name} onChange={(e) => set({ company_name: e.target.value })} /></Field>
          <Field label="Contact"><input value={form.contact_name} onChange={(e) => set({ contact_name: e.target.value })} /></Field>
          <Field label="Email"><input type="email" value={form.email} onChange={(e) => set({ email: e.target.value })} /></Field>
          <Field label="Téléphone"><input type="tel" value={form.phone} onChange={(e) => set({ phone: e.target.value })} /></Field>
          <Field label="Origine (salon, site web…)"><input value={form.source} onChange={(e) => set({ source: e.target.value })} /></Field>
          <Field label="État"><select value={form.status} onChange={(e) => set({ status: e.target.value as Lead["status"] })}>{Object.entries(LEAD_STATUSES).filter(([k]) => k !== "converted").map(([k, [label]]) => <option key={k} value={k}>{label}</option>)}</select></Field>
          <Field label="Suivi par"><select value={form.owner_user_id} onChange={(e) => set({ owner_user_id: e.target.value })}><option value="">Personne</option>{choices?.owners.map((o) => <option key={o.id} value={o.id}>{o.email}</option>)}</select></Field>
          <Field label="Notes" wide><textarea rows={2} maxLength={2000} value={form.notes} onChange={(e) => set({ notes: e.target.value })} /></Field>
        </div>
        <Duplicates base={base} name={form.company_name} email={form.email ?? ""} phone={form.phone} except={form.id} />
        <div className="actions"><button disabled={busy}>Enregistrer</button><button type="button" className="secondary" onClick={close}>Annuler</button></div>
      </form>}
      {planning && choices && <ActivityForm key={planning.id} base={base} start={newActivity({ lead_id: planning.id }, userId)} owners={choices.owners} onDone={done} onCancel={close} />}
      {converting && choices && <form className="panel" key={converting.id} onSubmit={(e) => {
        e.preventDefault(); const f = new FormData(e.currentTarget);
        run(async () => { await api(`${base}/crm/leads/${converting.id}/convert`, { entity_id: f.get("entity") ?? active[0].id, customer_id: f.get("customer") || null, name: f.get("name"), expected_value: decimal(String(f.get("value"))) || "0" }); done(); });
      }}>
        <h2>{converting.company_name} devient client</h2>
        <Alert>{saveError}</Alert>
        <div className="fields">
          <Field label="Fiche client"><select name="customer"><option value="">Créer une fiche : {converting.company_name}</option>{choices.customers.filter((c) => !c.archived).map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></Field>
          <Field label="Nom de l'affaire"><input name="name" required maxLength={500} /></Field>
          <Field label="Montant HT estimé (€)"><input name="value" inputMode="decimal" /></Field>
          {active.length > 1 && <Field label="Société"><select name="entity">{active.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}</select></Field>}
        </div>
        <Duplicates base={base} name={converting.company_name} email={converting.email ?? ""} phone={converting.phone} except={converting.id} />
        <div className="actions"><button disabled={busy}>Créer le client et l'opportunité</button><button type="button" className="secondary" onClick={close}>Annuler</button></div>
      </form>}
      <section className="panel">
        <div className="filters"><input type="search" aria-label="Rechercher un prospect" placeholder="Rechercher…" value={search} onChange={(e) => setSearch(e.target.value)} /><select aria-label="État" value={status} onChange={(e) => setStatus(e.target.value)}><option value="">À suivre</option>{Object.entries(LEAD_STATUSES).map(([k, [label]]) => <option key={k} value={k}>{label}</option>)}</select></div>
        <div className="table-wrap"><table>
          <thead><tr><th>Entreprise</th><th>Contact</th><th>Origine</th><th>Suivi par</th><th>État</th><th /></tr></thead>
          <tbody>
            {rows.map((l) => <tr key={l.id}><td>{l.company_name}{l.notes && <div className="muted text">{l.notes}</div>}</td><td>{l.contact_name || "—"}<div className="muted">{[l.email, l.phone].filter(Boolean).join(" · ")}</div></td><td>{l.source || "—"}</td><td>{l.owner ?? "—"}</td>
              <td><span className={`status ${LEAD_STATUSES[l.status][1]}`}>{LEAD_STATUSES[l.status][0]}</span></td>
              <td>{writable.length > 0 && l.status !== "converted" && <div className="row-actions">
                {active.length > 0 && <button className="link-button" aria-label={`Convertir en client : ${l.company_name}`} onClick={() => { close(); setConverting(l); }}>Convertir en client</button>}
                <button className="link-button" aria-label={`Planifier une activité : ${l.company_name}`} onClick={() => { close(); setPlanning(l); }}>Planifier</button>
                <button className="link-button" aria-label={`Modifier : ${l.company_name}`} onClick={() => edit(l)}>Modifier</button></div>}</td></tr>)}
            {!rows.length && <tr><td colSpan={6}>{data ? "Aucun prospect." : "Chargement…"}</td></tr>}
          </tbody>
        </table></div>
      </section>
    </>
  );
}
