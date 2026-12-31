import { day } from "../billing/types";
import { download } from "../lib/api";
import { Alert, useAction, useLoad } from "../lib/ui";
import { amount, type Statements as Data, type StatementRow, type Year } from "./types";

type Column = "gross" | "depreciation" | "amount" | "previous";
const NAMES: Record<Column, string> = { gross: "Brut", depreciation: "Amortissements", amount: "Net", previous: "Exercice précédent" };

export function Statements({ path, year }: { path: string; year: Year }) {
  const base = `${path}/fiscal-years/${year.id}/statements`;
  const { data, error } = useLoad<Data>(base);
  const { busy, error: saveError, run } = useAction();
  if (!data) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  const columns = (all: Column[]) => all.filter((c) => c !== "previous" || data.has_previous);
  return <>
    <Alert>{saveError}</Alert>
    {data.drafts > 0 && <div className="notice banner">{data.drafts} brouillon(s) ne sont pas comptés. Validez-les pour qu'ils apparaissent ici.</div>}
    {data.waiting > 0 && <div className="notice banner">Le compte d'attente contient {amount(data.waiting)} €. Il doit être vide à la clôture.</div>}
    {data.unplaced.length > 0 && <div className="error banner" role="alert">Comptes sans rubrique : {data.unplaced.join(", ")}. Le bilan est incomplet.</div>}
    <section className="panel">
      <h2>Comptes annuels {data.code}</h2>
      <p className="muted">Du {day(data.starts_on)} au {day(data.ends_on)}, à partir des écritures validées. {data.closed ? "Exercice clos." : "Exercice en cours : ces comptes sont provisoires."} Faites-les relire par votre expert-comptable avant tout dépôt.</p>
      <div className="actions"><button className="secondary" disabled={busy} onClick={() => run(() => download(`${base}/pdf`, `comptes-annuels-${data.ends_on}.pdf`))}>Télécharger le PDF</button></div>
    </section>
    <Table title="Bilan : actif" rows={data.assets} columns={columns(["gross", "depreciation", "amount", "previous"])} />
    <Table title="Bilan : passif" rows={data.liabilities} columns={columns(["amount", "previous"])} />
    <Table title="Compte de résultat" rows={data.income} columns={columns(["amount", "previous"])} />
  </>;
}

function Table({ title, rows, columns }: { title: string; rows: StatementRow[]; columns: Column[] }) {
  return (
    <section className="panel">
      <h2>{title}</h2>
      <div className="table-wrap"><table>
        <thead><tr><th>Rubrique</th>{columns.map((c) => <th key={c} className="num">{c === "amount" && !columns.includes("gross") ? "Exercice" : NAMES[c]}</th>)}</tr></thead>
        <tbody>{rows.map((r, i) => r.kind === "section"
          ? <tr key={i}><th colSpan={columns.length + 1}>{r.label}</th></tr>
          : <tr key={i}><td>{r.kind === "line" ? r.label : <b>{r.label}</b>}</td>{columns.map((c) => <td key={c} className="num">{r.kind === "line" ? amount(r[c] ?? 0) : <b>{amount(r[c] ?? 0) || "0,00"}</b>}</td>)}</tr>)}</tbody>
      </table></div>
    </section>
  );
}
