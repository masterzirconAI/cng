import { Fragment, useState } from "react";
import { day, decimal, money } from "../billing/types";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { today } from "../purchasing/types";
import type { Account, Year } from "./types";

type Asset = {
  id: string; name: string; account: string; account_name: string; amount: number; in_service_on: string; years: number; reference: string; disposed_on: string | null;
  before: number; charge: number; after: number; net: number; is_booked: boolean;
};
type Step = { starts_on: string; ends_on: string; charge: number; after: number; net: number };
type Form = { id?: string; name: string; account: string; amount: string; in_service_on: string; years: string; reference: string; is_booked?: boolean };
const count = (n: number) => `${n.toLocaleString("fr-FR")} an${n >= 2 ? "s" : ""}`;

export function Assets({ path, year, accounts, canWrite, onChange }: { path: string; year: Year; accounts: Account[]; canWrite: boolean; onChange: () => void }) {
  const { data, error, reload } = useLoad<{ entry: { id: string; status: string } | null; items: Asset[] }>(`${path}/fiscal-years/${year.id}/assets`);
  const [form, setForm] = useState<Form | null>(null);
  const [open, setOpen] = useState("");
  const { busy, error: actionError, run } = useAction();
  const choices = accounts.filter((a) => a.is_active && /^2[01]/.test(a.code) && !/^211/.test(a.code));
  const start = () => setForm({ name: "", account: "", amount: "", in_service_on: today(), years: "3", reference: "" });
  const done = (work: () => Promise<unknown>) => run(async () => { await work(); setForm(null); reload(); onChange(); });
  const save = () => form && done(() => api(`${path}/assets${form.id ? `/${form.id}` : ""}`, {
    entity_id: year.entity_id, name: form.name, account: form.account, amount: decimal(form.amount), in_service_on: form.in_service_on, years: decimal(form.years), reference: form.reference,
  }, form.id ? "PUT" : "POST"));
  const set = (change: Partial<Form>) => setForm(form && { ...form, ...change });
  if (!data) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  const sum = (key: "amount" | "before" | "charge" | "net") => data.items.reduce((n, a) => n + a[key], 0);
  const due = data.items.some((a) => a.charge > 0 && !a.disposed_on);
  return (
    <>
      <Alert>{actionError}</Alert>
      {form && <form className="panel" onSubmit={(e) => { e.preventDefault(); save(); }}>
        <h2>{form.id ? form.name : "Nouvelle immobilisation"}</h2>
        <div className="fields">
          <Field label="Nom"><input required maxLength={200} value={form.name} onChange={(e) => set({ name: e.target.value })} /></Field>
          <Field label="Référence de la facture"><input maxLength={100} value={form.reference} onChange={(e) => set({ reference: e.target.value })} /></Field>
          <Field label="Compte"><select required disabled={form.is_booked} value={form.account} onChange={(e) => set({ account: e.target.value })}><option value="">Choisir…</option>{choices.map((a) => <option key={a.id} value={a.code}>{a.code} {a.name}</option>)}</select></Field>
          <Field label="Prix hors taxes"><input required disabled={form.is_booked} inputMode="decimal" value={form.amount} onChange={(e) => set({ amount: e.target.value })} /></Field>
          <Field label="Mise en service"><input type="date" required disabled={form.is_booked} value={form.in_service_on} onChange={(e) => set({ in_service_on: e.target.value })} /></Field>
          <Field label="Durée, en années"><input required disabled={form.is_booked} inputMode="decimal" value={form.years} onChange={(e) => set({ years: e.target.value })} /></Field>
        </div>
        <p className="muted">{form.is_booked ? "Un amortissement est déjà passé : seuls le nom et la référence peuvent changer." : "L'amortissement est linéaire, calculé au jour près. L'achat lui-même reste dans sa facture fournisseur."}</p>
        <div className="actions"><button disabled={busy}>Enregistrer</button><button type="button" className="secondary" onClick={() => setForm(null)}>Annuler</button></div>
      </form>}
      <section className="panel" aria-label="Immobilisations">
        <div className="title-row"><h2>Immobilisations : {year.code}</h2>{canWrite && !form && <button className="secondary" onClick={start}>Nouvelle immobilisation</button>}</div>
        <div className="table-wrap"><table>
          <thead><tr><th>Bien</th><th>Mise en service</th><th className="num">Prix HT</th><th className="num">Déjà amorti</th><th className="num">Cet exercice</th><th className="num">Valeur nette</th><th /></tr></thead>
          <tbody>
            {data.items.map((a) => <Fragment key={a.id}>
              <tr>
                <td><button className="link-button" aria-expanded={open === a.id} onClick={() => setOpen(open === a.id ? "" : a.id)}>{a.name}</button><small className="sub muted">{a.account} {a.account_name}</small></td>
                <td>{day(a.in_service_on)}<small className="sub muted">{a.disposed_on ? `Sorti le ${day(a.disposed_on)}` : count(a.years)}</small></td>
                <td className="num">{money(a.amount)}</td><td className="num">{money(a.before)}</td><td className="num">{money(a.charge)}</td><td className="num">{money(a.net)}</td>
                <td>{canWrite && !a.disposed_on && <button className="link-button" aria-label={`Modifier ${a.name}`} onClick={() => setForm({ id: a.id, name: a.name, account: a.account, amount: String(a.amount).replace(".", ","), in_service_on: a.in_service_on, years: String(a.years).replace(".", ","), reference: a.reference, is_booked: a.is_booked })}>Modifier</button>}</td>
              </tr>
              {open === a.id && <tr><td colSpan={7}>
                <Plan path={`${path}/assets/${a.id}/plan`} />
                {canWrite && !a.disposed_on && <form onSubmit={(e) => { e.preventDefault(); const date = new FormData(e.currentTarget).get("date"); done(() => api(`${path}/assets/${a.id}/disposal`, { date })); }}>
                  <div className="fields"><Field label="Vendu ou mis au rebut le"><input type="date" name="date" required min={a.in_service_on} max={today()} defaultValue={today()} /></Field></div>
                  <div className="actions"><button className="secondary" disabled={busy}>Écrire la sortie en brouillon</button>
                  {!a.is_booked && <button type="button" className="secondary" disabled={busy} onClick={() => done(() => api(`${path}/assets/${a.id}`, undefined, "DELETE"))}>Supprimer, saisi par erreur</button>}</div>
                </form>}
                {canWrite && !a.disposed_on && <p className="muted">Si vous le vendez, faites aussi la facture de vente.</p>}
              </td></tr>}
            </Fragment>)}
            {!data.items.length && <tr><td colSpan={7}>Aucune immobilisation pour cet exercice.</td></tr>}
          </tbody>
          {data.items.length > 1 && <tfoot><tr><th colSpan={2}>Total</th>{(["amount", "before", "charge", "net"] as const).map((k) => <th className="num" key={k}>{money(sum(k))}</th>)}<th /></tr></tfoot>}
        </table></div>
        {data.entry ? <p className="muted">{data.entry.status === "draft" ? "L'écriture des amortissements est en brouillon, dans Écritures." : "Les amortissements de cet exercice sont validés."}</p>
          : canWrite && due && year.status === "open" && <div className="actions"><button className="secondary" disabled={busy} onClick={() => done(() => api(`${path}/fiscal-years/${year.id}/depreciation`, undefined, "POST"))}>Écrire les amortissements en brouillon</button></div>}
      </section>
    </>
  );
}

function Plan({ path }: { path: string }) {
  const { data, error } = useLoad<{ items: Step[] }>(path);
  if (!data) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  return (
    <table aria-label="Plan d'amortissement">
      <thead><tr><th>Période</th><th className="num">Amortissement</th><th className="num">Cumul</th><th className="num">Valeur nette</th></tr></thead>
      <tbody>{data.items.map((s) => <tr key={s.ends_on}><td>{day(s.starts_on)} au {day(s.ends_on)}</td><td className="num">{money(s.charge)}</td><td className="num">{money(s.after)}</td><td className="num">{money(s.net)}</td></tr>)}</tbody>
    </table>
  );
}
