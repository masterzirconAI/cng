import { useState } from "react";
import { api, download, type EntityAccess } from "../lib/api";
import { day } from "../billing/types";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { today } from "../purchasing/types";
import { Entries } from "./Entries";
import { TrialBalance } from "./TrialBalance";
import { Assets } from "./Assets";
import { Bank } from "./Bank";
import { ResultAllocation } from "./Result";
import { Statements } from "./Statements";
import { Vat } from "./Vat";
import type { Account, Setup, Year } from "./types";

const VIEWS = { entries: "Écritures", balance: "Balance et grand livre", bank: "Banque", vat: "TVA", assets: "Immobilisations", statements: "Bilan et résultat", accounts: "Plan comptable", years: "Exercices" };
type View = keyof typeof VIEWS;

export function Accounting({ base, entities, licensed }: { base: string; entities: EntityAccess[]; licensed: boolean }) {
  const path = `${base}/accounting`;
  const { data, error, reload } = useLoad<Setup>(path);
  const [entity, setEntity] = useState(entities[0].id);
  const [chosen, setChosen] = useState("");
  const [view, setView] = useState<View>("entries");
  if (!data) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  const years = data.years.filter((y) => y.entity_id === entity);
  const year = years.find((y) => y.id === chosen) ?? years.find((y) => y.starts_on <= today() && y.ends_on >= today()) ?? years[0];
  const rights = entities.find((e) => e.id === entity)?.permissions ?? [];
  const can = { manage: licensed && rights.includes("finance.manage"), post: licensed && rights.includes("finance.post") };
  const shown = year ? view : view === "accounts" ? "accounts" : "years";
  return (
    <>
      <div className="title-row"><h1>Comptabilité</h1>
        <div className="actions">
          {entities.length > 1 && <label className="entity-picker">Société <select value={entity} onChange={(e) => { setEntity(e.target.value); setChosen(""); }}>{entities.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}</select></label>}
          {years.length > 0 && <label className="entity-picker">Exercice <select value={year.id} onChange={(e) => setChosen(e.target.value)}>{years.map((y) => <option key={y.id} value={y.id}>{y.code}{y.status === "closed" && " (clos)"}</option>)}</select></label>}
        </div>
      </div>
      <nav className="tabs" aria-label="Comptabilité">{(Object.keys(VIEWS) as View[]).filter((v) => year || v === "years" || v === "accounts").map((v) => <button key={v} className={v === shown ? "active" : ""} aria-current={v === shown || undefined} onClick={() => setView(v)}>{VIEWS[v]}</button>)}</nav>
      <Alert>{error}</Alert>
      {shown === "entries" && <Entries key={year.id} path={path} year={year} setup={data} can={can} onChange={reload} />}
      {shown === "balance" && <TrialBalance key={year.id} path={path} year={year} canMatch={can.manage} />}
      {shown === "bank" && <Bank key={entity} path={path} entity={entity} setup={data} canWrite={can.manage} onChange={reload} />}
      {shown === "statements" && <Statements key={year.id} path={path} year={year} />}
      {shown === "vat" && <Vat key={entity} path={path} entity={entity} canPost={can.post} onChange={reload} />}
      {shown === "assets" && <Assets key={year.id} path={path} year={year} accounts={data.accounts} canWrite={can.manage} onChange={reload} />}
      {shown === "accounts" && <Accounts path={path} accounts={data.accounts} canEdit={can.manage} onChange={reload} />}
      {shown === "years" && <Years key={entity} path={path} entity={entity} years={years} can={can} onChange={reload} />}
    </>
  );
}

function Accounts({ path, accounts, canEdit, onChange }: { path: string; accounts: Account[]; canEdit: boolean; onChange: () => void }) {
  const [search, setSearch] = useState("");
  const [form, setForm] = useState<Partial<Account> | null>(null);
  const { busy, error, run } = useAction();
  const rows = accounts.filter((a) => a.code.startsWith(search) || a.name.toLowerCase().includes(search.toLowerCase()));
  return (
    <>
      {form && <form className="panel" onSubmit={(e) => { e.preventDefault(); run(async () => { await api(`${path}/accounts${form.id ? `/${form.id}` : ""}`, { code: form.code, name: form.name, is_active: form.is_active }, form.id ? "PUT" : "POST"); setForm(null); onChange(); }); }}>
        <h2>{form.id ? `Compte ${form.code}` : "Nouveau compte"}</h2>
        <Alert>{error}</Alert>
        <div className="fields">
          {!form.id && <Field label="Numéro"><input required pattern="[1-7][0-9]{2,9}" title="3 à 10 chiffres, classes 1 à 7" value={form.code ?? ""} onChange={(e) => setForm({ ...form, code: e.target.value })} /></Field>}
          <Field label="Intitulé"><input required value={form.name ?? ""} onChange={(e) => setForm({ ...form, name: e.target.value })} /></Field>
        </div>
        {form.id && <label className="check"><input type="checkbox" checked={!form.is_active} onChange={(e) => setForm({ ...form, is_active: !e.target.checked })} /> Inactif</label>}
        <div className="actions"><button disabled={busy}>Enregistrer le compte</button><button type="button" className="secondary" onClick={() => setForm(null)}>Annuler</button></div>
      </form>}
      <section className="panel">
        <div className="filters"><input type="search" aria-label="Rechercher un compte" placeholder="Rechercher…" value={search} onChange={(e) => setSearch(e.target.value)} />
          {canEdit && <button className="secondary" onClick={() => setForm({ code: "", name: "", is_active: true })}>Nouveau compte</button>}</div>
        <div className="table-wrap"><table>
          <thead><tr><th>Numéro</th><th>Intitulé</th><th /></tr></thead>
          <tbody>{rows.map((a) => <tr key={a.id}><td>{a.code}</td><td>{a.name}{!a.is_active && <> <span className="status neutral">Inactif</span></>}</td><td>{canEdit && <button className="link-button" aria-label={`Modifier le compte ${a.code}`} onClick={() => setForm(a)}>Modifier</button>}</td></tr>)}</tbody>
        </table></div>
      </section>
    </>
  );
}

const nextDay = (value: string) => { const d = new Date(`${value}T12:00:00Z`); d.setUTCDate(d.getUTCDate() + 1); return d.toISOString().slice(0, 10); };

function Years({ path, entity, years, can, onChange }: { path: string; entity: string; years: Year[]; can: { manage: boolean; post: boolean }; onChange: () => void }) {
  const [closing, setClosing] = useState("");
  const [result, setResult] = useState("");
  const { busy, error, run } = useAction();
  const last = years[0]?.ends_on;
  const start = last ? nextDay(last) : `${today().slice(0, 4)}-01-01`;
  return (
    <>
      <Alert>{error}</Alert>
      {!years.length && <div className="notice banner">Créez le premier exercice de cette société pour commencer.</div>}
      {years.length > 0 && <section className="panel"><div className="table-wrap"><table>
        <thead><tr><th>Exercice</th><th>Période</th><th className="num">Validées</th><th className="num">Brouillons</th><th>État</th><th /></tr></thead>
        <tbody>{years.map((y) => (
          <tr key={y.id}><td>{y.code}</td><td>{day(y.starts_on)} au {day(y.ends_on)}</td><td className="num">{y.posted}</td><td className="num">{y.drafts}</td>
            <td>{y.status === "closed" ? <span className="status neutral">Clos</span> : <span className="status good">Ouvert</span>}{y.status === "open" && y.locked_until && <div className="muted">verrouillé jusqu'au {day(y.locked_until)}</div>}</td>
            <td><div className="row-actions">
              {can.manage && <button className="link-button" disabled={busy} aria-label={`Exporter le FEC ${y.code}`} onClick={() => run(() => download(`${path}/fiscal-years/${y.id}/fec`))}>Exporter le FEC</button>}
              {y.status === "closed" && <button className="link-button" aria-label={`Résultat de ${y.code}`} onClick={() => setResult(y.id)}>Affecter le résultat</button>}
              {can.post && y.status === "open" && <form className="row-actions" onSubmit={(e) => { e.preventDefault(); const date = new FormData(e.currentTarget).get("date"); run(async () => { await api(`${path}/fiscal-years/${y.id}/lock`, { date }); onChange(); }); }}>
                <input type="date" name="date" required min={y.locked_until ? nextDay(y.locked_until) : y.starts_on} max={y.ends_on} aria-label={`Verrouiller ${y.code} jusqu'au`} /><button className="link-button" disabled={busy}>Verrouiller</button></form>}
              {can.post && y.status === "open" && y.ends_on < today() && (closing === y.id
                ? <button className="link-button" disabled={busy} onClick={() => run(async () => { await api(`${path}/fiscal-years/${y.id}/close`, undefined, "POST"); setClosing(""); onChange(); })}>Confirmer : clôture définitive</button>
                : <button className="link-button" onClick={() => setClosing(y.id)}>Clôturer</button>)}
            </div></td></tr>
        ))}</tbody>
      </table></div></section>}
      {years.filter((y) => y.id === result).map((y) => <ResultAllocation key={y.id} path={path} year={y} canWrite={can.manage} onClose={() => setResult("")} onChange={onChange} />)}
      {can.post && <form className="panel" key={start} onSubmit={(e) => { e.preventDefault(); const f = new FormData(e.currentTarget); run(async () => { await api(`${path}/fiscal-years`, { entity_id: entity, code: f.get("code"), starts_on: f.get("starts_on"), ends_on: f.get("ends_on") }); onChange(); }); }}>
        <h2>Nouvel exercice</h2>
        <div className="fields">
          <Field label="Nom de l'exercice"><input name="code" required maxLength={40} defaultValue={start.slice(0, 4)} /></Field>
          <Field label="Début"><input type="date" name="starts_on" required readOnly={!!last} defaultValue={start} /></Field>
          <Field label="Fin"><input type="date" name="ends_on" required min={start} defaultValue={start.endsWith("01-01") ? `${start.slice(0, 4)}-12-31` : ""} /></Field>
        </div>
        <div className="actions"><button disabled={busy}>Créer l'exercice</button></div>
      </form>}
    </>
  );
}
