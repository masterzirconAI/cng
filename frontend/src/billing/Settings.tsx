import { useEffect, useState, type FormEvent } from "react";
import { api, type EntityAccess } from "../lib/api";
import type { Profile } from "./types";
import { Alert, Field, useAction, useLoad } from "../lib/ui";

const defaults: Profile = {
  legal_name: "", legal_form: "", share_capital: "", siren: "", rcs: "", vat_number: "", address: "", postal_code: "", city: "",
  country_code: "FR", email: "", phone: "", iban: "", einvoice_address: "", vat_exempt: false, vat_exempt_note: "TVA non applicable, art. 293 B du CGI",
  vat_on_debits: false, payment_terms_days: 30, late_penalty: "Taux de refinancement de la BCE majoré de 10 points",
};

export function Settings({ base, canWrite, entity }: { base: string; canWrite: boolean; entity: EntityAccess }) {
  const path = `${base}/profile?entity_id=${entity.id}`;
  const { data, error } = useLoad<Profile | null>(path);
  const [form, setForm] = useState<Profile>({ ...defaults, legal_name: entity.name });
  const [saved, setSaved] = useState(false);
  const { busy, error: saveError, run } = useAction();

  useEffect(() => {
    if (data) setForm(Object.fromEntries(Object.keys(defaults).map((k) => [k, data[k as keyof Profile]])) as Profile);
  }, [data]);

  const set = (change: Partial<Profile>) => { setSaved(false); setForm({ ...form, ...change }); };
  const text = (key: keyof Profile, label: string, required = false, wide = false) => (
    <Field label={label} wide={wide}><input required={required} value={form[key] as string} onChange={(e) => set({ [key]: e.target.value })} /></Field>
  );
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => { await api(path, form, "PUT"); setSaved(true); });
  };

  return (
    <form onSubmit={submit}>
      <h1>Paramètres de facturation</h1>
      <p className="muted">Ces informations figurent sur vos devis et factures. Un changement ne modifie pas les documents déjà émis.</p>
      <Alert>{error || saveError}</Alert>
      {saved && <div className="success banner" role="status">Paramètres enregistrés.</div>}
      <fieldset className="panel" disabled={!canWrite || busy}>
        <h2>{entity.name}</h2>
        <div className="fields">
          {text("legal_name", "Raison sociale (ou nom et prénom)", true)}
          {text("legal_form", "Forme juridique (SAS, SARL, EI…)")}
          {text("siren", "SIREN", true)}
          {text("rcs", "Immatriculation (ex. RCS Paris)")}
          {text("share_capital", "Capital social")}
          {text("address", "Adresse", true, true)}
          {text("postal_code", "Code postal", true)}
          {text("city", "Ville", true)}
          {text("email", "Email")}
          {text("phone", "Téléphone")}
        </div>
        <h2>TVA et paiement</h2>
        <label className="check"><input type="checkbox" checked={form.vat_exempt} onChange={(e) => set({ vat_exempt: e.target.checked })} /> Franchise en base de TVA (je ne facture pas la TVA)</label>
        {!form.vat_exempt && <label className="check"><input type="checkbox" checked={form.vat_on_debits} onChange={(e) => set({ vat_on_debits: e.target.checked })} /> Option pour le paiement de la TVA d'après les débits</label>}
        <div className="fields">
          {form.vat_exempt ? text("vat_exempt_note", "Mention de franchise", true) : text("vat_number", "N° de TVA", true)}
          <Field label="Délai de paiement (jours)"><input type="number" required min={0} max={60} value={form.payment_terms_days} onChange={(e) => set({ payment_terms_days: Number(e.target.value) })} /></Field>
          {text("iban", "IBAN")}
          {text("einvoice_address", "Adresse de facturation électronique (vide : le SIREN)")}
          {text("late_penalty", "Pénalités de retard", true)}
        </div>
        {canWrite && <div className="actions"><button>Enregistrer</button></div>}
      </fieldset>
    </form>
  );
}
