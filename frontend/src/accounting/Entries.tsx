import { useState } from "react";
import { day, decimal } from "../billing/types";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { today } from "../purchasing/types";
import { amount, cents, taxChoices, type Entry, type Setup, type Year } from "./types";

type Row = { key: number; account: string; debit: string; credit: string; label: string; aux_code: string; aux_name: string; tax_code: string | null };
type Form = { id?: string; journal_id: string; entry_date: string; piece_ref: string; description: string; lines: Row[] };
type Page = { items: Entry[]; has_more: boolean };
let nextKey = 0;
const row = (line: Partial<Row> = {}): Row => ({ account: "", debit: "", credit: "", label: "", aux_code: "", aux_name: "", tax_code: null, ...line, key: nextKey++ });
const comma = (n: number) => (n ? String(n).replace(".", ",") : "");

export function Entries({ path, year, setup, can, onChange }: { path: string; year: Year; setup: Setup; can: { manage: boolean; post: boolean }; onChange: () => void }) {
  const [filter, setFilter] = useState({ status: "", journal_id: "", search: "" });
  const [version, setVersion] = useState(0);
  const [form, setForm] = useState<Form | null>(null);
  const [notice, setNotice] = useState("");
  const { busy, error, run } = useAction();
  const open = year.status === "open";
  const refresh = () => { setVersion(version + 1); onChange(); };
  if (form) return <Edit path={path} year={year} setup={setup} initial={form} onClose={(saved) => { setForm(null); if (saved) refresh(); }} />;
  const query = new URLSearchParams(Object.entries(filter).filter(([, v]) => v));
  const blank: Form = { journal_id: setup.journals.find((j) => j.code === "OD")!.id, entry_date: today() > year.ends_on ? year.ends_on : today() < year.starts_on ? year.starts_on : today(), piece_ref: "", description: "", lines: [row(), row()] };
  return (
    <>
      <Alert>{error}</Alert>
      {notice && <div className="notice banner" role="status">{notice}</div>}
      <section className="panel">
        {open && <div className="actions">
          {can.manage && <button disabled={busy} onClick={() => run(async () => {
            const r = await api<{ created: number; outside_open_periods: number }>(`${path}/import`, { entity_id: year.entity_id });
            setNotice(`${r.created} brouillon(s) créé(s) depuis les factures, les règlements, les achats et les frais.${r.outside_open_periods ? ` ${r.outside_open_periods} opération(s) hors des périodes ouvertes ne sont pas reprises.` : ""}`);
            refresh();
          })}>Reprendre les opérations</button>}
          {can.manage && <button className="secondary" onClick={() => setForm(blank)}>Nouvelle écriture</button>}
          {can.post && year.drafts > 0 && <button className="secondary" disabled={busy} onClick={() => run(async () => {
            const until = today() < year.ends_on ? today() : year.ends_on;
            const { posted } = await api<{ posted: number }>(`${path}/fiscal-years/${year.id}/post`, { until });
            setNotice(`${posted} écriture(s) validée(s).`);
            refresh();
          })}>Valider les brouillons jusqu'à ce jour</button>}
        </div>}
        <p className="muted">Une écriture validée reçoit son numéro définitif et ne peut plus être modifiée. On la corrige par une annulation.</p>
        <div className="filters">
          <input type="search" aria-label="Rechercher une écriture" placeholder="Rechercher…" value={filter.search} onChange={(e) => setFilter({ ...filter, search: e.target.value })} />
          <select aria-label="Journal" value={filter.journal_id} onChange={(e) => setFilter({ ...filter, journal_id: e.target.value })}><option value="">Tous les journaux</option>{setup.journals.map((j) => <option key={j.id} value={j.id}>{j.name}</option>)}</select>
          <select aria-label="État" value={filter.status} onChange={(e) => setFilter({ ...filter, status: e.target.value })}><option value="">Toutes</option><option value="draft">Brouillons</option><option value="posted">Validées</option></select>
        </div>
        <List key={`${version}-${query}`} path={`${path}/fiscal-years/${year.id}/entries?${query}`} render={(e) => (
          <div className="row-actions">
            {e.status === "draft" ? <>
              {can.post && <button className="link-button" disabled={busy} aria-label={`Valider ${e.description}`} onClick={() => run(async () => { await api(`${path}/fiscal-years/${year.id}/post`, { entry_ids: [e.id] }); refresh(); })}>Valider</button>}
              {can.manage && <button className="link-button" aria-label={`Modifier ${e.description}`} onClick={() => setForm({ ...e, lines: e.lines.map((l) => row({ ...l, debit: comma(l.debit), credit: comma(l.credit) })) })}>Modifier</button>}
              {can.manage && <button className="link-button" disabled={busy} aria-label={`Supprimer ${e.description}`} onClick={() => run(async () => { await api(`${path}/entries/${e.id}`, undefined, "DELETE"); refresh(); })}>Supprimer</button>}
            </> : can.manage && open && e.journal !== "AN" && e.source_type !== "reversal" && <button className="link-button" disabled={busy} aria-label={`Annuler ${e.description}`} onClick={() => run(async () => {
              const date = [e.entry_date, today() > year.ends_on ? year.ends_on : today()].sort()[1];
              await api(`${path}/entries/${e.id}/reverse`, { date });
              setNotice("Un brouillon d'annulation est créé. Validez-le pour qu'il compte.");
              refresh();
            })}>Annuler par une écriture</button>}
          </div>
        )} />
      </section>
    </>
  );
}

function List({ path, render }: { path: string; render: (entry: Entry) => React.ReactNode }) {
  const { data, error } = useLoad<Page>(path);
  const [more, setMore] = useState<Page | null>(null);
  const { busy, error: moreError, run } = useAction();
  const items = [...(data?.items ?? []), ...(more?.items ?? [])];
  return (
    <>
      <Alert>{error || moreError}</Alert>
      {!items.length && <p>{data ? "Aucune écriture." : "Chargement…"}</p>}
      {items.map((e) => (
        <article className="entry" key={e.id}>
          <header><div><b>{e.number ? `N° ${e.number}` : <span className="status neutral">Brouillon</span>}</b> {day(e.entry_date)} · {e.journal} · {e.description}{e.piece_ref && ` (${e.piece_ref})`}</div>{render(e)}</header>
          <div className="table-wrap"><table>
            <tbody>{e.lines.map((l) => <tr key={l.id}><td>{l.account}</td><td>{l.account_name}{l.aux_name && ` · ${l.aux_name}`}{l.label && ` · ${l.label}`}</td><td>{l.letter}</td><td className="num">{amount(l.debit)}</td><td className="num">{amount(l.credit)}</td></tr>)}</tbody>
          </table></div>
        </article>
      ))}
      {(more ?? data)?.has_more && <button className="secondary" disabled={busy} onClick={() => run(async () => {
        const next = await api<Page>(`${path}&offset=${items.length}`);
        setMore({ items: [...(more?.items ?? []), ...next.items], has_more: next.has_more });
      })}>Afficher plus</button>}
    </>
  );
}

function Edit({ path, year, setup, initial, onClose }: { path: string; year: Year; setup: Setup; initial: Form; onClose: (saved: boolean) => void }) {
  const [form, setForm] = useState(initial);
  const { busy, error, run } = useAction();
  const set = (change: Partial<Form>) => setForm({ ...form, ...change });
  const update = (key: number, change: Partial<Row>) => set({ lines: form.lines.map((l) => (l.key === key ? { ...l, ...change } : l)) });
  const sum = (side: "debit" | "credit") => form.lines.reduce((n, l) => n + (cents(Number(decimal(l[side]))) || 0), 0);
  const gap = sum("debit") - sum("credit");
  return (
    <form className="panel" onSubmit={(e) => { e.preventDefault(); run(async () => {
      const { id, lines, journal_id, entry_date, piece_ref, description } = form;
      const body = { entity_id: year.entity_id, journal_id, entry_date, piece_ref, description, lines: lines.map(({ account, debit, credit, label, aux_code, aux_name, tax_code }) => ({ account: account.split(" ")[0], tax_code: tax_code && taxChoices(account)[tax_code] ? tax_code : null, debit: decimal(debit) || "0", credit: decimal(credit) || "0", label, aux_code, aux_name })) };
      await api(`${path}/entries${id ? `/${id}` : ""}`, body, id ? "PUT" : "POST");
      onClose(true);
    }); }}>
      <h2>{form.id ? "Modifier l'écriture" : "Nouvelle écriture"}</h2>
      <Alert>{error}</Alert>
      <div className="fields">
        <Field label="Journal"><select value={form.journal_id} onChange={(e) => set({ journal_id: e.target.value })}>{setup.journals.filter((j) => j.code !== "AN").map((j) => <option key={j.id} value={j.id}>{j.name}</option>)}</select></Field>
        <Field label="Date"><input type="date" required min={year.starts_on} max={year.ends_on} value={form.entry_date} onChange={(e) => set({ entry_date: e.target.value })} /></Field>
        <Field label="Pièce"><input maxLength={100} value={form.piece_ref} onChange={(e) => set({ piece_ref: e.target.value })} /></Field>
        <Field label="Libellé"><input required maxLength={200} value={form.description} onChange={(e) => set({ description: e.target.value })} /></Field>
      </div>
      <datalist id="accounts">{setup.accounts.filter((a) => a.is_active).map((a) => <option key={a.id} value={a.code}>{a.name}</option>)}</datalist>
      {form.lines.map((l, i) => (
        <fieldset className="line entry-line" key={l.key} aria-label={`Ligne ${i + 1}`}>
          <Field label="Compte"><input required list="accounts" value={l.account} onChange={(e) => update(l.key, { account: e.target.value })} /></Field>
          <Field label="Tiers"><input value={l.aux_name} onChange={(e) => update(l.key, { aux_name: e.target.value, aux_code: l.aux_code || e.target.value.toUpperCase().replace(/[^A-Z0-9]/g, "").slice(0, 10) })} /></Field>
          {Object.keys(taxChoices(l.account)).length > 0 && <Field label={l.account.startsWith("7") ? "Vente sans TVA" : "Taux de TVA"}><select value={l.tax_code ?? ""} onChange={(e) => update(l.key, { tax_code: e.target.value || null })}><option value="">{l.account.startsWith("7") ? "Non" : "À choisir"}</option>{Object.entries(taxChoices(l.account)).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>}
          <Field label="Débit"><input inputMode="decimal" value={l.debit} onChange={(e) => update(l.key, { debit: e.target.value, credit: "" })} /></Field>
          <Field label="Crédit"><input inputMode="decimal" value={l.credit} onChange={(e) => update(l.key, { credit: e.target.value, debit: "" })} /></Field>
          <button type="button" className="link-button" aria-label={`Supprimer la ligne ${i + 1}`} onClick={() => set({ lines: form.lines.filter((x) => x.key !== l.key) })}>Supprimer</button>
        </fieldset>
      ))}
      <div className="filters"><button type="button" className="secondary" onClick={() => set({ lines: [...form.lines, row(gap ? { [gap > 0 ? "credit" : "debit"]: comma(Math.abs(gap) / 100) } : {})] })}>Ajouter une ligne</button></div>
      <p className="total">Débit {amount(sum("debit") / 100) || "0,00"} · Crédit {amount(sum("credit") / 100) || "0,00"}{gap !== 0 && <> · <span className="warning">Écart {amount(Math.abs(gap) / 100)}</span></>}</p>
      <div className="actions"><button disabled={busy || gap !== 0}>Enregistrer le brouillon</button><button type="button" className="secondary" onClick={() => onClose(false)}>Annuler</button></div>
    </form>
  );
}
