import { useState } from "react";
import { day, decimal, money } from "../billing/types";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { today } from "../purchasing/types";
import { amount, type BankAccount, type BankLine, type BankReport, type BankRule, type Setup } from "./types";

type Form = Omit<BankAccount, "id" | "last_line" | "to_match"> & { id?: string };

export function Bank({ path, entity, setup, canWrite, onChange }: { path: string; entity: string; setup: Setup; canWrite: boolean; onChange: () => void }) {
  const { data, error, reload } = useLoad<{ items: BankAccount[] }>(`${path}/bank-accounts?entity_id=${entity}`);
  const [chosen, setChosen] = useState("");
  const [form, setForm] = useState<Form | null>(null);
  const { busy, error: saveError, run } = useAction();
  if (!data) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  const bank = data.items.find((b) => b.id === chosen) ?? data.items.find((b) => b.is_active) ?? data.items[0];
  const used = data.items.map((b) => b.account);
  const free = setup.accounts.filter((a) => a.is_active && a.code.startsWith("51") && (!used.includes(a.code) || a.code === form?.account));
  const blank: Form = { name: "", iban: "", account: setup.accounts.find((a) => a.code.startsWith("51") && !used.includes(a.code))?.code ?? "", starts_on: `${today().slice(0, 4)}-01-01`, is_active: true };
  if (form || !data.items.length) {
    const f = form ?? blank;
    const set = (change: Partial<Form>) => setForm({ ...f, ...change });
    if (!canWrite) return <p>Aucun compte bancaire.</p>;
    return (
      <form className="panel" onSubmit={(e) => { e.preventDefault(); run(async () => {
        const { id, name, iban, account, starts_on, is_active } = f;
        await api(`${path}/bank-accounts${id ? `/${id}` : ""}`, { entity_id: entity, name, iban, account, starts_on, is_active }, id ? "PUT" : "POST");
        setForm(null);
        reload();
      }); }}>
        <h2>{f.id ? "Modifier le compte bancaire" : "Nouveau compte bancaire"}</h2>
        <Alert>{saveError}</Alert>
        <div className="fields">
          <Field label="Nom de la banque"><input required maxLength={100} value={f.name} onChange={(e) => set({ name: e.target.value })} /></Field>
          <Field label="IBAN (facultatif)"><input maxLength={42} value={f.iban} onChange={(e) => set({ iban: e.target.value })} /></Field>
          <Field label="Compte comptable"><select required value={f.account} onChange={(e) => set({ account: e.target.value })}>{free.map((a) => <option key={a.id} value={a.code}>{a.code} {a.name}</option>)}</select></Field>
          <Field label="Rapprocher à partir du"><input type="date" required value={f.starts_on} onChange={(e) => set({ starts_on: e.target.value })} /></Field>
        </div>
        <p className="muted">Une banque par compte comptable. Pour une deuxième banque, créez d'abord un compte 512100 dans le plan comptable.</p>
        {f.id && <label className="check"><input type="checkbox" checked={!f.is_active} onChange={(e) => set({ is_active: !e.target.checked })} /> Inactif</label>}
        <div className="actions"><button disabled={busy}>Enregistrer la banque</button>{data.items.length > 0 && <button type="button" className="secondary" onClick={() => setForm(null)}>Annuler</button>}</div>
      </form>
    );
  }
  return <>
    <section className="panel">
      <div className="filters">
        {data.items.length > 1 ? <select aria-label="Compte bancaire" value={bank.id} onChange={(e) => setChosen(e.target.value)}>{data.items.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}</select> : <h2>{bank.name}</h2>}
        <span className="muted">Compte {bank.account}{bank.last_line ? `, relevé jusqu'au ${day(bank.last_line)}` : ", aucun relevé"}</span>
        {canWrite && <button className="link-button" onClick={() => setForm(bank)}>Modifier</button>}
        {canWrite && <button className="link-button" onClick={() => setForm(blank)}>Ajouter une banque</button>}
      </div>
    </section>
    <Work key={bank.id} path={path} bank={bank} setup={setup} canWrite={canWrite} onChange={() => { reload(); onChange(); }} />
  </>;
}

function Work({ path, bank, setup, canWrite, onChange }: { path: string; bank: BankAccount; setup: Setup; canWrite: boolean; onChange: () => void }) {
  const base = `${path}/bank-accounts/${bank.id}`;
  const [matched, setMatched] = useState(false);
  const [search, setSearch] = useState("");
  const [limit, setLimit] = useState(50);
  const [notice, setNotice] = useState("");
  const { data, error, reload } = useLoad<{ items: BankLine[]; has_more: boolean }>(`${base}/lines?${new URLSearchParams({ matched: String(matched), search, limit: String(limit) })}`);
  const { busy, error: actionError, run } = useAction();
  const act = (action: () => Promise<unknown>) => run(async () => { await action(); reload(); onChange(); });
  return <>
    <Alert>{error || actionError}</Alert>
    {notice && <div className="notice banner" role="status">{notice}</div>}
    {canWrite && bank.is_active && <form className="panel" onSubmit={(e) => { e.preventDefault(); const form = e.currentTarget; act(async () => {
      const body = new FormData(form);
      const balance = String(body.get("balance") ?? "");
      if (balance) body.set("balance", decimal(balance)); else { body.delete("balance"); body.delete("balance_on"); }
      const r = await api<{ created: number; ignored: number; matched: number }>(`${base}/statements`, body);
      setNotice(`${r.created} opération(s) ajoutée(s), ${r.matched} rapprochée(s) automatiquement.${r.ignored ? ` ${r.ignored} déjà connue(s) ou trop ancienne(s).` : ""}`);
      form.reset();
    }); }}>
      <h2>Charger un relevé</h2>
      <div className="fields">
        <Field label="Fichier OFX, CAMT.053 ou CSV"><input type="file" name="file" required accept=".ofx,.csv,.xml,.txt,.qbo" /></Field>
        <Field label="Solde du relevé (facultatif)"><input name="balance" inputMode="decimal" /></Field>
        <Field label="Date de ce solde"><input type="date" name="balance_on" max={today()} /></Field>
      </div>
      <p className="muted">Exportez le fichier depuis le site de votre banque. Le solde est lu dans les fichiers OFX et CAMT. Une opération déjà chargée n'est jamais ajoutée deux fois.</p>
      <div className="actions"><button disabled={busy}>Charger le relevé</button>
        <button type="button" className="secondary" disabled={busy} onClick={() => act(async () => { const r = await api<{ matched: number }>(`${base}/match`, undefined, "POST"); setNotice(`${r.matched} opération(s) rapprochée(s).`); })}>Relancer le rapprochement</button></div>
    </form>}
    <section className="panel">
      <h2>Opérations de la banque</h2>
      <div className="filters">
        <select aria-label="Opérations" value={String(matched)} onChange={(e) => { setMatched(e.target.value === "true"); setLimit(50); }}><option value="false">À rapprocher</option><option value="true">Rapprochées</option></select>
        <input type="search" aria-label="Rechercher une opération" placeholder="Rechercher…" value={search} onChange={(e) => setSearch(e.target.value)} />
      </div>
      {data && !data.items.length && <p>{matched ? "Aucune opération rapprochée." : bank.last_line ? "Tout est rapproché." : "Chargez un premier relevé."}</p>}
      {data?.items.map((l) => <Line key={l.id} line={l} setup={setup} canWrite={canWrite} busy={busy}
        onAct={(route, body, method) => act(() => api(`${path}/bank-lines/${l.id}/${route}`, body, method))} />)}
      {data?.has_more && limit < 100 && <button className="secondary" onClick={() => setLimit(100)}>Afficher plus</button>}
      {data?.has_more && limit >= 100 && <p className="muted">Les 100 opérations les plus récentes sont affichées. Utilisez la recherche pour les autres.</p>}
    </section>
    <Report base={base} key={`${bank.to_match}-${bank.last_line}`} until={bank.last_line ?? today()} />
    <Rules path={path} canWrite={canWrite} count={bank.to_match} />
  </>;
}

type Act = (route: string, body?: unknown, method?: "POST" | "DELETE") => void;

function Line({ line, setup, canWrite, busy, onAct }: { line: BankLine; setup: Setup; canWrite: boolean; busy: boolean; onAct: Act }) {
  const [open, setOpen] = useState(false);
  return (
    <article className="entry">
      <header><div><b>{line.amount > 0 ? "+" : "−"}{money(Math.abs(line.amount))}</b> · {day(line.operation_date)} · {line.label}
        {line.matches?.map((m) => <div className="muted" key={m.entry_id}>{m.number ? `Écriture n° ${m.number}` : "Brouillon"} du {day(m.entry_date)} : {m.label}</div>)}</div>
        {canWrite && <div className="row-actions">
          {line.matches && <button className="link-button" disabled={busy} aria-label={`Défaire ${line.label}`} onClick={() => onAct("match", undefined, "DELETE")}>Défaire</button>}
          {!line.matches && <button className="link-button" aria-expanded={open} aria-label={`Autre écriture pour ${line.label}`} onClick={() => setOpen(!open)}>Autre écriture</button>}
        </div>}
      </header>
      {canWrite && !line.matches && <div className="choices">
        {line.candidates?.map((c) => <button className="secondary" key={c.id} disabled={busy} onClick={() => onAct("match", { line_ids: [c.id] })}>Rapprocher avec « {c.label} » du {day(c.entry_date)}</button>)}
        {!line.candidates?.length && line.invoices?.map((i) => <button className="secondary" key={i.id} disabled={busy} onClick={() => onAct("payment", { invoice_id: i.id })}>Règlement de {i.number} ({i.name})</button>)}
      </div>}
      {open && <form onSubmit={(e) => { e.preventDefault(); const f = new FormData(e.currentTarget); onAct("entry", { account: String(f.get("account")).split(" ")[0], description: f.get("description"), remember: f.get("remember") }); }}>
        <datalist id={`accounts-${line.id}`}>{setup.accounts.filter((a) => a.is_active).map((a) => <option key={a.id} value={a.code}>{a.name}</option>)}</datalist>
        <div className="fields">
          <Field label="Compte"><input name="account" required list={`accounts-${line.id}`} defaultValue={line.suggested_account ?? ""} /></Field>
          <Field label="Libellé"><input name="description" required maxLength={200} defaultValue={line.label.slice(0, 200)} /></Field>
          <Field label="Toujours proposer ce compte si le libellé contient"><input name="remember" maxLength={100} placeholder="Facultatif, par exemple : frais" /></Field>
        </div>
        <div className="actions"><button disabled={busy}>Créer le brouillon</button></div>
      </form>}
    </article>
  );
}

function Report({ base, until: initial }: { base: string; until: string }) {
  const [until, setUntil] = useState(initial);
  const { data, error } = useLoad<BankReport>(until ? `${base}/report?until=${until}` : "");
  return (
    <section className="panel">
      <h2>État de rapprochement</h2>
      <Alert>{error}</Alert>
      <div className="filters"><label className="entity-picker">Au <input type="date" value={until} max={today()} onChange={(e) => setUntil(e.target.value)} /></label></div>
      {data && <>
        <div className="metrics">
          <article className="metric"><span>Solde de la banque</span><strong>{data.bank_balance === null ? "Inconnu" : money(data.bank_balance)}</strong></article>
          <article className="metric"><span>Solde comptable</span><strong>{money(data.ledger_balance)}</strong></article>
          <article className="metric"><span>Écart inexpliqué</span><strong>{data.gap === null ? "Inconnu" : money(data.gap)}</strong></article>
        </div>
        <p className="muted">{data.bank_balance === null ? "Aucun relevé n'indique de solde. Donnez-le en chargeant un relevé." : data.gap ? "Un écart inexpliqué vient souvent d'un relevé manquant ou d'un solde de départ non saisi en comptabilité." : "Les deux soldes s'expliquent entièrement."}{data.drafts > 0 && ` ${data.drafts} brouillon(s) sont comptés ici.`}</p>
        {data.entries.length > 0 && <details><summary>{data.entries.length} écriture(s) absente(s) de la banque</summary><div className="table-wrap"><table><tbody>{data.entries.map((e) => <tr key={e.id}><td>{day(e.entry_date)}</td><td>{e.label}</td><td className="num">{amount(e.amount)}</td></tr>)}</tbody></table></div></details>}
        {data.lines.length > 0 && <details><summary>{data.lines.length} opération(s) absente(s) de la comptabilité</summary><div className="table-wrap"><table><tbody>{data.lines.map((e) => <tr key={e.id}><td>{day(e.operation_date)}</td><td>{e.label}</td><td className="num">{amount(e.amount)}</td></tr>)}</tbody></table></div></details>}
      </>}
    </section>
  );
}

function Rules({ path, canWrite, count }: { path: string; canWrite: boolean; count: number }) {
  const [version, setVersion] = useState(0);
  const { data } = useLoad<{ items: BankRule[] }>(`${path}/bank-rules?v=${count}-${version}`);
  const { busy, error, run } = useAction();
  if (!data?.items.length) return null;
  return (
    <section className="panel">
      <h2>Comptes proposés</h2>
      <Alert>{error}</Alert>
      <div className="table-wrap"><table><thead><tr><th>Si le libellé contient</th><th>Compte</th><th /></tr></thead>
        <tbody>{data.items.map((r) => <tr key={r.id}><td>{r.contains}</td><td>{r.account} {r.account_name}</td><td>{canWrite && <button className="link-button" disabled={busy} aria-label={`Supprimer la règle ${r.contains}`} onClick={() => run(async () => { await api(`${path}/bank-rules/${r.id}`, undefined, "DELETE"); setVersion(version + 1); })}>Supprimer</button>}</td></tr>)}</tbody>
      </table></div>
    </section>
  );
}
