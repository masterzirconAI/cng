import { useState } from "react";
import { download, type EntityAccess } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { today } from "../purchasing/types";
import { CustomReports } from "./CustomReports";
import { isNumber, show, type Type, type Value } from "./values";

type Report = { code: string; domain: string; title: string; uses_period: boolean; permission: string; columns: { key: string; label: string; type: Type }[] };
type Result = Report & { rows: Record<string, Value>[]; totals: Record<string, number> };

type Props = { base: string; entities: EntityAccess[] };

export function Reports(props: Props & { canManage: boolean }) {
  const [custom, setCustom] = useState(false);
  return (
    <>
      <h1>Rapports</h1>
      <div className="tabs" role="group" aria-label="Rapports">{[false, true].map((c) => <button key={String(c)} className={c === custom ? "active" : ""} aria-pressed={c === custom} onClick={() => setCustom(c)}>{c ? "Rapports sur mesure" : "Rapports prêts"}</button>)}</div>
      {custom ? <CustomReports {...props} /> : <Ready {...props} />}
    </>
  );
}

function Ready({ base, entities }: Props) {
  const { data: list, error } = useLoad<{ items: Report[] }>(`${base}/reports`);
  const [chosen, setChosen] = useState("");
  const [start, setStart] = useState(`${today().slice(0, 4)}-01-01`);
  const [end, setEnd] = useState(today());
  const [entity, setEntity] = useState("");
  const { busy, error: exportError, run } = useAction();
  const report = list?.items.find((r) => r.code === chosen) ?? list?.items[0];
  const readable = report ? entities.filter((e) => e.permissions.includes(report.permission)) : [];
  const place = readable.some((e) => e.id === entity) ? entity : "";
  const query = `?start=${start}&end=${end}${place && `&entity_id=${place}`}`;
  const result = useLoad<Result>(report && start && end ? `${base}/reports/${report.code}${query}` : "");
  if (!list || !report) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  const data = result.data?.code === report.code && !result.error ? result.data : null; // the previous report stays loaded until the next one arrives
  const domains = [...new Set(list.items.map((r) => r.domain))];
  return (
    <>
      <div className="title-row"><span /><div className="actions">{["xlsx", "csv"].map((f) => <button key={f} className="secondary" disabled={busy || !data?.rows.length} onClick={() => run(() => download(`${base}/reports/${report.code}/${f}${query}`, `${report.code}.${f}`))}>{f === "xlsx" ? "Exporter vers Excel" : "CSV"}</button>)}</div></div>
      <section className="panel"><div className="fields">
        <Field label="Rapport"><select value={report.code} onChange={(e) => setChosen(e.target.value)}>{domains.map((d) => <optgroup key={d} label={d}>{list.items.filter((r) => r.domain === d).map((r) => <option key={r.code} value={r.code}>{r.title}</option>)}</optgroup>)}</select></Field>
        {readable.length > 1 && <Field label="Société"><select value={place} onChange={(e) => setEntity(e.target.value)}><option value="">Toutes</option>{readable.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}</select></Field>}
        {report.uses_period && <><Field label="Du"><input type="date" value={start} onChange={(e) => setStart(e.target.value)} /></Field><Field label="Au"><input type="date" value={end} onChange={(e) => setEnd(e.target.value)} /></Field></>}
      </div></section>
      <Alert>{result.error || exportError}</Alert>
      <section className="panel">
        <h2>{report.title}</h2>{!report.uses_period && <p className="muted">Situation à ce jour.</p>}
        <div className="table-wrap"><table>
          <thead><tr>{report.columns.map((c) => <th key={c.key} className={isNumber(c.type) ? "num" : ""}>{c.label}</th>)}</tr></thead>
          <tbody>
            {data?.rows.map((r, i) => <tr key={i}>{report.columns.map((c) => <td key={c.key} className={isNumber(c.type) ? "num" : ""}>{show(r[c.key], c.type)}</td>)}</tr>)}
            {!data?.rows.length && <tr><td colSpan={report.columns.length}>{data ? "Aucune donnée sur cette période." : result.error ? "—" : "Chargement…"}</td></tr>}
          </tbody>
          {!!data && data.rows.length > 1 && <tfoot><tr>{report.columns.map((c, i) => <th key={c.key} className={isNumber(c.type) ? "num" : ""}>{isNumber(c.type) ? show(data.totals[c.key], c.type) : i === 0 ? "Total" : ""}</th>)}</tr></tfoot>}
        </table></div>
      </section>
    </>
  );
}
