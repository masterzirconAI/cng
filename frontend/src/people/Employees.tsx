import { useState, type FormEvent } from "react";
import { decimal } from "../billing/types";
import { api, type EntityAccess } from "../lib/api";
import { Alert, Field, useAction, useLoad, useTarget } from "../lib/ui";

type EmployeeStatus = "active" | "on_leave" | "inactive" | "terminated";
type EmployeeInput = {
  entity_id: string; employee_number: string; first_name: string; last_name: string; email: string; user_id: string | null; department_id: string | null;
  manager_id: string | null; job_title: string; status: EmployeeStatus; hire_date: string | null; termination_date: string | null; weekly_hours: number | string;
};
/** The administrative part is only sent for the files the user may see in full. */
type Employee = Partial<EmployeeInput> & Pick<EmployeeInput, "entity_id" | "first_name" | "last_name" | "email" | "job_title" | "department_id" | "manager_id"> & {
  id: string; department: string | null; manager: string | null; can_manage: boolean;
};
type Department = { id: string; code: string; name: string };
type Overview = { me: string | null; items: Employee[]; departments: Department[]; accounts: { user_id: string; email: string }[] };

const STATUSES: Record<EmployeeStatus, string> = { active: "Actif", on_leave: "Absence longue", inactive: "Inactif", terminated: "Parti" };
const blank = (entity: string): EmployeeInput => ({
  entity_id: entity, employee_number: "", first_name: "", last_name: "", email: "", user_id: null, department_id: null, manager_id: null, job_title: "",
  status: "active", hire_date: null, termination_date: null, weekly_hours: 35,
});
const pick = (e: Employee) => Object.fromEntries(Object.keys(blank("")).map((k) => [k, e[k as keyof EmployeeInput]])) as EmployeeInput;

export function Employees({ base, entities, licensed, target, onImport }: { base: string; entities: EntityAccess[]; licensed: boolean; target?: string | null; onImport?: () => void }) {
  const { data, error, reload } = useLoad<Overview>(`${base}/employees`);
  const [editing, setEditing] = useState<{ id?: string; form: EmployeeInput } | null>(null);
  const [search, setSearch] = useState("");
  const [former, setFormer] = useState(false);
  const { busy, error: saveError, run } = useAction();
  useTarget(target, data?.items, (e) => { setSearch(`${e.first_name} ${e.last_name}`); setFormer(["inactive", "terminated"].includes(e.status ?? "")); });
  const managed = licensed ? entities.filter((e) => e.permissions.includes("hr.employee.manage")) : [];

  if (editing && data) {
    const { id, form } = editing;
    const set = (change: Partial<EmployeeInput>) => setEditing({ id, form: { ...form, ...change } });
    const submit = (event: FormEvent) => {
      event.preventDefault();
      run(async () => {
        await api(`${base}/employees${id ? `/${id}` : ""}`, { ...form, weekly_hours: decimal(form.weekly_hours) }, id ? "PUT" : "POST");
        setEditing(null);
        reload();
      });
    };
    const linked = new Set(data.items.filter((e) => e.id !== id).map((e) => e.user_id));
    return (
      <form className="panel" onSubmit={submit}>
        <h2>{id ? "Modifier la fiche" : "Nouveau salarié"}</h2>
        <Alert>{saveError}</Alert>
        <div className="fields">
          <Field label="Prénom"><input required value={form.first_name} onChange={(e) => set({ first_name: e.target.value })} /></Field>
          <Field label="Nom"><input required value={form.last_name} onChange={(e) => set({ last_name: e.target.value })} /></Field>
          <Field label="Matricule"><input required maxLength={40} value={form.employee_number} onChange={(e) => set({ employee_number: e.target.value })} /></Field>
          {entities.length > 1 && <Field label="Société"><select value={form.entity_id} onChange={(e) => set({ entity_id: e.target.value })}>{managed.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}</select></Field>}
          <Field label="Poste"><input value={form.job_title} onChange={(e) => set({ job_title: e.target.value })} /></Field>
          <Field label="Service"><select value={form.department_id ?? ""} onChange={(e) => set({ department_id: e.target.value || null })}><option value="">Aucun</option>{data.departments.map((d) => <option key={d.id} value={d.id}>{d.name}</option>)}</select></Field>
          <Field label="Responsable"><select value={form.manager_id ?? ""} onChange={(e) => set({ manager_id: e.target.value || null })}><option value="">Aucun</option>{data.items.filter((e) => e.id !== id).map((e) => <option key={e.id} value={e.id}>{e.first_name} {e.last_name}</option>)}</select></Field>
          <Field label="Email professionnel"><input type="email" value={form.email} onChange={(e) => set({ email: e.target.value })} /></Field>
          <Field label="Compte CNG"><select value={form.user_id ?? ""} onChange={(e) => set({ user_id: e.target.value || null })}><option value="">Aucun</option>{data.accounts.filter((a) => !linked.has(a.user_id)).map((a) => <option key={a.user_id} value={a.user_id}>{a.email}</option>)}</select></Field>
          <Field label="Heures par semaine"><input required inputMode="decimal" value={form.weekly_hours} onChange={(e) => set({ weekly_hours: e.target.value })} /></Field>
          <Field label="Date d'embauche"><input type="date" value={form.hire_date ?? ""} onChange={(e) => set({ hire_date: e.target.value || null })} /></Field>
          <Field label="Date de départ"><input type="date" value={form.termination_date ?? ""} onChange={(e) => set({ termination_date: e.target.value || null })} /></Field>
          <Field label="Situation"><select value={form.status} onChange={(e) => set({ status: e.target.value as EmployeeStatus })}>{Object.entries(STATUSES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>
        </div>
        <p className="muted">Le compte CNG permet au salarié de demander ses congés et de saisir ses heures. Invitez-le d'abord dans Équipe.</p>
        <div className="actions"><button disabled={busy}>Enregistrer</button><button type="button" className="secondary" onClick={() => setEditing(null)}>Annuler</button></div>
      </form>
    );
  }

  const rows = data?.items.filter((e) => ["inactive", "terminated"].includes(e.status ?? "") === former
    && `${e.first_name} ${e.last_name} ${e.job_title} ${e.department ?? ""} ${e.employee_number ?? ""}`.toLowerCase().includes(search.toLowerCase())) ?? [];
  const wide = managed.length === entities.length && managed.length > 0;
  return (
    <>
      <div className="title-row"><h1>Salariés</h1>{managed.length > 0 && data && <div className="actions">{onImport && <button className="secondary" onClick={onImport}>Importer</button>}<button className="primary" onClick={() => setEditing({ form: blank(managed[0].id) })}>Nouveau salarié</button></div>}</div>
      <Alert>{error}</Alert>
      <section className="panel">
        <div className="filters">
          <input type="search" aria-label="Rechercher un salarié" placeholder="Rechercher…" value={search} onChange={(e) => setSearch(e.target.value)} />
          <label className="check"><input type="checkbox" checked={former} onChange={(e) => setFormer(e.target.checked)} /> Inactifs et partis</label>
        </div>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Nom</th><th>Poste</th><th>Service</th>{entities.length > 1 && <th>Société</th>}<th>Responsable</th><th>Email</th><th /></tr></thead>
            <tbody>
              {rows.map((e) => (
                <tr key={e.id}><td>{e.first_name} {e.last_name}{e.id === data?.me && " (vous)"}</td><td>{e.job_title || "—"}</td><td>{e.department ?? "—"}</td>
                  {entities.length > 1 && <td>{entities.find((x) => x.id === e.entity_id)?.name ?? "—"}</td>}<td>{e.manager ?? "—"}</td><td>{e.email || "—"}</td>
                  <td>{licensed && e.can_manage && <button className="link-button" aria-label={`Modifier ${e.first_name} ${e.last_name}`} onClick={() => setEditing({ id: e.id, form: pick(e) })}>Modifier</button>}</td></tr>
              ))}
              {!rows.length && <tr><td colSpan={7}>{data ? "Aucun salarié." : "Chargement…"}</td></tr>}
            </tbody>
          </table>
        </div>
      </section>
      {wide && data && <Departments base={base} items={data.departments} onChange={reload} />}
    </>
  );
}

function Departments({ base, items, onChange }: { base: string; items: Department[]; onChange: () => void }) {
  const [form, setForm] = useState({ id: "", code: "", name: "" });
  const { busy, error, run } = useAction();
  const { id, code, name } = form;
  return (
    <form className="panel" onSubmit={(e) => { e.preventDefault(); run(async () => { await api(`${base}/departments${id ? `/${id}` : ""}`, { code, name }, id ? "PUT" : "POST"); setForm({ id: "", code: "", name: "" }); onChange(); }); }}>
      <h2>Services</h2>
      <Alert>{error}</Alert>
      {items.length > 0 && <div className="table-wrap"><table><thead><tr><th>Code</th><th>Nom</th><th /></tr></thead>
        <tbody>{items.map((d) => <tr key={d.id}><td>{d.code}</td><td>{d.name}</td><td><button type="button" className="link-button" aria-label={`Modifier le service ${d.name}`} onClick={() => setForm(d)}>Modifier</button></td></tr>)}</tbody></table></div>}
      <div className="fields">
        <Field label="Code du service"><input required maxLength={20} pattern="[A-Za-z0-9_\-]+" value={code} onChange={(e) => setForm({ ...form, code: e.target.value })} /></Field>
        <Field label="Nom du service"><input required value={name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></Field>
      </div>
      <div className="actions"><button disabled={busy}>{id ? "Enregistrer le service" : "Ajouter le service"}</button>{id && <button type="button" className="secondary" onClick={() => setForm({ id: "", code: "", name: "" })}>Annuler</button>}</div>
    </form>
  );
}
