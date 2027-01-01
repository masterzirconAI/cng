import { useState } from "react";
import { day, decimal, money, percent } from "../billing/types";
import type { Choice, Opportunity, Person } from "../crm/types";
import { api, type EntityAccess } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { today } from "../purchasing/types";

type Status = "planned" | "active" | "on_hold" | "completed" | "cancelled";
type TaskStatus = "todo" | "in_progress" | "done";
type Priority = "low" | "normal" | "high";
type Row = {
  id: string; entity_id: string; code: string; name: string; status: Status; customer_id: string | null; customer: string | null; manager_user_id: string | null; manager: string | null;
  start_date: string | null; end_date: string | null; budget_hours: number; hours: number; pending_hours: number; tasks: number; tasks_done: number; is_late: boolean; can_manage: boolean; can_run: boolean;
};
type Task = {
  id: string; title: string; description: string; status: TaskStatus; priority: Priority; due_on: string | null; assignee_user_id: string | null; assignee: string | null;
  milestone_id: string | null; is_late: boolean; is_mine: boolean;
};
type Milestone = { id: string; name: string; due_on: string; reached_on: string | null; is_late: boolean };
type Project = Row & {
  description: string; budget_amount: number | null; money: (Money & { time_counted: boolean }) | null; opportunity_id: string | null; opportunity: string | null; team: Person[]; milestones: Milestone[]; task_list: Task[];
  people: { name: string; hours: number; pending_hours: number }[];
};
type Money = { billed: number; purchases: number; committed: number; expenses: number; time: number; cost: number; margin: number };
type Profit = Money & { id: string; code: string; name: string; status: Status; budget_amount: number };
type Choices = { customers: Choice[]; people: Person[] };
type Props = { base: string; entities: EntityAccess[]; writable: EntityAccess[]; crm: boolean; target?: string | null };

const STATUSES: Record<Status, [label: string, tone: string]> = {
  planned: ["Prévu", "neutral"], active: ["En cours", "info"], on_hold: ["En pause", "neutral"], completed: ["Terminé", "good"], cancelled: ["Annulé", "neutral"],
};
const TASK_STATUSES: Record<TaskStatus, string> = { todo: "À faire", in_progress: "En cours", done: "Terminée" };
const PRIORITIES: Record<Priority, string> = { low: "Basse", normal: "Normale", high: "Haute" };
const hours = (n: number) => `${n.toLocaleString("fr-FR")} h`;
const Badge = ({ project: p }: { project: Row }) => <><span className={`status ${STATUSES[p.status][1]}`}>{STATUSES[p.status][0]}</span>{p.is_late && <> <span className="status bad">En retard</span></>}</>;
const spent = (p: Row) => (p.budget_hours ? `${hours(p.hours)} sur ${hours(p.budget_hours)}` : hours(p.hours));

export function Projects(props: Props) {
  const [view, setView] = useState<{ id?: string; project?: Project; edit?: boolean }>(props.target ? { id: props.target } : {});
  if (view.edit) return <Editor {...props} project={view.project} onSaved={(id) => setView({ id })} onCancel={() => setView({ id: view.project?.id })} />;
  if (view.id) return <Details key={view.id} {...props} id={view.id} onOpen={(id) => setView({ id })} onEdit={(project) => setView({ project, edit: true })} onClose={() => setView({})} />;
  return <List {...props} onOpen={(id) => setView({ id })} onNew={() => setView({ edit: true })} />;
}

function List({ base, entities, writable, onOpen, onNew }: Props & { onOpen: (id: string) => void; onNew: () => void }) {
  const { data, error } = useLoad<{ items: Row[] }>(`${base}/projects`);
  const [search, setSearch] = useState("");
  const [closed, setClosed] = useState(false);
  const rows = data?.items.filter((p) => (closed || !["completed", "cancelled"].includes(p.status)) && `${p.code} ${p.name} ${p.customer ?? ""}`.toLowerCase().includes(search.toLowerCase())) ?? [];
  return (
    <>
      <div className="title-row"><h1>Projets</h1>{writable.some((e) => e.is_active) && <button className="primary" onClick={onNew}>Nouveau projet</button>}</div>
      <Alert>{error}</Alert>
      <section className="panel">
        <div className="filters">
          <input type="search" aria-label="Rechercher un projet" placeholder="Rechercher…" value={search} onChange={(e) => setSearch(e.target.value)} />
          <label className="check"><input type="checkbox" checked={closed} onChange={(e) => setClosed(e.target.checked)} /> Terminés et annulés</label>
        </div>
        <div className="table-wrap"><table>
          <thead><tr><th>Projet</th><th>Client</th>{entities.length > 1 && <th>Société</th>}<th>Fin prévue</th><th className="num">Tâches</th><th className="num">Temps validé</th><th>État</th></tr></thead>
          <tbody>
            {rows.map((p) => <tr key={p.id}><td><button className="link-button" onClick={() => onOpen(p.id)}>{p.code} {p.name}</button></td><td>{p.customer ?? "Interne"}</td>
              {entities.length > 1 && <td>{entities.find((e) => e.id === p.entity_id)?.name ?? "—"}</td>}<td>{day(p.end_date)}</td><td className="num">{p.tasks_done} / {p.tasks}</td>
              <td className="num">{spent(p)}{p.budget_hours > 0 && p.hours > p.budget_hours && <div className="warning">Budget dépassé</div>}</td><td><Badge project={p} /></td></tr>)}
            {!rows.length && <tr><td colSpan={7}>{data ? "Aucun projet pour vous." : "Chargement…"}</td></tr>}
          </tbody>
        </table></div>
      </section>
      <Profitability base={base} closed={closed} onOpen={onOpen} />
    </>
  );
}

const rate = (m: Money) => (m.billed > 0 ? percent(Math.round((m.margin / m.billed) * 100)) : "—");

function Profitability({ base, closed, onOpen }: { base: string; closed: boolean; onOpen: (id: string) => void }) {
  const { data, error } = useLoad<{ items: Profit[] }>(`${base}/projects/profitability`);
  const rows = data?.items.filter((p) => (closed || !["completed", "cancelled"].includes(p.status)) && (p.billed || p.cost || p.committed || p.budget_amount)) ?? [];
  if (!rows.length) return <Alert>{error}</Alert>;
  return (
    <section className="panel" aria-label="Rentabilité">
      <h2>Rentabilité</h2>
      <p className="muted">Montants hors taxes. Le coût réunit les achats, les frais et le temps validés.</p>
      <div className="table-wrap"><table>
        <thead><tr><th>Projet</th><th className="num">Budget</th><th className="num">Facturé</th><th className="num">Coût</th><th className="num">Marge</th><th className="num">Taux</th></tr></thead>
        <tbody>{rows.map((p) => <tr key={p.id}><td><button className="link-button" aria-label={`Ouvrir ${p.code}`} onClick={() => onOpen(p.id)}>{p.code} {p.name}</button></td><td className="num">{p.budget_amount ? money(p.budget_amount) : "—"}</td><td className="num">{money(p.billed)}</td><td className="num">{money(p.cost)}{p.budget_amount > 0 && p.cost > p.budget_amount && <div className="warning">Au-dessus du budget</div>}</td><td className="num">{money(p.margin)}</td><td className="num">{rate(p)}</td></tr>)}</tbody>
      </table></div>
    </section>
  );
}

function Editor({ base, writable, crm, project: p, onSaved, onCancel }: Props & { project?: Project; onSaved: (id: string) => void; onCancel: () => void }) {
  const choices = useLoad<Choices>(`${base}/projects/choices`);
  const deals = useLoad<{ items: Opportunity[] }>(crm ? `${base}/crm/opportunities` : "").data?.items ?? [];
  const [form, setForm] = useState({
    entity_id: p?.entity_id ?? writable.find((e) => e.is_active)!.id, code: p?.code ?? "", name: p?.name ?? "", description: p?.description ?? "", status: p?.status ?? "active" as Status, customer_id: p?.customer_id ?? "",
    opportunity_id: p?.opportunity_id ?? "", manager_user_id: p?.manager_user_id ?? "", start_date: p?.start_date ?? "", end_date: p?.end_date ?? "",
    budget_hours: String(p?.budget_hours || "").replace(".", ","), budget_amount: String(p?.budget_amount || "").replace(".", ","),
  });
  const [team, setTeam] = useState<Person[]>(p?.team ?? []);
  const { busy, error, run } = useAction();
  const set = (change: Partial<typeof form>) => setForm({ ...form, ...change });
  const people = choices.data?.people ?? [];
  const won = deals.filter((o) => o.stage === "won" && o.entity_id === form.entity_id && o.customer_id === form.customer_id);
  return (
    <form className="panel" onSubmit={(e) => { e.preventDefault(); run(async () => {
      const body = {
        ...form, customer_id: form.customer_id || null, opportunity_id: form.opportunity_id || null, manager_user_id: form.manager_user_id || null, start_date: form.start_date || null, end_date: form.end_date || null,
        budget_hours: decimal(form.budget_hours) || "0", budget_amount: decimal(form.budget_amount) || "0", team: team.map((t) => t.id),
      };
      if (p) await api(`${base}/projects/${p.id}`, body, "PUT");
      onSaved(p?.id ?? (await api<{ id: string }>(`${base}/projects`, body)).id);
    }); }}>
      <h2>{p ? "Modifier le projet" : "Nouveau projet"}</h2>
      <Alert>{error || choices.error}</Alert>
      <div className="fields">
        <Field label="Code"><input required maxLength={20} pattern="[A-Za-z0-9_\-]+" value={form.code} onChange={(e) => set({ code: e.target.value })} /></Field>
        <Field label="Nom du projet"><input required maxLength={500} value={form.name} onChange={(e) => set({ name: e.target.value })} /></Field>
        {!p && writable.length > 1 && <Field label="Société"><select value={form.entity_id} onChange={(e) => set({ entity_id: e.target.value, opportunity_id: "" })}>{writable.filter((e) => e.is_active).map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}</select></Field>}
        <Field label="Client"><select value={form.customer_id} onChange={(e) => set({ customer_id: e.target.value, opportunity_id: "" })}><option value="">Projet interne</option>{choices.data?.customers.filter((c) => !c.archived || c.id === form.customer_id).map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></Field>
        {(won.length > 0 || form.opportunity_id) && <Field label="Opportunité gagnée"><select value={form.opportunity_id} onChange={(e) => set({ opportunity_id: e.target.value })}><option value="">Aucune</option>
          {p?.opportunity_id && p.customer_id === form.customer_id && !won.some((o) => o.id === p.opportunity_id) && <option value={p.opportunity_id}>{p.opportunity}</option>}{won.map((o) => <option key={o.id} value={o.id}>{o.name}</option>)}</select></Field>}
        <Field label="État"><select value={form.status} onChange={(e) => set({ status: e.target.value as Status })}>{Object.entries(STATUSES).map(([k, [label]]) => <option key={k} value={k}>{label}</option>)}</select></Field>
        <Field label="Début"><input type="date" value={form.start_date} onChange={(e) => set({ start_date: e.target.value })} /></Field>
        <Field label="Fin prévue"><input type="date" min={form.start_date} value={form.end_date} onChange={(e) => set({ end_date: e.target.value })} /></Field>
        <Field label="Temps prévu (heures)"><input inputMode="decimal" value={form.budget_hours} onChange={(e) => set({ budget_hours: e.target.value })} /></Field>
        <Field label="Budget HT (€)"><input inputMode="decimal" value={form.budget_amount} onChange={(e) => set({ budget_amount: e.target.value })} /></Field>
        <Field label="Chef de projet"><select value={form.manager_user_id} onChange={(e) => set({ manager_user_id: e.target.value })}><option value="">Personne</option>
          {p?.manager_user_id && choices.data && !people.some((x) => x.id === p.manager_user_id) && <option value={p.manager_user_id}>{p.manager} (parti)</option>}{people.map((x) => <option key={x.id} value={x.id}>{x.email}</option>)}</select></Field>
        <Field label="Ajouter à l'équipe"><select value="" onChange={(e) => { const found = people.find((x) => x.id === e.target.value); if (found) setTeam([...team, found]); }}><option value="">Choisir une personne…</option>{people.filter((x) => !team.some((t) => t.id === x.id)).map((x) => <option key={x.id} value={x.id}>{x.email}</option>)}</select></Field>
        <Field label="Description" wide><textarea rows={3} maxLength={2000} value={form.description} onChange={(e) => set({ description: e.target.value })} /></Field>
      </div>
      {team.length > 0 && <><h3>Équipe</h3><ul className="entries">{team.map((t) => <li key={t.id}>{t.email} <button type="button" className="link-button" aria-label={`Retirer ${t.email}`} onClick={() => setTeam(team.filter((x) => x.id !== t.id))}>Retirer</button></li>)}</ul></>}
      <div className="actions"><button disabled={busy}>Enregistrer le projet</button><button type="button" className="secondary" onClick={onCancel}>Annuler</button></div>
    </form>
  );
}

type TaskForm = { id?: string; title: string; description: string; status: TaskStatus; priority: Priority; due_on: string; assignee_user_id: string; milestone_id: string };
type MilestoneForm = { id?: string; name: string; due_on: string; reached_on: string };

function Details({ base, id, onEdit, onOpen, onClose }: Props & { id: string; onOpen: (id: string) => void; onEdit: (project: Project) => void; onClose: () => void }) {
  const path = `${base}/projects/${id}`;
  const { data: p, error, reload } = useLoad<Project>(path);
  const [task, setTask] = useState<TaskForm | null>(null);
  const [milestone, setMilestone] = useState<MilestoneForm | null>(null);
  const [copying, setCopying] = useState(false);
  const [mine, setMine] = useState(false);
  const { busy, error: actionError, run } = useAction();
  if (!p) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  const act = (action: () => Promise<unknown>) => run(async () => { await action(); setTask(null); setMilestone(null); reload(); });
  const open = !["completed", "cancelled"].includes(p.status);
  const people = [...p.team, ...(p.manager_user_id && !p.team.some((t) => t.id === p.manager_user_id) ? [{ id: p.manager_user_id, email: p.manager ?? "" }] : [])];
  const items = p.task_list.filter((t) => !mine || t.is_mine);
  const edit = ({ id, title, description, status, priority, due_on, assignee_user_id, milestone_id }: Task) => setTask({ id, title, description, status, priority, due_on: due_on ?? "", assignee_user_id: assignee_user_id ?? "", milestone_id: milestone_id ?? "" });
  return (
    <>
      <button className="link-button back" onClick={onClose}>← Retour à la liste</button>
      <div className="title-row"><h1>{p.code} {p.name} <Badge project={p} /></h1>{p.can_manage && <div className="actions"><button className="secondary" onClick={() => onEdit(p)}>Modifier le projet</button>{!copying && <button className="secondary" onClick={() => setCopying(true)}>Dupliquer</button>}</div>}</div>
      {copying && <form className="panel" onSubmit={(e) => { e.preventDefault(); const f = new FormData(e.currentTarget); run(async () => onOpen((await api<{ id: string }>(`${path}/copy`, { code: f.get("code"), name: f.get("name"), start_date: f.get("start") || null, customer_id: f.has("customer") ? p.customer_id : null })).id)); }}>
        <h2>Dupliquer {p.code}</h2>
        <p className="muted">Les tâches, les jalons et l'équipe sont repris. Les échéances se décalent avec la date de début.</p>
        <div className="fields">
          <Field label="Code"><input name="code" required maxLength={20} pattern="[A-Za-z0-9_\-]+" /></Field>
          <Field label="Nom du projet"><input name="name" required maxLength={500} defaultValue={p.name} /></Field>
          <Field label="Début"><input type="date" name="start" defaultValue={today()} /></Field>
        </div>
        {p.customer && <label className="check"><input type="checkbox" name="customer" defaultChecked /> Garder le client {p.customer}</label>}
        <div className="actions"><button disabled={busy}>Créer la copie</button><button type="button" className="secondary" onClick={() => setCopying(false)}>Annuler</button></div>
      </form>}
      <Alert>{error || actionError}</Alert>
      <div className="metrics">
        <article className="metric"><span>Tâches terminées</span><strong>{p.tasks_done} / {p.tasks}</strong><small>{p.tasks ? percent(Math.round((p.tasks_done / p.tasks) * 100)) : "aucune tâche"}</small></article>
        <article className="metric"><span>Temps validé</span><strong>{hours(p.hours)}</strong><small>{p.budget_hours ? `sur ${hours(p.budget_hours)} prévues` : "sans budget de temps"}{p.pending_hours > 0 && `, ${hours(p.pending_hours)} à valider`}</small></article>
        {p.budget_amount !== null && <article className="metric"><span>Budget</span><strong>{money(p.budget_amount)}</strong><small>HT</small></article>}
      </div>
      {p.money && <section className="panel" aria-label="Argent du projet">
        <h2>Coût et marge</h2>
        <div className="table-wrap"><table>
          <tbody>
            <tr><th scope="row">Facturé au client, avoirs déduits</th><td className="num">{money(p.money.billed)}</td></tr>
            <tr><th scope="row">Achats validés</th><td className="num">{money(0 - p.money.purchases)}</td></tr>
            <tr><th scope="row">Notes de frais acceptées</th><td className="num">{money(0 - p.money.expenses)}</td></tr>
            <tr><th scope="row">Temps validé</th><td className="num">{p.money.time_counted ? money(0 - p.money.time) : "non compté"}</td></tr>
            <tr><th scope="row"><b>Marge ({rate(p.money)})</b></th><td className="num"><b>{money(p.money.margin)}</b></td></tr>
            {p.money.committed > 0 && <tr><th scope="row">Commandé, pas encore facturé par les fournisseurs</th><td className="num">{money(p.money.committed)}</td></tr>}
          </tbody>
        </table></div>
        <p className="muted">Hors taxes. Une facture, une commande ou une dépense entre dans le projet quand vous le choisissez sur sa fiche ; ce qui en découle suit.{!p.money.time_counted && " Pour compter le temps, indiquez le coût d'une heure dans Réglages."}</p>
      </section>}
      <section className="panel">
        <dl className="facts">
          <div><dt>Client</dt><dd>{p.customer ?? "Projet interne"}</dd></div><div><dt>Chef de projet</dt><dd>{p.manager ?? "—"}</dd></div>
          <div><dt>Début</dt><dd>{day(p.start_date)}</dd></div><div><dt>Fin prévue</dt><dd>{day(p.end_date)}</dd></div>
          {p.opportunity && <div><dt>Opportunité</dt><dd>{p.opportunity}</dd></div>}<div><dt>Équipe</dt><dd>{p.team.map((t) => t.email).join(", ") || "—"}</dd></div>
        </dl>
        {p.description && <p className="text">{p.description}</p>}
      </section>
      <section className="panel">
        <div className="title-row"><h2>Tâches</h2>{p.can_run && !task && <button className="primary" onClick={() => setTask({ title: "", description: "", status: "todo", priority: "normal", due_on: "", assignee_user_id: "", milestone_id: "" })}>Nouvelle tâche</button>}</div>
        {task && <form onSubmit={(e) => { e.preventDefault(); const { id: taskId, ...body } = task; act(() => api(`${path}/tasks${taskId ? `/${taskId}` : ""}`, { ...body, due_on: body.due_on || null, assignee_user_id: body.assignee_user_id || null, milestone_id: body.milestone_id || null }, taskId ? "PUT" : "POST")); }}>
          <div className="fields">
            <Field label="Tâche"><input required maxLength={500} value={task.title} onChange={(e) => setTask({ ...task, title: e.target.value })} /></Field>
            <Field label="Confiée à"><select value={task.assignee_user_id} onChange={(e) => setTask({ ...task, assignee_user_id: e.target.value })}><option value="">Personne</option>
              {task.assignee_user_id && !people.some((x) => x.id === task.assignee_user_id) && <option value={task.assignee_user_id}>{p.task_list.find((t) => t.id === task.id)?.assignee}</option>}{people.map((x) => <option key={x.id} value={x.id}>{x.email}</option>)}</select></Field>
            <Field label="Échéance"><input type="date" value={task.due_on} onChange={(e) => setTask({ ...task, due_on: e.target.value })} /></Field>
            <Field label="Priorité"><select value={task.priority} onChange={(e) => setTask({ ...task, priority: e.target.value as Priority })}>{Object.entries(PRIORITIES).map(([k, label]) => <option key={k} value={k}>{label}</option>)}</select></Field>
            {p.milestones.length > 0 && <Field label="Jalon"><select value={task.milestone_id} onChange={(e) => setTask({ ...task, milestone_id: e.target.value })}><option value="">Aucun</option>{p.milestones.map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}</select></Field>}
            <Field label="Détail" wide><textarea rows={2} maxLength={2000} value={task.description} onChange={(e) => setTask({ ...task, description: e.target.value })} /></Field>
          </div>
          <div className="actions"><button disabled={busy}>Enregistrer la tâche</button>{task.id && <button type="button" className="secondary" disabled={busy} onClick={() => act(() => api(`${path}/tasks/${task.id}`, undefined, "DELETE"))}>Supprimer la tâche</button>}<button type="button" className="secondary" onClick={() => setTask(null)}>Annuler</button></div>
        </form>}
        {p.task_list.some((t) => t.is_mine) && <div className="filters"><label className="check"><input type="checkbox" checked={mine} onChange={(e) => setMine(e.target.checked)} /> Seulement les miennes</label></div>}
        <div className="table-wrap"><table>
          <thead><tr><th>Tâche</th><th>Confiée à</th><th>Échéance</th><th>État</th><th /></tr></thead>
          <tbody>
            {items.map((t) => <tr key={t.id}><td>{t.title}{t.priority === "high" && <> <span className="status bad">Haute</span></>}{t.priority === "low" && <> <span className="status neutral">Basse</span></>}
                {t.description && <div className="muted text">{t.description}</div>}{t.milestone_id && <div className="muted">Jalon : {p.milestones.find((m) => m.id === t.milestone_id)?.name}</div>}</td>
              <td>{t.assignee ?? "—"}</td><td>{day(t.due_on)}{t.is_late && <> <span className="status bad">En retard</span></>}</td>
              <td>{open && (p.can_run || t.is_mine) ? <select aria-label={`État : ${t.title}`} disabled={busy} value={t.status} onChange={(e) => act(() => api(`${path}/tasks/${t.id}/status`, { status: e.target.value }, "PUT"))}>{Object.entries(TASK_STATUSES).map(([k, label]) => <option key={k} value={k}>{label}</option>)}</select> : TASK_STATUSES[t.status]}</td>
              <td>{p.can_run && <button className="link-button" aria-label={`Modifier : ${t.title}`} onClick={() => edit(t)}>Modifier</button>}</td></tr>)}
            {!items.length && <tr><td colSpan={5}>Aucune tâche.</td></tr>}
          </tbody>
        </table></div>
      </section>
      <section className="panel">
        <div className="title-row"><h2>Jalons</h2>{p.can_run && !milestone && <button className="secondary" onClick={() => setMilestone({ name: "", due_on: "", reached_on: "" })}>Nouveau jalon</button>}</div>
        {milestone && <form onSubmit={(e) => { e.preventDefault(); const { id: milestoneId, ...body } = milestone; act(() => api(`${path}/milestones${milestoneId ? `/${milestoneId}` : ""}`, { ...body, reached_on: body.reached_on || null }, milestoneId ? "PUT" : "POST")); }}>
          <div className="fields">
            <Field label="Nom du jalon"><input required maxLength={500} value={milestone.name} onChange={(e) => setMilestone({ ...milestone, name: e.target.value })} /></Field>
            <Field label="Prévu le"><input type="date" required value={milestone.due_on} onChange={(e) => setMilestone({ ...milestone, due_on: e.target.value })} /></Field>
            <Field label="Atteint le"><input type="date" max={today()} value={milestone.reached_on} onChange={(e) => setMilestone({ ...milestone, reached_on: e.target.value })} /></Field>
          </div>
          <div className="actions"><button disabled={busy}>Enregistrer le jalon</button>{milestone.id && <button type="button" className="secondary" disabled={busy} onClick={() => act(() => api(`${path}/milestones/${milestone.id}`, undefined, "DELETE"))}>Supprimer le jalon</button>}<button type="button" className="secondary" onClick={() => setMilestone(null)}>Annuler</button></div>
        </form>}
        {p.milestones.length ? <div className="table-wrap"><table>
          <thead><tr><th>Jalon</th><th>Prévu le</th><th>Atteint le</th><th /></tr></thead>
          <tbody>{p.milestones.map((m) => <tr key={m.id}><td>{m.name}</td><td>{day(m.due_on)}{m.is_late && <> <span className="status bad">En retard</span></>}</td><td>{day(m.reached_on)}</td>
            <td>{p.can_run && <button className="link-button" aria-label={`Modifier : ${m.name}`} onClick={() => setMilestone({ id: m.id, name: m.name, due_on: m.due_on, reached_on: m.reached_on ?? "" })}>Modifier</button>}</td></tr>)}</tbody>
        </table></div> : <p className="muted">Aucun jalon.</p>}
      </section>
      {p.people.length > 0 && <section className="panel"><h2>Temps par personne</h2><div className="table-wrap"><table>
        <thead><tr><th>Salarié</th><th className="num">Validé</th><th className="num">À valider</th></tr></thead>
        <tbody>{p.people.map((x) => <tr key={x.name}><td>{x.name}</td><td className="num">{hours(x.hours)}</td><td className="num">{hours(x.pending_hours)}</td></tr>)}</tbody>
      </table></div></section>}
    </>
  );
}
