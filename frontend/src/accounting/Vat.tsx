import { useState } from "react";
import { day } from "../billing/types";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { today } from "../purchasing/types";
import { amount, type VatPreview, type VatReturns } from "./types";

/** Boxes of form 3310-CA3, with the section they belong to. */
const BOXES: [string, [string, string][]][] = [
  ["Opérations taxées", [["A1", "Ventes, prestations de services"], ["A3", "Services achetés à un prestataire non établi en France"], ["B2", "Acquisitions intracommunautaires"], ["B5", "Régularisations (avoirs)"]]],
  ["Opérations non taxées", [["E1", "Exportations hors de l'Union"], ["E2", "Autres opérations non imposables"], ["F2", "Livraisons intracommunautaires"], ["F8", "Régularisations"]]],
  ["TVA brute", [["08", "Taux normal 20 %"], ["09", "Taux réduit 5,5 %"], ["9B", "Taux réduit 10 %"], ["T6", "Taux 2,1 %"], ["15", "TVA antérieurement déduite à reverser"], ["16", "Total de la TVA brute due"], ["17", "Dont TVA sur acquisitions intracommunautaires"]]],
  ["TVA déductible", [["19", "Biens constituant des immobilisations"], ["20", "Autres biens et services"], ["21", "Autre TVA à déduire (avoirs)"], ["22", "Report du crédit précédent"], ["23", "Total de la TVA déductible"]]],
  ["Résultat", [["28", "TVA nette due"], ["25", "Crédit de TVA"], ["26", "Remboursement demandé"], ["27", "Crédit à reporter"]]],
];
const TOTALS = ["16", "23", "28"];
const euros = new Intl.NumberFormat("fr-FR", { maximumFractionDigits: 0 });
const iso = (d: Date) => d.toISOString().slice(0, 10);
const monthStart = (value: string, shift = 0) => { const [y, m] = value.split("-").map(Number); return iso(new Date(Date.UTC(y, m - 1 + shift, 1))); };
const monthEnd = (value: string) => { const [y, m] = value.split("-").map(Number); return iso(new Date(Date.UTC(y, m, 0))); };

export function Vat({ path, entity, canPost, onChange }: { path: string; entity: string; canPost: boolean; onChange: () => void }) {
  const { data, error, reload } = useLoad<VatReturns>(`${path}/vat-returns?entity_id=${entity}`);
  if (!data) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  if (data.exempt) return <div className="notice banner">Cette société ne facture pas la TVA. Elle n'a pas de déclaration à faire.</div>;
  if (!data.next_start) return <div className="notice banner">Créez d'abord un exercice.</div>;
  const changed = () => { reload(); onChange(); };
  return <>
    <Next key={data.next_start} path={path} entity={entity} data={data} canPost={canPost} onChange={changed} />
    <History path={path} data={data} canPost={canPost} onChange={changed} />
  </>;
}

function Next({ path, entity, data, canPost, onChange }: { path: string; entity: string; data: VatReturns; canPost: boolean; onChange: () => void }) {
  const [start, setStart] = useState(data.first ? monthStart(today(), -1) : data.next_start!);
  const [until, setUntil] = useState(monthEnd(data.first ? monthStart(today(), -1) : data.next_start!));
  const [refund, setRefund] = useState("0");
  const [sure, setSure] = useState(false);
  const { busy, error, run } = useAction();
  const { data: preview, error: loadError } = useLoad<VatPreview>(start && until >= start ? `${path}/vat-returns/preview?entity_id=${entity}&start=${start}&until=${until}` : "");
  const credit = preview?.amounts["25"] ?? 0;
  const amounts = preview && { ...preview.amounts, "26": Number(refund), "27": credit - Number(refund) };
  const obstacles = preview ? [
    until > today() && "Cette période n'est pas terminée : les montants vont encore changer.",
    preview.not_imported > 0 && `${preview.not_imported} opération(s) de la période ne sont pas encore reprises en comptabilité.`,
    preview.drafts > 0 && `${preview.drafts} brouillon(s) à valider avant d'arrêter la déclaration.`,
    preview.without_rate > 0 && `${preview.without_rate} ligne(s) de TVA collectée sans taux. Annulez ces écritures et refaites-les avec un taux.`,
  ].filter(Boolean) as string[] : [];
  return (
    <section className="panel">
      <h2>Prochaine déclaration</h2>
      <Alert>{error || loadError}</Alert>
      <div className="fields">
        <Field label="Du"><input type="date" required readOnly={!data.first} value={start} onChange={(e) => { setStart(e.target.value); setSure(false); }} /></Field>
        <Field label="Au"><input type="date" required min={start} max={today()} value={until} onChange={(e) => { setUntil(e.target.value); setSure(false); }} /></Field>
        {credit > 0 && <Field label="Remboursement demandé (€)"><input type="number" min={0} max={credit} step={1} value={refund} onChange={(e) => setRefund(e.target.value)} /></Field>}
      </div>
      {data.first && <p className="muted">C'est votre première déclaration ici. La TVA d'avant cette date est considérée comme déjà déclarée ailleurs.</p>}
      {obstacles.map((text) => <div className="notice banner" key={text}>{text}</div>)}
      {amounts && <Boxes amounts={amounts} />}
      {preview && preview.accounts.length > 0 && <details><summary>Comptes utilisés</summary><div className="table-wrap"><table>
        <thead><tr><th>Compte</th><th>Intitulé</th><th className="num">Lignes</th><th className="num">Débit</th><th className="num">Crédit</th></tr></thead>
        <tbody>{preview.accounts.map((a) => <tr key={a.code}><td>{a.code}</td><td>{a.name}</td><td className="num">{a.lines}</td><td className="num">{amount(Math.max(-a.balance, 0))}</td><td className="num">{amount(Math.max(a.balance, 0))}</td></tr>)}</tbody>
      </table></div></details>}
      <p className="muted">CNG calcule la déclaration à partir des écritures validées et passe l'écriture de fin de période. Vous recopiez les montants sur impots.gouv.fr : CNG n'envoie rien à l'administration.</p>
      {canPost && <div className="actions">{sure
        ? <><button disabled={busy} onClick={() => run(async () => { await api(`${path}/vat-returns`, { entity_id: entity, start, until, refund: Number(refund) || 0 }); onChange(); })}>Confirmer et passer l'écriture</button><button className="secondary" onClick={() => setSure(false)}>Annuler</button></>
        : <button disabled={!preview || until > today() || preview.drafts > 0 || preview.without_rate > 0} onClick={() => setSure(true)}>Arrêter la déclaration</button>}</div>}
    </section>
  );
}

function Boxes({ amounts }: { amounts: Record<string, number> }) {
  const shown = BOXES.map(([title, boxes]) => [title, boxes.filter(([code]) => amounts[code] || TOTALS.includes(code))] as const).filter(([, boxes]) => boxes.length);
  return (
    <div className="table-wrap"><table>
      <thead><tr><th>Ligne</th><th>Déclaration 3310-CA3</th><th className="num">Base HT</th><th className="num">Taxe ou montant</th></tr></thead>
      <tbody>{shown.map(([title, boxes]) => [
        <tr key={title}><th colSpan={4}>{title}</th></tr>,
        ...boxes.map(([code, label]) => {
          const base = /^[ABEF]/.test(code) ? amounts[code] : amounts[`${code}_base`];
          return <tr key={code}><td>{code}</td><td>{TOTALS.includes(code) ? <b>{label}</b> : label}</td><td className="num">{base === undefined ? "" : euros.format(base)}</td><td className="num">{/^[ABEF]/.test(code) ? "" : euros.format(amounts[code])}</td></tr>;
        }),
      ])}</tbody>
    </table></div>
  );
}

function History({ path, data, canPost, onChange }: { path: string; data: VatReturns; canPost: boolean; onChange: () => void }) {
  const [open, setOpen] = useState("");
  const [cancelling, setCancelling] = useState("");
  const { busy, error, run } = useAction();
  if (!data.items.length) return null;
  const chosen = data.items.find((r) => r.id === open);
  return (
    <section className="panel">
      <h2>Déclarations arrêtées</h2>
      <Alert>{error}</Alert>
      <div className="table-wrap"><table>
        <thead><tr><th>Période</th><th className="num">TVA due</th><th className="num">Crédit</th><th>Écriture</th><th /></tr></thead>
        <tbody>{data.items.map((r) => (
          <tr key={r.id}><td>{day(r.starts_on)} au {day(r.ends_on)}{r.cancelled && <> <span className="status neutral">Annulée</span></>}</td>
            <td className="num">{euros.format(r.amounts["28"])}</td><td className="num">{euros.format(r.amounts["25"])}</td><td>{r.entry_number ? `N° ${r.entry_number}` : "—"}</td>
            <td><div className="row-actions">
              <button className="link-button" aria-expanded={open === r.id} onClick={() => setOpen(open === r.id ? "" : r.id)}>{open === r.id ? "Fermer" : "Détail"}</button>
              {canPost && r.is_last && (cancelling === r.id
                ? <button className="link-button" disabled={busy} onClick={() => run(async () => { await api(`${path}/vat-returns/${r.id}`, undefined, "DELETE"); setCancelling(""); onChange(); })}>Confirmer l'annulation</button>
                : <button className="link-button" onClick={() => setCancelling(r.id)}>Annuler</button>)}
            </div></td></tr>
        ))}</tbody>
      </table></div>
      {chosen && <Boxes amounts={chosen.amounts} />}
    </section>
  );
}
