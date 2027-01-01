import { useState, type FormEvent } from "react";
import { day, decimal } from "../billing/types";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { today } from "../purchasing/types";
import { LeaveCalendar } from "./LeaveCalendar";
import { Decide, NO_FILE, Status } from "./common";

type LeaveType = { id: string; code: string; name: string; is_paid: boolean; requires_approval: boolean; tracks_balance: boolean; is_active: boolean } & Accrual;
type Accrual = { accrual_per_year: number | null; accrual_from: string | null; period_month: number; accrual_round_up: boolean; accrual_share: number };
type Balance = { employee_id: string; employee: string; type_id: string; type: string; balance: number; available: number; can_credit: boolean };
type Request = {
  id: string; employee_id: string; employee: string; type: string; start_date: string; end_date: string; starts_at_noon: boolean; ends_at_noon: boolean;
  days: number; reason: string; status: string; decision_comment: string; can_decide: boolean; can_cancel: boolean;
};
type Overview = { me: string | null; can_configure: boolean; types: LeaveType[]; balances: Balance[]; requests: Request[] };

const days = (n: number) => `${n.toLocaleString("fr-FR")} j`;
const period = (r: Request) => (r.start_date === r.end_date
  ? `${day(r.start_date)}${r.starts_at_noon ? " (après-midi)" : r.ends_at_noon ? " (matin)" : ""}`
  : `${day(r.start_date)}${r.starts_at_noon ? " après-midi" : ""} au ${day(r.end_date)}${r.ends_at_noon ? " matin" : ""}`);

export function Leave({ base }: { base: string }) {
  const { data, error, reload } = useLoad<Overview>(`${base}/leave`);
  const [asking, setAsking] = useState(false);
  const [shown, setShown] = useState<Balance | null>(null);
  const { busy, error: actionError, run } = useAction();
  if (!data) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;

  const mine = data.balances.filter((b) => b.employee_id === data.me);
  const others = data.balances.filter((b) => b.employee_id !== data.me);
  const waiting = data.requests.filter((r) => r.can_decide);
  const people = [...new Map(data.balances.filter((b) => b.can_credit && b.employee_id !== data.me).map((b) => [b.employee_id, b.employee])).entries()];
  const showNames = data.requests.some((r) => r.employee_id !== data.me);
  return (
    <>
      <div className="title-row"><h1>Congés</h1>{(data.me || people.length > 0) && !asking && <button className="primary" onClick={() => setAsking(true)}>Demander un congé</button>}</div>
      {!data.me && <div className="notice banner">{NO_FILE}</div>}
      <Alert>{error || actionError}</Alert>
      {mine.length > 0 && <div className="metrics">{mine.map((b) => (
        <article className="metric" key={b.type_id}><span>{b.type}</span><strong>{days(b.balance)}</strong><small>{b.available === b.balance ? "disponibles" : `dont ${days(b.balance - b.available)} en attente`}</small><button className="link-button" aria-label={`Détail : ${b.type}`} onClick={() => setShown(b)}>Détail</button></article>
      ))}</div>}
      {shown && <History key={shown.employee_id + shown.type_id} base={base} balance={shown} onClose={() => setShown(null)} />}
      {asking && <Ask base={base} me={data.me} people={people} types={data.types.filter((t) => t.is_active)} onDone={() => { setAsking(false); reload(); }} onCancel={() => setAsking(false)} />}
      {waiting.length > 0 && (
        <section className="panel">
          <h2>À valider</h2>
          <div className="table-wrap"><table>
            <thead><tr><th>Salarié</th><th>Type</th><th>Période</th><th className="num">Durée</th><th>Motif</th><th /></tr></thead>
            <tbody>{waiting.map((r) => <tr key={r.id}><td>{r.employee}</td><td>{r.type}</td><td>{period(r)}</td><td className="num">{days(r.days)}</td><td className="text">{r.reason || "—"}</td>
              <td><Decide path={`${base}/leave/requests/${r.id}`} subject={`${r.employee}, ${period(r)}`} onDone={reload} /></td></tr>)}</tbody>
          </table></div>
        </section>
      )}
      <section className="panel">
        <h2>Demandes</h2>
        <div className="table-wrap"><table>
          <thead><tr>{showNames && <th>Salarié</th>}<th>Type</th><th>Période</th><th className="num">Durée</th><th>État</th><th /></tr></thead>
          <tbody>
            {data.requests.map((r) => <tr key={r.id}>{showNames && <td>{r.employee}</td>}<td>{r.type}</td><td>{period(r)}</td><td className="num">{days(r.days)}</td>
              <td><Status value={r.status} comment={r.decision_comment} /></td>
              <td>{r.can_cancel && <button className="link-button" disabled={busy} aria-label={`Annuler : ${r.employee}, ${period(r)}`} onClick={() => run(async () => { await api(`${base}/leave/requests/${r.id}/cancel`, undefined, "POST"); reload(); })}>Annuler</button>}</td></tr>)}
            {!data.requests.length && <tr><td colSpan={6}>Aucune demande.</td></tr>}
          </tbody>
        </table></div>
      </section>
      <LeaveCalendar base={base} />
      {others.length > 0 && (
        <section className="panel">
          <h2>Soldes</h2>
          <div className="table-wrap"><table>
            <thead><tr><th>Salarié</th><th>Type</th><th className="num">Solde</th><th className="num">Après demandes en attente</th><th /></tr></thead>
            <tbody>{others.map((b) => <tr key={b.employee_id + b.type_id}><td>{b.employee}</td><td>{b.type}</td><td className="num">{days(b.balance)}</td><td className="num">{days(b.available)}</td><td><button className="link-button" aria-label={`Détail : ${b.employee}, ${b.type}`} onClick={() => { setShown(b); window.scrollTo(0, 0); }}>Détail</button></td></tr>)}</tbody>
          </table></div>
        </section>
      )}
      {data.balances.some((b) => b.can_credit) && <Credit base={base} everyone={data.can_configure} balances={data.balances.filter((b) => b.can_credit)} types={data.types.filter((t) => t.tracks_balance && t.is_active)} onDone={reload} />}
      {data.can_configure && <Types base={base} types={data.types} onDone={reload} />}
    </>
  );
}

function History({ base, balance, onClose }: { base: string; balance: Balance; onClose: () => void }) {
  const { data, error } = useLoad<{ items: { date: string; days: number; reason: string; automatic: boolean }[] }>(`${base}/leave/history?employee_id=${balance.employee_id}&type_id=${balance.type_id}`);
  return (
    <section className="panel">
      <h2>{balance.type}, {balance.employee} : {days(balance.balance)}</h2>
      <Alert>{error}</Alert>
      <div className="table-wrap"><table>
        <thead><tr><th>Date</th><th>Raison</th><th className="num">Jours</th></tr></thead>
        <tbody>{data?.items.map((m, i) => <tr key={i}><td>{day(m.date)}</td><td>{m.reason}{m.automatic && <> <span className="status neutral">Automatique</span></>}</td><td className="num">{m.days > 0 && "+"}{m.days.toLocaleString("fr-FR")}</td></tr>)}
          {data && !data.items.length && <tr><td colSpan={3}>Aucun mouvement.</td></tr>}</tbody>
      </table></div>
      <div className="actions"><button className="secondary" onClick={onClose}>Fermer</button></div>
    </section>
  );
}

function Ask({ base, me, people, types, onDone, onCancel }: { base: string; me: string | null; people: [string, string][]; types: LeaveType[]; onDone: () => void; onCancel: () => void }) {
  const { busy, error, run } = useAction();
  const [start, setStart] = useState("");
  const [end, setEnd] = useState("");
  const submit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    const f = new FormData(event.currentTarget);
    run(async () => {
      await api(`${base}/leave/requests`, {
        employee_id: f.get("employee") || null, type_id: f.get("type"), start_date: start, end_date: end,
        starts_at_noon: f.has("noon_start"), ends_at_noon: f.has("noon_end"), reason: f.get("reason"),
      });
      onDone();
    });
  };
  return (
    <form className="panel" onSubmit={submit}>
      <h2>Demander un congé</h2>
      <Alert>{error}</Alert>
      <div className="fields">
        {people.length > 0 && <Field label="Pour"><select name="employee">{me && <option value="">Moi</option>}{people.map(([id, name]) => <option key={id} value={id}>{name}</option>)}</select></Field>}
        <Field label="Type de congé"><select name="type" defaultValue={types.find((t) => t.code === "CP")?.id}>{types.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}</select></Field>
        <Field label="Premier jour"><input type="date" required value={start} onChange={(e) => { setStart(e.target.value); if (!end || end < e.target.value) setEnd(e.target.value); }} /></Field>
        <Field label="Dernier jour"><input type="date" required min={start} value={end} onChange={(e) => setEnd(e.target.value)} /></Field>
        <Field label="Motif (facultatif)" wide><input name="reason" maxLength={1000} /></Field>
      </div>
      <label className="check"><input type="checkbox" name="noon_start" /> Commence l'après-midi</label>
      <label className="check"><input type="checkbox" name="noon_end" /> Finit le midi</label>
      <p className="muted">Les week-ends et les jours fériés ne sont pas décomptés.</p>
      <div className="actions"><button disabled={busy}>Envoyer la demande</button><button type="button" className="secondary" onClick={onCancel}>Annuler</button></div>
    </form>
  );
}

function Credit({ base, everyone, balances, types, onDone }: { base: string; everyone: boolean; balances: Balance[]; types: LeaveType[]; onDone: () => void }) {
  const { busy, error, run } = useAction();
  const [done, setDone] = useState("");
  const people = [...new Map(balances.map((b) => [b.employee_id, b.employee])).entries()];
  const submit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    const form = event.currentTarget, f = new FormData(form);
    setDone("");
    run(async () => {
      const { employees } = await api<{ employees: number }>(`${base}/leave/credits`, { employee_id: f.get("employee") || null, type_id: f.get("type"), days: decimal(String(f.get("days"))), reason: f.get("reason") });
      form.reset();
      setDone(employees > 1 ? `Soldes mis à jour pour ${employees} salariés.` : "Solde mis à jour.");
      onDone();
    });
  };
  return (
    <form className="panel" onSubmit={submit}>
      <h2>Ajouter des jours</h2>
      <Alert>{error}</Alert>
      {done && <div className="notice banner" role="status">{done}</div>}
      <div className="fields">
        <Field label="Salarié"><select name="employee">{everyone && <option value="">Tous les salariés actifs</option>}{people.map(([id, name]) => <option key={id} value={id}>{name}</option>)}</select></Field>
        <Field label="Solde"><select name="type">{types.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}</select></Field>
        <Field label="Jours (négatif pour en retirer)"><input name="days" required inputMode="decimal" /></Field>
        <Field label="Raison"><input name="reason" required maxLength={200} placeholder="Acquis de juin" /></Field>
      </div>
      <div className="actions"><button disabled={busy}>Mettre à jour les soldes</button></div>
    </form>
  );
}

const NEW_TYPE = { code: "", name: "", is_paid: true, requires_approval: true, tracks_balance: true, is_active: true, accrual_per_year: null, accrual_from: null, period_month: 6, accrual_round_up: true, accrual_share: 100 };
const MONTHS = ["Janvier", "Février", "Mars", "Avril", "Mai", "Juin", "Juillet", "Août", "Septembre", "Octobre", "Novembre", "Décembre"];
const OPTIONS = { is_paid: "Payé", requires_approval: "À valider", tracks_balance: "Suivi par un solde", is_active: "Proposé aux salariés" };

function Types({ base, types, onDone }: { base: string; types: LeaveType[]; onDone: () => void }) {
  const [editing, setEditing] = useState<{ id?: string; form: Omit<LeaveType, "id"> } | null>(null);
  const set = (change: Partial<LeaveType>) => editing && setEditing({ ...editing, form: { ...editing.form, ...change } });
  const { busy, error, run } = useAction();
  return (
    <section className="panel">
      <h2>Types de congé</h2>
      <Alert>{error}</Alert>
      <div className="table-wrap"><table>
        <thead><tr><th>Code</th><th>Nom</th>{Object.values(OPTIONS).map((o) => <th key={o}>{o}</th>)}<th>Acquisition</th><th /></tr></thead>
        <tbody>{types.map(({ id, ...t }) => <tr key={id}><td>{t.code}</td><td>{t.name}</td>{Object.keys(OPTIONS).map((o) => <td key={o}>{t[o as keyof typeof OPTIONS] ? "Oui" : "Non"}</td>)}<td>{t.accrual_per_year ? `${days(t.accrual_per_year)} par an` : "À la main"}</td>
          <td><button className="link-button" aria-label={`Modifier le type ${t.name}`} onClick={() => setEditing({ id, form: t })}>Modifier</button></td></tr>)}</tbody>
      </table></div>
      {!editing ? <div className="actions"><button className="secondary" onClick={() => setEditing({ form: NEW_TYPE })}>Nouveau type</button></div> : (
        <form onSubmit={(e) => { e.preventDefault(); run(async () => { await api(`${base}/leave/types${editing.id ? `/${editing.id}` : ""}`, editing.form, editing.id ? "PUT" : "POST"); setEditing(null); onDone(); }); }}>
          <div className="fields">
            <Field label="Code"><input required maxLength={20} pattern="[A-Za-z0-9_\-]+" value={editing.form.code} onChange={(e) => setEditing({ ...editing, form: { ...editing.form, code: e.target.value } })} /></Field>
            <Field label="Nom"><input required value={editing.form.name} onChange={(e) => setEditing({ ...editing, form: { ...editing.form, name: e.target.value } })} /></Field>
          </div>
          {(Object.keys(OPTIONS) as (keyof typeof OPTIONS)[]).map((o) => <label className="check" key={o}><input type="checkbox" checked={editing.form[o]} onChange={(e) => setEditing({ ...editing, form: { ...editing.form, [o]: e.target.checked } })} /> {OPTIONS[o]}</label>)}
          {editing.form.tracks_balance && <>
            <label className="check"><input type="checkbox" checked={editing.form.accrual_per_year !== null} onChange={(e) => set(e.target.checked ? { accrual_per_year: 25, accrual_from: `${today().slice(0, 7)}-01` } : { accrual_per_year: null, accrual_from: null })} /> Ajouter les jours automatiquement chaque mois</label>
            {editing.form.accrual_per_year !== null && <>
              <div className="fields">
                <Field label="Jours ouvrés par an"><input type="number" required min={0.01} max={100} step={0.01} value={editing.form.accrual_per_year} onChange={(e) => set({ accrual_per_year: Number(e.target.value) })} /></Field>
                <Field label="Premier mois compté"><input type="month" required value={editing.form.accrual_from?.slice(0, 7) ?? ""} onChange={(e) => set({ accrual_from: `${e.target.value}-01` })} /></Field>
                <Field label="Début de l'année d'acquisition"><select value={editing.form.period_month} onChange={(e) => set({ period_month: Number(e.target.value) })}>{MONTHS.map((m, i) => <option key={m} value={i + 1}>{m}</option>)}</select></Field>
              </div>
              <label className="check"><input type="checkbox" checked={editing.form.accrual_round_up} onChange={(e) => set({ accrual_round_up: e.target.checked })} /> Arrondir au jour supérieur à la fin de l'année d'acquisition</label>
              <p className="muted">Un douzième est ajouté à la fin de chaque mois, au prorata des dates d'embauche et de départ. Avant de l'activer, vérifiez que les soldes de départ s'arrêtent bien au mois précédent.</p>
            </>}
          </>}
          <div className="fields"><Field label="Part des congés acquise pendant cette absence (%)"><input type="number" required min={0} max={100} step={1} value={editing.form.accrual_share} onChange={(e) => set({ accrual_share: Number(e.target.value) })} /></Field></div>
          <div className="actions"><button disabled={busy}>Enregistrer le type</button><button type="button" className="secondary" onClick={() => setEditing(null)}>Annuler</button></div>
        </form>
      )}
    </section>
  );
}
