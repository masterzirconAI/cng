import { day } from "../billing/types";
import { api } from "../lib/api";
import { Alert, useAction, useLoad } from "../lib/ui";

type Schedule = {
  mail_ready: boolean; can_choose: boolean; mine: { frequency: string; next_on: string; last_sent_at: string | null; last_error: string } | null; people: { id: string; email: string; frequency: string | null }[];
};
const OFTEN = { "": "Non", daily: "Chaque jour", weekly: "Chaque lundi", monthly: "Le 1er du mois" };

/** Who receives a saved report by e-mail, and when. */
export function Sending({ path }: { path: string }) {
  const { data, error, reload } = useLoad<Schedule>(path);
  const { busy, error: actionError, run } = useAction();
  if (!data) return <Alert>{error}</Alert>;
  const choose = (frequency: string, user_id: string | null = null) => run(async () => { await api(path, { frequency: frequency || null, user_id }, "PUT"); reload(); });
  const select = (label: string, value: string | null, user: string | null = null) => <select aria-label={label} disabled={busy} value={value ?? ""} onChange={(e) => choose(e.target.value, user)}>{Object.entries(OFTEN).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select>;
  return (
    <section className="panel" aria-label="Envoi par e-mail">
      <h2>Envoi par e-mail</h2>
      <Alert>{actionError}</Alert>
      {!data.mail_ready && <div className="notice">L'envoi d'e-mails n'est pas encore activé par CNG. Vos choix sont gardés et servent dès l'activation.</div>}
      {data.mine?.last_error && <p className="status warning">{data.mine.last_error}</p>}
      <div className="table-wrap"><table>
        <thead><tr><th>Personne</th><th>Reçoit ce rapport en Excel</th></tr></thead>
        <tbody>
          <tr><td>Vous</td><td>{select("Je le reçois", data.mine?.frequency ?? null)}{data.mine && <small className="sub muted">Prochain envoi le {day(data.mine.next_on)} à 6 h</small>}</td></tr>
          {data.people.map((p) => <tr key={p.id}><td>{p.email}</td><td>{select(`Envoi à ${p.email}`, p.frequency, p.id)}</td></tr>)}
        </tbody>
      </table></div>
      <p className="muted">Chacun reçoit les données auxquelles il a droit ce jour-là, et peut arrêter ses envois ici.</p>
    </section>
  );
}
