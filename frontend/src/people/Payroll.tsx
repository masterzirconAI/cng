import { useState, type FormEvent } from "react";
import { day, decimal, money } from "../billing/types";
import { api, download, type EntityAccess } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";

type Unit = "amount" | "hours" | "days";
type Component = { id: string; code: string; name: string; component_type: "earning" | "deduction"; unit: Unit; is_active: boolean };
type Period = { id: string; entity_id: string; month: string; status: "open" | "approved"; approved_by: string | null; payslips: number; published: number };
type Overview = { mine: { id: string; month: string; gross: number; net: number }[]; periods: Period[]; components: Component[] };
type Item = {
  employee_id: string; payslip_id: string | null; employee_number: string; name: string; weekly_hours: number; entry: string | null; exit: string | null; monthly_gross: number | null; raised_on: string | null;
  hours: number; absences: { name: string; is_paid: boolean; days: number }[]; expenses: number; pending: number; note: string; status: "draft" | "published"; gross: number | null; net: number | null; file: string | null;
  lines: { component_id: string; quantity: number }[];
};
type Detail = { id: string; entity_id: string; month: string; status: "open" | "approved"; approved_by: string | null; can_manage: boolean; can_approve: boolean; without_contract: string[]; items: Item[] };

const UNITS: Record<Unit, string> = { amount: "€", hours: "h", days: "j" };
const UNIT_NAMES: Record<Unit, string> = { amount: "Montant en euros", hours: "Heures", days: "Jours" };
const monthName = (iso: string) => new Date(`${iso}T12:00:00`).toLocaleDateString("fr-FR", { month: "long", year: "numeric" });
const number = (n: number) => n.toLocaleString("fr-FR");
const input = (n: number | null) => (n === null ? "" : String(n).replace(".", ","));

export function Payroll({ base, entities, licensed }: { base: string; entities: EntityAccess[]; licensed: boolean }) {
  const root = `${base}/payroll`;
  const { data, error, reload } = useLoad<Overview>(root);
  const [open, setOpen] = useState("");
  const { busy, error: actionError, run } = useAction();
  const readable = entities.filter((e) => e.permissions.includes("payroll.read"));
  const managed = licensed ? entities.filter((e) => e.permissions.includes("payroll.manage")) : [];
  const [form, setForm] = useState({ entity_id: managed[0]?.id ?? "", month: "" });
  if (!data) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  if (open) return <Month root={root} id={open} components={data.components} entities={entities} licensed={licensed} onClose={() => { setOpen(""); reload(); }} />;
  const create = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      const { id } = await api<{ id: string }>(`${root}/periods`, { entity_id: form.entity_id, month: `${form.month}-01` });
      reload(); // the first month also creates the usual pay components
      setOpen(id);
    });
  };
  return (
    <>
      <h1>Paie</h1>
      <Alert>{error || actionError}</Alert>
      {readable.length > 0 && <>
        <section className="panel">
          <h2>Mois de paie</h2>
          <p className="muted">CNG rassemble les éléments du mois et remet les bulletins. Les cotisations, l'impôt et le net sont calculés par votre logiciel de paie ou votre cabinet comptable.</p>
          <div className="table-wrap"><table>
            <thead><tr><th>Mois</th>{entities.length > 1 && <th>Société</th>}<th>État</th><th>Bulletins remis</th></tr></thead>
            <tbody>{data.periods.map((p) => <tr key={p.id}><td><button className="link-button" onClick={() => setOpen(p.id)}>{monthName(p.month)}</button></td>
              {entities.length > 1 && <td>{entities.find((e) => e.id === p.entity_id)?.name}</td>}<td><span className={`status ${p.status === "open" ? "info" : "good"}`}>{p.status === "open" ? "En préparation" : "Validé"}</span></td><td>{p.status === "open" ? "—" : `${p.published} sur ${p.payslips}`}</td></tr>)}
              {!data.periods.length && <tr><td colSpan={4}>Aucun mois.</td></tr>}</tbody>
          </table></div>
          {managed.length > 0 && <form onSubmit={create}>
            <div className="fields">
              <Field label="Nouveau mois"><input type="month" required value={form.month} onChange={(e) => setForm({ ...form, month: e.target.value })} /></Field>
              {managed.length > 1 && <Field label="Société"><select value={form.entity_id} onChange={(e) => setForm({ ...form, entity_id: e.target.value })}>{managed.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}</select></Field>}
            </div>
            <div className="actions"><button disabled={busy}>Préparer ce mois</button></div>
          </form>}
        </section>
        {data.components.length > 0 && <Components root={root} items={data.components} canWrite={managed.length > 0 && managed.length === entities.length} onChange={reload} />}
      </>}
      <section className="panel">
        <h2>Mes bulletins</h2>
        <div className="table-wrap"><table>
          <thead><tr><th>Mois</th><th className="num">Brut</th><th className="num">Net</th><th /></tr></thead>
          <tbody>{data.mine.map((s) => <tr key={s.id}><td>{monthName(s.month)}</td><td className="num">{money(s.gross)}</td><td className="num">{money(s.net)}</td>
            <td><button className="link-button" disabled={busy} aria-label={`Télécharger le bulletin de ${monthName(s.month)}`} onClick={() => run(() => download(`${root}/payslips/${s.id}/file`, `bulletin-${s.month.slice(0, 7)}.pdf`))}>Télécharger</button></td></tr>)}
            {!data.mine.length && <tr><td colSpan={4}>Aucun bulletin.</td></tr>}</tbody>
        </table></div>
      </section>
    </>
  );
}

function Month({ root, id, components, entities, licensed, onClose }: { root: string; id: string; components: Component[]; entities: EntityAccess[]; licensed: boolean; onClose: () => void }) {
  const path = `${root}/periods/${id}`;
  const { data, error, reload } = useLoad<Detail>(path);
  const [editing, setEditing] = useState<Item | null>(null);
  const { busy, error: actionError, run } = useAction();
  if (!data) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  const isOpen = data.status === "open", canManage = licensed && data.can_manage;
  const act = (action: () => Promise<unknown>) => run(async () => { await action(); reload(); });
  const attach = (item: Item, file?: File) => file && act(() => { const form = new FormData(); form.set("file", file); return api(`${root}/payslips/${item.payslip_id}/file`, form, "PUT"); });
  const pending = data.items.filter((i) => i.pending > 0), unpaid = data.items.filter((i) => i.monthly_gross === null);
  if (editing) return <Elements path={path} item={editing} components={components} onClose={() => { setEditing(null); reload(); }} />;
  return (
    <>
      <button className="link-button" onClick={onClose}>← Retour aux mois</button>
      <div className="title-row"><h1>Paie de {monthName(data.month)}</h1><div className="actions">
        <button className="secondary" disabled={busy || !data.items.length} onClick={() => run(() => download(`${path}/csv`))}>Exporter (CSV)</button>
        {licensed && data.can_approve && isOpen && <button className="primary" disabled={busy || !data.items.length} onClick={() => act(() => api(`${path}/approve`, undefined, "POST"))}>Valider les éléments</button>}
        {licensed && data.can_approve && !isOpen && !data.items.some((i) => i.file) && <button className="secondary" disabled={busy} onClick={() => act(() => api(`${path}/reopen`, undefined, "POST"))}>Rouvrir</button>}
      </div></div>
      {entities.length > 1 && <p className="muted">{entities.find((e) => e.id === data.entity_id)?.name}</p>}
      <Alert>{error || actionError}</Alert>
      {data.without_contract.length > 0 && <div className="notice banner">Sans contrat signé ce mois-ci, donc absents de cette paie : {data.without_contract.join(", ")}.</div>}
      {isOpen && unpaid.length > 0 && <div className="notice banner">Salaire à renseigner dans Contrats : {unpaid.map((i) => i.name).join(", ")}.</div>}
      {isOpen && pending.length > 0 && <div className="notice banner">Absences ou heures encore à valider : {pending.map((i) => i.name).join(", ")}.</div>}
      {!isOpen && <p className="muted">Validé par {data.approved_by}. Ajoutez maintenant le bulletin PDF de chaque salarié, puis remettez-le.</p>}
      <section className="panel">
        <div className="table-wrap"><table>
          <thead><tr><th>Salarié</th><th className="num">Brut mensuel</th><th>Absences</th><th className="num">Heures validées</th><th>Éléments du mois</th><th className="num">Frais à rembourser</th><th>{isOpen ? "" : "Bulletin"}</th></tr></thead>
          <tbody>{data.items.map((i) => <tr key={i.employee_id}>
            <td>{i.name}<small className="muted sub">{[i.employee_number, i.entry && `entrée le ${day(i.entry)}`, i.exit && `sortie le ${day(i.exit)}`].filter(Boolean).join(", ")}</small></td>
            <td className="num">{i.monthly_gross === null ? "—" : money(i.monthly_gross)}{i.raised_on && <small className="muted sub">depuis le {day(i.raised_on)}</small>}</td>
            <td>{i.absences.map((a) => <div key={a.name}>{a.name} : {number(a.days)} j{!a.is_paid && " (non payé)"}</div>)}{!i.absences.length && "—"}</td><td className="num">{number(i.hours)}</td>
            <td className="text">{i.lines.map((l) => { const c = components.find((x) => x.id === l.component_id); return <div key={l.component_id}>{c?.name} : {number(l.quantity)} {c && UNITS[c.unit]}</div>; })}{i.note && <small className="muted">{i.note}</small>}{!i.lines.length && !i.note && "—"}</td>
            <td className="num">{money(i.expenses)}</td>
            <td>{isOpen ? canManage && <button className="link-button" aria-label={`Saisir les éléments de ${i.name}`} onClick={() => setEditing(i)}>Saisir</button>
              : <Payslip root={root} item={i} canManage={canManage} busy={busy} onFile={(file) => attach(i, file)} onDone={reload} />}</td></tr>)}
            {!data.items.length && <tr><td colSpan={7}>Aucun salarié avec un contrat signé sur ce mois.</td></tr>}</tbody>
        </table></div>
      </section>
    </>
  );
}

function Payslip({ root, item, canManage, busy, onFile, onDone }: { root: string; item: Item; canManage: boolean; busy: boolean; onFile: (file?: File) => void; onDone: () => void }) {
  const [form, setForm] = useState<{ gross: string; net: string } | null>(null);
  const { busy: sending, error, run } = useAction();
  const path = `${root}/payslips/${item.payslip_id}`;
  if (form) return (
    <form onSubmit={(e) => { e.preventDefault(); run(async () => { await api(`${path}/publish`, { gross: decimal(form.gross), net: decimal(form.net) }); setForm(null); onDone(); }); }}>
      <Alert>{error}</Alert>
      <Field label="Brut du bulletin (€)"><input required inputMode="decimal" value={form.gross} onChange={(e) => setForm({ ...form, gross: e.target.value })} /></Field>
      <Field label="Net payé (€)"><input required inputMode="decimal" value={form.net} onChange={(e) => setForm({ ...form, net: e.target.value })} /></Field>
      <div className="row-actions"><button className="link-button" disabled={sending}>Confirmer la remise</button><button type="button" className="link-button" onClick={() => setForm(null)}>Annuler</button></div>
    </form>
  );
  return (
    <div className="row-actions">
      {item.status === "published" && <span className="status good">Remis</span>}
      {item.file && <button className="link-button" disabled={sending} aria-label={`Télécharger le bulletin de ${item.name}`} onClick={() => run(() => download(`${path}/file`, item.file!))}>Télécharger</button>}
      {canManage && <label className="link-button file-button">{item.file ? "Remplacer" : "Ajouter le PDF"}<input type="file" className="sr-only" disabled={busy} aria-label={`Bulletin de ${item.name}`} accept=".pdf" onChange={(e) => onFile(e.target.files?.[0])} /></label>}
      {canManage && item.file && <button className="link-button" aria-label={`${item.status === "published" ? "Corriger les montants" : "Remettre le bulletin"} : ${item.name}`} onClick={() => setForm(item.status === "published" ? { gross: input(item.gross), net: input(item.net) } : { gross: "", net: "" })}>{item.status === "published" ? "Corriger" : "Remettre"}</button>}
    </div>
  );
}

function Elements({ path, item, components, onClose }: { path: string; item: Item; components: Component[]; onClose: () => void }) {
  const [values, setValues] = useState<Record<string, string>>(Object.fromEntries(item.lines.map((l) => [l.component_id, input(l.quantity)])));
  const [note, setNote] = useState(item.note);
  const { busy, error, run } = useAction();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    const lines = Object.entries(values).filter(([, v]) => v.trim()).map(([component_id, v]) => ({ component_id, quantity: decimal(v) }));
    run(async () => { await api(`${path}/employees/${item.employee_id}`, { lines, note }, "PUT"); onClose(); });
  };
  return (
    <form className="panel" onSubmit={submit}>
      <h2>Éléments du mois : {item.name}</h2>
      <Alert>{error}</Alert>
      <div className="fields">
        {components.filter((c) => c.is_active || values[c.id]).map((c) => <Field key={c.id} label={`${c.name} (${UNITS[c.unit]})`}><input inputMode="decimal" value={values[c.id] ?? ""} onChange={(e) => setValues({ ...values, [c.id]: e.target.value })} /></Field>)}
        <Field label="Remarque pour le gestionnaire de paie" wide><textarea rows={2} maxLength={1000} value={note} onChange={(e) => setNote(e.target.value)} /></Field>
      </div>
      <div className="actions"><button disabled={busy}>Enregistrer les éléments</button><button type="button" className="secondary" onClick={onClose}>Annuler</button></div>
    </form>
  );
}

const NEW: Omit<Component, "id"> & { id?: string } = { code: "", name: "", component_type: "earning", unit: "amount", is_active: true };

function Components({ root, items, canWrite, onChange }: { root: string; items: Component[]; canWrite: boolean; onChange: () => void }) {
  const [form, setForm] = useState<typeof NEW | null>(null);
  const { busy, error, run } = useAction();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    const { id, ...body } = form!;
    run(async () => { await api(`${root}/components${id ? `/${id}` : ""}`, body, id ? "PUT" : "POST"); setForm(null); onChange(); });
  };
  return (
    <section className="panel">
      <div className="title-row"><h2>Éléments de paie</h2>{canWrite && !form && <button className="secondary" onClick={() => setForm(NEW)}>Nouvel élément</button>}</div>
      <Alert>{error}</Alert>
      {form && <form onSubmit={submit}>
        <div className="fields">
          <Field label="Code de l'élément"><input required maxLength={20} pattern="[A-Za-z0-9_\-]+" value={form.code} onChange={(e) => setForm({ ...form, code: e.target.value })} /></Field>
          <Field label="Nom de l'élément"><input required maxLength={200} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></Field>
          <Field label="Effet"><select value={form.component_type} onChange={(e) => setForm({ ...form, component_type: e.target.value as Component["component_type"] })}><option value="earning">À ajouter</option><option value="deduction">À déduire</option></select></Field>
          <Field label="Unité"><select value={form.unit} onChange={(e) => setForm({ ...form, unit: e.target.value as Unit })}>{Object.entries(UNIT_NAMES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>
        </div>
        <label className="check"><input type="checkbox" checked={form.is_active} onChange={(e) => setForm({ ...form, is_active: e.target.checked })} /> Proposé à la saisie</label>
        <div className="actions"><button disabled={busy}>Enregistrer l'élément</button><button type="button" className="secondary" onClick={() => setForm(null)}>Annuler</button></div>
      </form>}
      <div className="table-wrap"><table>
        <thead><tr><th>Code</th><th>Nom</th><th>Effet</th><th>Unité</th><th /></tr></thead>
        <tbody>{items.map((c) => <tr key={c.id}><td>{c.code}</td><td>{c.name}{!c.is_active && <small className="muted"> (inactif)</small>}</td><td>{c.component_type === "earning" ? "À ajouter" : "À déduire"}</td><td>{UNIT_NAMES[c.unit]}</td>
          <td>{canWrite && <button className="link-button" aria-label={`Modifier l'élément ${c.name}`} onClick={() => setForm(c)}>Modifier</button>}</td></tr>)}</tbody>
      </table></div>
    </section>
  );
}
