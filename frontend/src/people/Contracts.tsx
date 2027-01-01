import { useState, type FormEvent } from "react";
import { day, decimal, money } from "../billing/types";
import { api, download } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { NO_FILE } from "./common";

type Input = {
  employee_id: string; contract_type: string; start_date: string; end_date: string | null; trial_end_date: string | null; job_title: string;
  weekly_hours: number | string; fixed_term_reason: string; collective_agreement: string; notes?: string;
};
type Contract = Input & { id: string; employee: string; status: "draft" | "active" | "ended"; end_reason: string | null; file: string | null; can_manage: boolean };
type Salary = { id: string; employee_id: string; effective_from: string; monthly_gross: number; reason: string };
type Person = { id: string; name: string; job_title: string; weekly_hours: number; can_manage: boolean };
type Overview = { me: string | null; employees: Person[]; contracts: Contract[]; salaries: Salary[] };

const TYPES: Record<string, string> = { permanent: "CDI", fixed_term: "CDD", apprenticeship: "Apprentissage", professionalization: "Professionnalisation", internship: "Stage", other: "Autre" };
const REASONS: Record<string, string> = { resignation: "Démission", dismissal: "Licenciement", mutual_agreement: "Rupture conventionnelle", end_of_term: "Fin prévue au contrat", trial_period: "Rupture de la période d'essai", retirement: "Retraite", other: "Autre" };
const FIELDS = ["employee_id", "contract_type", "start_date", "end_date", "trial_end_date", "job_title", "weekly_hours", "fixed_term_reason", "collective_agreement", "notes"] as const;
const pick = (c: Contract) => ({ ...Object.fromEntries(FIELDS.map((k) => [k, c[k]])), weekly_hours: String(c.weekly_hours).replace(".", ",") }) as Input;
const isoDay = (offset = 0) => new Date(Date.now() + offset * 86_400_000).toLocaleDateString("sv-SE");

function state(c: Contract): [string, string] {
  if (c.status === "draft") return ["Brouillon", "neutral"];
  if (c.status === "ended" || (c.end_date && c.end_date < isoDay())) return ["Terminé", "neutral"];
  if (c.start_date > isoDay()) return ["À venir", "info"];
  if (c.end_date && c.end_date <= isoDay(60)) return [`Se termine le ${day(c.end_date)}`, "warn"];
  if (c.trial_end_date && c.trial_end_date >= isoDay()) return [`Essai jusqu'au ${day(c.trial_end_date)}`, "info"];
  return ["En cours", "good"];
}

export function Contracts({ base, licensed }: { base: string; licensed: boolean }) {
  const { data, error, reload } = useLoad<Overview>(`${base}/contracts`);
  const [editing, setEditing] = useState<{ id?: string; form: Input } | null>(null);
  const [ending, setEnding] = useState<Contract | null>(null);
  const [salaryOf, setSalaryOf] = useState("");
  const { busy, error: actionError, run } = useAction();
  if (!data) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  const managed = licensed ? data.employees.filter((e) => e.can_manage) : [];
  const done = () => { setEditing(null); setEnding(null); reload(); };
  if (editing) return <Edit base={base} initial={editing} people={managed} onClose={done} />;
  if (ending) return <End base={base} contract={ending} onClose={done} />;

  const act = (action: () => Promise<unknown>) => run(async () => { await action(); reload(); });
  const attach = (c: Contract, file?: File) => file && act(() => { const form = new FormData(); form.set("file", file); return api(`${base}/contracts/${c.id}/file`, form, "PUT"); });
  const start = () => setEditing({ form: { employee_id: "", contract_type: "permanent", start_date: "", end_date: null, trial_end_date: null, job_title: "", weekly_hours: "35", fixed_term_reason: "", collective_agreement: "", notes: "" } });
  const alone = data.employees.length <= 1 && data.me !== null && !managed.length;
  const person = alone ? data.employees[0] : data.employees.find((e) => e.id === salaryOf);
  return (
    <>
      <div className="title-row"><h1>{alone ? "Mon contrat" : "Contrats"}</h1>{managed.length > 0 && <button className="primary" onClick={start}>Nouveau contrat</button>}</div>
      {!data.me && !data.employees.length && <div className="notice banner">{NO_FILE}</div>}
      <Alert>{error || actionError}</Alert>
      <section className="panel">
        <div className="table-wrap"><table>
          <thead><tr>{!alone && <th>Salarié</th>}<th>Contrat</th><th>Poste</th><th>Du</th><th>Au</th><th className="num">Heures</th><th>État</th><th>Fichier</th><th /></tr></thead>
          <tbody>
            {data.contracts.map((c) => {
              const [label, tone] = state(c), title = `${TYPES[c.contract_type]} de ${c.employee}`, open = licensed && c.can_manage && c.status !== "ended";
              return <tr key={c.id}>{!alone && <td>{c.employee}</td>}<td>{TYPES[c.contract_type]}</td><td>{c.job_title || "—"}</td><td>{day(c.start_date)}</td><td>{c.end_date ? day(c.end_date) : "—"}{c.end_reason && <small className="muted"> {REASONS[c.end_reason]}</small>}</td>
                <td className="num">{c.weekly_hours.toLocaleString("fr-FR")}</td><td><span className={`status ${tone}`}>{label}</span></td>
                <td>{c.file ? <button className="link-button" disabled={busy} aria-label={`Télécharger le contrat : ${title}`} onClick={() => run(() => download(`${base}/contracts/${c.id}/file`, c.file!))}>Télécharger</button> : !open && "Aucun"}
                  {open && <label className="link-button file-button">{c.file ? "Remplacer" : "Ajouter"}<input type="file" className="sr-only" aria-label={`Fichier du contrat : ${title}`} accept=".pdf,.docx,.png,.jpg,.jpeg" onChange={(e) => attach(c, e.target.files?.[0])} /></label>}</td>
                <td>{open && <span className="row-actions">
                  <button className="link-button" aria-label={`Modifier : ${title}`} onClick={() => setEditing({ id: c.id, form: pick(c) })}>Modifier</button>
                  {c.status === "draft" ? <>
                    <button className="link-button" disabled={busy} aria-label={`Marquer signé : ${title}`} onClick={() => act(() => api(`${base}/contracts/${c.id}/sign`, undefined, "POST"))}>Marquer signé</button>
                    <button className="link-button" disabled={busy} aria-label={`Supprimer : ${title}`} onClick={() => act(() => api(`${base}/contracts/${c.id}`, undefined, "DELETE"))}>Supprimer</button>
                  </> : <button className="link-button" aria-label={`Mettre fin : ${title}`} onClick={() => setEnding(c)}>Mettre fin</button>}
                </span>}</td></tr>;
            })}
            {!data.contracts.length && <tr><td colSpan={9}>Aucun contrat.</td></tr>}
          </tbody>
        </table></div>
        {managed.length > 0 && data.contracts.some((c) => c.status === "draft") && <p className="muted">Un contrat dont le fichier est signé par tous dans Documents passe tout seul à l'état signé.</p>}
      </section>
      {data.employees.length > 0 && <section className="panel">
        <h2>Salaire</h2>
        {!alone && <label className="entity-picker">Salarié <select value={salaryOf} onChange={(e) => setSalaryOf(e.target.value)}><option value="">Choisir…</option>{data.employees.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}</select></label>}
        {person && <Salaries key={person.id} base={base} person={person} canWrite={licensed && person.can_manage} items={data.salaries.filter((s) => s.employee_id === person.id)} onChange={reload} />}
      </section>}
    </>
  );
}

function Salaries({ base, person, canWrite, items, onChange }: { base: string; person: Person; canWrite: boolean; items: Salary[]; onChange: () => void }) {
  const empty = { effective_from: "", monthly_gross: "", reason: "" };
  const [form, setForm] = useState(empty);
  const { busy, error, run } = useAction();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => { await api(`${base}/salaries`, { employee_id: person.id, ...form, monthly_gross: decimal(form.monthly_gross) }); setForm(empty); onChange(); });
  };
  return (
    <>
      <Alert>{error}</Alert>
      <div className="table-wrap"><table>
        <thead><tr><th>À partir du</th><th className="num">Brut mensuel</th><th>Motif</th></tr></thead>
        <tbody>{items.map((s) => <tr key={s.id}><td>{day(s.effective_from)}{s.effective_from > isoDay() && <small className="muted"> (à venir)</small>}</td><td className="num">{money(s.monthly_gross)}</td><td>{s.reason || "—"}</td></tr>)}
          {!items.length && <tr><td colSpan={3}>Aucun salaire enregistré.</td></tr>}</tbody>
      </table></div>
      {canWrite && <form onSubmit={submit}>
        <div className="fields">
          <Field label="À partir du"><input type="date" required value={form.effective_from} onChange={(e) => setForm({ ...form, effective_from: e.target.value })} /></Field>
          <Field label="Brut mensuel (€)"><input required inputMode="decimal" value={form.monthly_gross} onChange={(e) => setForm({ ...form, monthly_gross: e.target.value })} /></Field>
          <Field label="Motif"><input maxLength={200} value={form.reason} onChange={(e) => setForm({ ...form, reason: e.target.value })} /></Field>
        </div>
        <div className="actions"><button disabled={busy}>Enregistrer le salaire</button></div>
      </form>}
    </>
  );
}

function Edit({ base, initial, people, onClose }: { base: string; initial: { id?: string; form: Input }; people: Person[]; onClose: () => void }) {
  const [form, setForm] = useState(initial.form);
  const { busy, error, run } = useAction();
  const set = (change: Partial<Input>) => setForm({ ...form, ...change });
  const choose = (id: string) => { const p = people.find((x) => x.id === id); set({ employee_id: id, ...(p && { job_title: p.job_title, weekly_hours: String(p.weekly_hours).replace(".", ",") }) }); };
  const type = (contract_type: string) => set({ contract_type, ...(contract_type === "permanent" && { end_date: null }), ...(contract_type !== "fixed_term" && { fixed_term_reason: "" }) });
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => { await api(`${base}/contracts${initial.id ? `/${initial.id}` : ""}`, { ...form, weekly_hours: decimal(form.weekly_hours) }, initial.id ? "PUT" : "POST"); onClose(); });
  };
  return (
    <form className="panel" onSubmit={submit}>
      <h2>{initial.id ? "Modifier le contrat" : "Nouveau contrat"}</h2>
      <Alert>{error}</Alert>
      <div className="fields">
        <Field label="Salarié"><select required disabled={!!initial.id} value={form.employee_id} onChange={(e) => choose(e.target.value)}><option value="">Choisir…</option>{people.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></Field>
        <Field label="Type de contrat"><select value={form.contract_type} onChange={(e) => type(e.target.value)}>{Object.entries(TYPES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>
        <Field label="Poste"><input required maxLength={200} value={form.job_title} onChange={(e) => set({ job_title: e.target.value })} /></Field>
        <Field label="Heures par semaine"><input required inputMode="decimal" value={form.weekly_hours} onChange={(e) => set({ weekly_hours: e.target.value })} /></Field>
        <Field label="Date de début"><input type="date" required value={form.start_date} onChange={(e) => set({ start_date: e.target.value })} /></Field>
        {form.contract_type !== "permanent" && <Field label="Date de fin"><input type="date" required={form.contract_type !== "other"} value={form.end_date ?? ""} onChange={(e) => set({ end_date: e.target.value || null })} /></Field>}
        <Field label="Fin de la période d'essai"><input type="date" value={form.trial_end_date ?? ""} onChange={(e) => set({ trial_end_date: e.target.value || null })} /></Field>
        <Field label="Convention collective"><input maxLength={200} value={form.collective_agreement} onChange={(e) => set({ collective_agreement: e.target.value })} /></Field>
        {form.contract_type === "fixed_term" && <Field label="Motif du recours au CDD" wide><input required maxLength={300} value={form.fixed_term_reason} onChange={(e) => set({ fixed_term_reason: e.target.value })} /></Field>}
        <Field label="Notes (visibles des RH seulement)" wide><textarea rows={3} maxLength={1000} value={form.notes ?? ""} onChange={(e) => set({ notes: e.target.value })} /></Field>
      </div>
      <div className="actions"><button disabled={busy}>Enregistrer le contrat</button><button type="button" className="secondary" onClick={onClose}>Annuler</button></div>
    </form>
  );
}

function End({ base, contract, onClose }: { base: string; contract: Contract; onClose: () => void }) {
  const [form, setForm] = useState({ date: contract.end_date ?? "", reason: contract.contract_type === "permanent" ? "resignation" : "end_of_term" });
  const { busy, error, run } = useAction();
  return (
    <form className="panel" onSubmit={(e) => { e.preventDefault(); run(async () => { await api(`${base}/contracts/${contract.id}/end`, form); onClose(); }); }}>
      <h2>Fin du contrat de {contract.employee}</h2>
      <Alert>{error}</Alert>
      <div className="fields">
        <Field label="Dernier jour"><input type="date" required value={form.date} onChange={(e) => setForm({ ...form, date: e.target.value })} /></Field>
        <Field label="Raison"><select value={form.reason} onChange={(e) => setForm({ ...form, reason: e.target.value })}>{Object.entries(REASONS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>
      </div>
      <p className="muted">Le contrat ne pourra plus être modifié. Pensez à mettre à jour la fiche du salarié dans Salariés.</p>
      <div className="actions"><button disabled={busy}>Confirmer la fin du contrat</button><button type="button" className="secondary" onClick={onClose}>Annuler</button></div>
    </form>
  );
}
