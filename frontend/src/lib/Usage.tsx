import { useState } from "react";
import { Alert, useLoad } from "./ui";

type Row = { requests: number; errors: number };
type UsageData = Row & {
  average_ms: number | null; days: (Row & { day: string })[]; endpoints: (Row & { method: string; route: string; average_ms: number })[];
  callers?: (Row & { name: string; api_key: boolean })[]; tenants?: (Row & { name: string; callers: number })[];
};
const n = (value: number) => value.toLocaleString("fr-FR");
const duration = (ms: number | null) => (ms === null ? "—" : `${n(ms)} ms`);

/** Use of the API, for one company or for the whole platform. */
export function Usage({ path }: { path: string }) {
  const [days, setDays] = useState(30);
  const { data, error } = useLoad<UsageData>(`${path}?days=${days}`);
  const people = data?.callers ?? data?.tenants;
  return (
    <section className="panel">
      <h2>Consommation de l'API</h2>
      <p className="muted">Les écrans de CNG passent aussi par l'API. Les chiffres ont jusqu'à 30 secondes de retard.</p>
      <Alert>{error}</Alert>
      <label className="entity-picker">Période <select value={days} onChange={(e) => setDays(Number(e.target.value))}><option value={7}>7 jours</option><option value={30}>30 jours</option><option value={90}>90 jours</option></select></label>
      {data && people && <>
        <dl className="facts">
          <div><dt>Requêtes</dt><dd>{n(data.requests)}</dd></div><div><dt>Aujourd'hui</dt><dd>{n(data.days[data.days.length - 1].requests)}</dd></div>
          <div><dt>Refusées ou en erreur</dt><dd>{n(data.errors)}</dd></div><div><dt>Durée moyenne</dt><dd>{duration(data.average_ms)}</dd></div>
        </dl>
        <div className="table-wrap"><table>
          <thead><tr><th>{data.tenants ? "Entreprise" : "Compte"}</th><th className="num">Requêtes</th><th className="num">Refusées ou en erreur</th></tr></thead>
          <tbody>{people.map((p, i) => <tr key={i}><td>{p.name}</td><td className="num">{n(p.requests)}</td><td className="num">{n(p.errors)}</td></tr>)}
            {!people.length && <tr><td colSpan={3}>Aucune requête sur la période.</td></tr>}</tbody>
        </table></div>
        <details><summary>Points d'accès les plus utilisés</summary>
          <div className="table-wrap"><table>
            <thead><tr><th>Point d'accès</th><th className="num">Requêtes</th><th className="num">Refusées ou en erreur</th><th className="num">Durée moyenne</th></tr></thead>
            <tbody>{data.endpoints.map((e) => <tr key={e.method + e.route}><td className="text"><code>{e.method} {e.route}</code></td><td className="num">{n(e.requests)}</td><td className="num">{n(e.errors)}</td><td className="num">{duration(e.average_ms)}</td></tr>)}</tbody>
          </table></div>
        </details>
      </>}
    </section>
  );
}
