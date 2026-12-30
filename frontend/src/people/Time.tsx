import { useState } from "react";
import { day, decimal } from "../billing/types";
import { api } from "../lib/api";
import { Alert, useAction, useLoad } from "../lib/ui";
import { Decide, NO_FILE, Status } from "./common";

type Entry = { work_date: string; hours: number | string; description: string; project_id: string | null; project?: string | null };
type Project = { id: string; name: string };
type Sheet = { id: string; employee: string; week: string; status: string; decision_comment: string; weekly_hours: number; total: number; entries: Entry[] };
type Overview = { me: string | null; weekly_hours: number | null; sheet: Sheet | null; to_decide: Sheet[]; projects: Project[] };

const shift = (value: string, days: number) => { const d = new Date(`${value}T12:00:00Z`); d.setUTCDate(d.getUTCDate() + days); return d.toISOString().slice(0, 10); };
const today = () => new Intl.DateTimeFormat("sv-SE").format(new Date());
const monday = (value: string) => shift(value, -((new Date(`${value}T12:00:00Z`).getUTCDay() + 6) % 7));
const dayName = (value: string) => new Date(`${value}T12:00:00Z`).toLocaleDateString("fr-FR", { weekday: "long", day: "numeric", month: "long", timeZone: "UTC" });
const hours = (n: number) => `${n.toLocaleString("fr-FR")} h`;

export function Time({ base }: { base: string }) {
  const [week, setWeek] = useState(() => monday(today()));
  const { data, error, reload } = useLoad<Overview>(`${base}/timesheets?week=${week}`);
  const [open, setOpen] = useState("");
  return (
    <>
      <h1>Temps</h1>
      <Alert>{error}</Alert>
      {data && !data.me && <div className="notice banner">{NO_FILE}</div>}
      {data?.me && (
        <section className="panel">
          <div className="title-row">
            <h2>Semaine du {day(week)}</h2>
            <div className="actions">
              <button className="secondary" onClick={() => setWeek(shift(week, -7))}>Semaine précédente</button>
              <button className="secondary" disabled={week >= monday(today())} onClick={() => setWeek(shift(week, 7))}>Semaine suivante</button>
            </div>
          </div>
          {/* The previous week stays loaded until the next one arrives. */}
          {(data.sheet?.week ?? week) === week && <Week key={week + (data.sheet?.status ?? "")} base={base} week={week} sheet={data.sheet} projects={data.projects} expected={data.weekly_hours ?? 35} onSaved={reload} />}
        </section>
      )}
      {!!data?.to_decide.length && (
        <section className="panel">
          <h2>À valider</h2>
          <div className="table-wrap"><table>
            <thead><tr><th>Salarié</th><th>Semaine du</th><th className="num">Total</th><th className="num">Prévu</th><th /></tr></thead>
            <tbody>{data.to_decide.map((s) => (
              <tr key={s.id}><td><button className="link-button" aria-expanded={open === s.id} onClick={() => setOpen(open === s.id ? "" : s.id)}>{s.employee}</button>
                {open === s.id && <ul className="entries">{s.entries.map((e, i) => <li key={i}>{dayName(e.work_date)} : {hours(Number(e.hours))}{e.project && `, ${e.project}`}{e.description && `, ${e.description}`}</li>)}</ul>}</td>
                <td>{day(s.week)}</td><td className="num">{hours(s.total)}</td><td className="num">{hours(s.weekly_hours)}</td>
                <td><Decide path={`${base}/timesheets/${s.id}`} subject={`${s.employee}, semaine du ${day(s.week)}`} onDone={reload} /></td></tr>
            ))}</tbody>
          </table></div>
        </section>
      )}
    </>
  );
}

function Week({ base, week, sheet, projects, expected, onSaved }: { base: string; week: string; sheet: Sheet | null; projects: Project[]; expected: number; onSaved: () => void }) {
  const dates = [0, 1, 2, 3, 4, 5, 6].map((n) => shift(week, n));
  const blank = (work_date: string): Entry => ({ work_date, hours: "", description: "", project_id: null });
  const [rows, setRows] = useState<Entry[]>(() => dates.flatMap((d, i) => {
    const found = sheet?.entries.filter((e) => e.work_date === d).map((e) => ({ ...e, hours: String(e.hours).replace(".", ",") })) ?? [];
    return found.length || i > 4 ? found : [blank(d)];
  }));
  const [saved, setSaved] = useState("");
  const { busy, error, run } = useAction();
  const editable = !sheet || ["draft", "rejected"].includes(sheet.status);
  const charged = projects.length > 0 || rows.some((r) => r.project_id);
  const total = rows.reduce((sum, r) => sum + (Number(decimal(r.hours)) || 0), 0);
  const set = (index: number, change: Partial<Entry>) => { setSaved(""); setRows(rows.map((r, i) => (i === index ? { ...r, ...change } : r))); };
  const add = (work_date: string) => setRows([...rows, blank(work_date)].sort((a, b) => a.work_date.localeCompare(b.work_date)));
  const save = (submit: boolean) => run(async () => {
    setSaved("");
    const entries = rows.filter((r) => String(r.hours).trim() || r.description.trim()).map(({ project: _, ...r }) => ({ ...r, hours: decimal(r.hours) }));
    await api(`${base}/timesheets/${week}`, { entries, submit }, "PUT");
    setSaved("Brouillon enregistré.");
    onSaved();
  });
  return (
    <>
      {sheet && <p><Status value={sheet.status} comment={sheet.decision_comment} /></p>}
      <Alert>{error}</Alert>
      {saved && <div className="notice banner" role="status">{saved}</div>}
      <div className="table-wrap"><table className="week">
        <thead><tr><th>Jour</th><th>Heures</th>{charged && <th>Projet</th>}<th>Travail effectué</th></tr></thead>
        <tbody>{rows.map((r, i) => (
          <tr key={i}><td>{dayName(r.work_date)}</td>
            <td>{editable ? <input inputMode="decimal" size={5} aria-label={`Heures du ${dayName(r.work_date)}`} value={r.hours} onChange={(e) => set(i, { hours: e.target.value })} /> : r.hours && `${r.hours} h`}</td>
            {charged && <td>{editable ? <select aria-label={`Projet du ${dayName(r.work_date)}`} value={r.project_id ?? ""} onChange={(e) => set(i, { project_id: e.target.value || null })}><option value="">Aucun</option>
              {r.project && !projects.some((x) => x.id === r.project_id) && r.project_id && <option value={r.project_id}>{r.project} (fermé)</option>}{projects.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}</select> : r.project ?? "—"}</td>}
            <td>{editable ? <input maxLength={1000} aria-label={`Travail du ${dayName(r.work_date)}`} value={r.description} onChange={(e) => set(i, { description: e.target.value })} /> : r.description}</td></tr>
        ))}</tbody>
      </table></div>
      <p className="total">Total : <b>{hours(total)}</b> sur {hours(expected)} prévues</p>
      {editable && <div className="actions">
        <button disabled={busy} onClick={() => save(true)}>Envoyer pour validation</button>
        <button className="secondary" disabled={busy} onClick={() => save(false)}>Enregistrer le brouillon</button>
        <select aria-label="Ajouter une ligne" value="" onChange={(e) => add(e.target.value)}><option value="">Ajouter une ligne…</option>{dates.map((d) => <option key={d} value={d}>{dayName(d)}</option>)}</select>
      </div>}
    </>
  );
}
