import { useState } from "react";
import { day, money } from "../billing/types";
import { api, download } from "../lib/api";
import { Alert, useAction, useLoad } from "../lib/ui";
import { amount, cents, type BalanceRow, type LedgerRow, type Year } from "./types";

export function TrialBalance({ path, year, canMatch }: { path: string; year: Year; canMatch: boolean }) {
  const base = `${path}/fiscal-years/${year.id}`;
  const [until, setUntil] = useState("");
  const [drafts, setDrafts] = useState(false);
  const [open, setOpen] = useState<BalanceRow | null>(null);
  const query = `?with_drafts=${drafts}${until ? `&until=${until}` : ""}`;
  const { data, error } = useLoad<{ items: BalanceRow[] }>(`${base}/trial-balance${query}`);
  const { busy, error: exportError, run } = useAction();
  if (open) return <Ledger path={path} base={base} account={open} canMatch={canMatch} onClose={() => setOpen(null)} />;
  const rows = data?.items ?? [];
  const total = (key: "debit" | "credit") => rows.reduce((n, r) => n + r[key], 0);
  const group = (first: string) => rows.filter((r) => r.code.startsWith(first)).reduce((n, r) => n - r.balance, 0);
  return (
    <>
      <Alert>{error || exportError}</Alert>
      <div className="metrics">
        <article className="metric"><span>Produits</span><strong>{money(group("7"))}</strong></article>
        <article className="metric"><span>Charges</span><strong>{money(-group("6") || 0)}</strong></article>
        <article className="metric"><span>Résultat</span><strong>{money(group("7") + group("6"))}</strong></article>
      </div>
      <section className="panel">
        <div className="filters">
          <label className="entity-picker">Jusqu'au <input type="date" min={year.starts_on} max={year.ends_on} value={until} onChange={(e) => setUntil(e.target.value)} /></label>
          <label className="check"><input type="checkbox" checked={drafts} onChange={(e) => setDrafts(e.target.checked)} /> Inclure les brouillons</label>
          <button className="secondary" disabled={busy || !rows.length} onClick={() => run(() => download(`${base}/trial-balance/xlsx${query}`))}>Exporter vers Excel</button>
        </div>
        <div className="table-wrap"><table>
          <thead><tr><th>Compte</th><th>Intitulé</th><th className="num">Débit</th><th className="num">Crédit</th><th className="num">Solde débiteur</th><th className="num">Solde créditeur</th></tr></thead>
          <tbody>
            {rows.map((r) => <tr key={r.code}><td><button className="link-button" onClick={() => setOpen(r)}>{r.code}</button></td><td>{r.name}</td><td className="num">{amount(r.debit)}</td><td className="num">{amount(r.credit)}</td><td className="num">{amount(Math.max(r.balance, 0))}</td><td className="num">{amount(Math.max(-r.balance, 0))}</td></tr>)}
            {!rows.length && <tr><td colSpan={6}>{data ? "Aucune écriture validée." : "Chargement…"}</td></tr>}
          </tbody>
          {rows.length > 0 && <tfoot><tr><th colSpan={2}>Total</th><th className="num">{amount(total("debit"))}</th><th className="num">{amount(total("credit"))}</th><th colSpan={2} /></tr></tfoot>}
        </table></div>
      </section>
    </>
  );
}

function Ledger({ path, base, account, canMatch, onClose }: { path: string; base: string; account: BalanceRow; canMatch: boolean; onClose: () => void }) {
  const { data, error, reload } = useLoad<{ items: LedgerRow[] }>(`${base}/accounts/${account.account_id}`);
  const [chosen, setChosen] = useState<string[]>([]);
  const [unmatched, setUnmatched] = useState(false);
  const { busy, error: actionError, run } = useAction();
  const matching = canMatch && account.code.startsWith("4");
  const rows = data?.items.filter((r) => !unmatched || !r.letter) ?? [];
  const gap = (data?.items ?? []).filter((r) => chosen.includes(r.id)).reduce((n, r) => n + cents(r.debit) - cents(r.credit), 0);
  const match = (line_ids: string[], matched: boolean) => run(async () => { await api(`${path}/matching`, { line_ids, matched }); setChosen([]); reload(); });
  return (
    <>
      <button className="link-button back" onClick={onClose}>← Retour à la balance</button>
      <section className="panel">
        <h2>{account.code} {account.name}</h2>
        <Alert>{error || actionError}</Alert>
        {matching && <div className="filters">
          <label className="check"><input type="checkbox" checked={unmatched} onChange={(e) => setUnmatched(e.target.checked)} /> Non lettrées seulement</label>
          {chosen.length > 1 && <button className="secondary" disabled={busy || gap !== 0} onClick={() => match(chosen, true)}>{gap ? `Écart ${amount(Math.abs(gap) / 100)}` : "Lettrer la sélection"}</button>}
        </div>}
        <div className="table-wrap"><table>
          <thead><tr>{matching && <th />}<th>Date</th><th>N°</th><th>Journal</th><th>Pièce</th><th>Libellé</th><th>Lettre</th><th className="num">Débit</th><th className="num">Crédit</th><th className="num">Solde</th></tr></thead>
          <tbody>{rows.map((r) => (
            <tr key={r.id}>{matching && <td>{!r.letter && <input type="checkbox" aria-label={`Choisir la ligne de l'écriture ${r.number}`} checked={chosen.includes(r.id)} onChange={(e) => setChosen(e.target.checked ? [...chosen, r.id] : chosen.filter((c) => c !== r.id))} />}</td>}
              <td>{day(r.entry_date)}</td><td>{r.number}</td><td>{r.journal}</td><td>{r.piece_ref}</td><td>{r.label}{r.aux_name && <div className="muted">{r.aux_name}</div>}</td>
              <td>{r.letter && (matching ? <button className="link-button" disabled={busy} title="Défaire ce lettrage" aria-label={`Défaire le lettrage ${r.letter}`} onClick={() => match([r.id], false)}>{r.letter}</button> : r.letter)}</td>
              <td className="num">{amount(r.debit)}</td><td className="num">{amount(r.credit)}</td><td className="num">{amount(r.balance) || "0,00"}</td></tr>
          ))}</tbody>
        </table></div>
      </section>
    </>
  );
}
