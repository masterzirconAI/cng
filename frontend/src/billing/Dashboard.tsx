import { money } from "./types";
import { Alert, useLoad } from "../lib/ui";

export type Board = {
  year: number; invoiced_ht: number; invoiced_ttc: number; collected: number; outstanding: number; overdue: number; overdue_count: number;
  months: { month: number; invoiced: number; collected: number }[];
};

export function Dashboard({ base, entity }: { base: string; entity: string }) {
  const { data, error } = useLoad<Board>(`${base}/dashboard${entity && `?entity_id=${entity}`}`);
  if (!data) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  const month = (m: number) => new Date(2000, m - 1).toLocaleDateString("fr-FR", { month: "long" });
  return (
    <>
      <h1>Tableau de bord</h1>
      <div className="metrics">
        <article className="metric"><span>Facturé en {data.year}</span><strong>{money(data.invoiced_ttc)}</strong><small>{money(data.invoiced_ht)} HT, avoirs déduits</small></article>
        <article className="metric"><span>Encaissé en {data.year}</span><strong>{money(data.collected)}</strong></article>
        <article className="metric"><span>Reste à encaisser</span><strong>{money(data.outstanding)}</strong></article>
        <article className="metric"><span>En retard</span><strong>{money(data.overdue)}</strong><small>{data.overdue_count} facture{data.overdue_count > 1 ? "s" : ""}</small></article>
      </div>
      <section className="panel">
        <h2>Par mois</h2>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Mois</th><th className="num">Facturé TTC</th><th className="num">Encaissé</th></tr></thead>
            <tbody>{data.months.map((m) => <tr key={m.month}><td>{month(m.month)}</td><td className="num">{money(m.invoiced)}</td><td className="num">{money(m.collected)}</td></tr>)}</tbody>
          </table>
        </div>
      </section>
    </>
  );
}
