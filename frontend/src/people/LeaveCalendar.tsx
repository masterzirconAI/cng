import { useState } from "react";
import { Alert, useLoad } from "../lib/ui";
import { today } from "../purchasing/types";

type Absence = { start_date: string; end_date: string; starts_at_noon: boolean; ends_at_noon: boolean; status: string; type: string | null };
type Month = { month: string; holidays: string[]; people: { id: string; name: string; absences: Absence[] }[] };

const iso = (d: Date) => d.toISOString().slice(0, 10);
const shift = (month: string, by: number) => { const d = new Date(`${month}-01T00:00:00Z`); d.setUTCMonth(d.getUTCMonth() + by); return iso(d).slice(0, 7); };
const named = (month: string) => new Date(`${month}-01T00:00:00Z`).toLocaleDateString("fr-FR", { month: "long", year: "numeric", timeZone: "UTC" });

/** Who is away, day by day. Colleagues appear without the reason of their absence. */
export function LeaveCalendar({ base }: { base: string }) {
  const [month, setMonth] = useState(today().slice(0, 7));
  const { data, error } = useLoad<Month>(`${base}/leave/calendar?month=${month}-01`);
  const count = new Date(Date.UTC(Number(month.slice(0, 4)), Number(month.slice(5)), 0)).getUTCDate();
  const days = Array.from({ length: count }, (_, i) => `${month}-${String(i + 1).padStart(2, "0")}`);
  const off = (d: string) => [0, 6].includes(new Date(d).getUTCDay()) || !!data?.holidays.includes(d);
  return (
    <section className="panel" aria-label="Calendrier des absences">
      <h2>Calendrier des absences</h2>
      <div className="month-nav"><button className="secondary" aria-label="Mois précédent" onClick={() => setMonth(shift(month, -1))}>‹</button><b role="status">{named(month)}</b><button className="secondary" aria-label="Mois suivant" onClick={() => setMonth(shift(month, 1))}>›</button></div>
      <Alert>{error}</Alert>
      {data && !data.people.length && <p className="muted">Personne à afficher.</p>}
      {data && data.month.slice(0, 7) === month && data.people.length > 0 && <>
        <div className="table-wrap"><table className="calendar">
          <thead><tr><th>Salarié</th>{days.map((d) => <th key={d} className={`${off(d) ? "off" : ""}${d === today() ? " today" : ""}`}>{Number(d.slice(8))}</th>)}</tr></thead>
          <tbody>{data.people.map((p) => <tr key={p.id}><th scope="row">{p.name}</th>{days.map((d) => {
            const a = p.absences.find((x) => x.start_date <= d && d <= x.end_date);
            if (!a || off(d)) return <td key={d} className={off(d) ? "off" : ""} />;
            const half = a.start_date === d && a.starts_at_noon ? "après-midi" : a.end_date === d && a.ends_at_noon ? "matin" : "";
            const text = `${a.type ?? "Absent"}${half && `, ${half}`}${a.status === "submitted" ? ", en attente" : ""}`;
            return <td key={d} className={`away${a.status === "submitted" ? " waiting" : ""}${half === "matin" ? " morning" : half ? " afternoon" : ""}`} title={text}><span className="sr-only">{text}</span></td>;
          })}</tr>)}</tbody>
        </table></div>
        <p className="legend"><span className="away" /> Absent <span className="away waiting" /> Demande en attente <span className="off" /> Week-end ou jour férié</p>
      </>}
    </section>
  );
}
