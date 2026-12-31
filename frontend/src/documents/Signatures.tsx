import { useEffect, useState } from "react";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";

type Signer = { id: string; name: string; email: string; status: string; invited_at: string | null; opened_at: string | null; signed_at: string | null; decline_reason: string | null; mail: "sent" | "waiting" | "failed" };
type Item = { id: string; version: number; signed_version: number | null; status: string; message: string; ordered: boolean; requested_by: string; created_at: string; expires_at: string; signers: Signer[] };
type Data = { can_manage: boolean; enabled: boolean; mail: boolean; days: number; people: string[]; items: Item[] };

const STATUS: Record<string, [string, string]> = {
  open: ["En cours", "info"], sealing: ["Fichier signé en préparation", "info"], completed: ["Signé par tous", "good"], declined: ["Refusé", "bad"], cancelled: ["Annulée", "neutral"], expired: ["Expirée", "neutral"],
};
const time = (value: string) => new Date(value).toLocaleString("fr-FR", { dateStyle: "short", timeStyle: "short" });
const day = (value: string) => new Date(value).toLocaleDateString("fr-FR");

function progress(s: Signer, open: boolean): string {
  if (s.signed_at) return `A signé le ${time(s.signed_at)}`;
  if (s.status === "declined") return `A refusé : ${s.decline_reason}`;
  if (!open) return "N'a pas signé";
  if (s.status === "waiting") return "Sera invité après la personne précédente";
  if (s.mail === "failed") return "E-mail non envoyé";
  if (!s.invited_at) return "E-mail en attente d'envoi";
  return s.opened_at ? `A ouvert le document le ${time(s.opened_at)}` : `Invité le ${time(s.invited_at)}`;
}

/** Electronic signature of a PDF: who must sign, and how far they are. */
export function Signatures({ path, version, archived, onSigned }: { path: string; version: number; archived: boolean; onSigned: () => void }) {
  const { data, error, reload } = useLoad<Data>(path);
  const { busy, error: actionError, run } = useAction();
  const [people, setPeople] = useState<{ name: string; email: string }[] | null>(null);
  const sealing = data?.items[0]?.status === "sealing";
  useEffect(() => {
    if (!sealing) return;
    const timer = setInterval(() => reload(), 5000);
    return () => { clearInterval(timer); onSigned(); };  // the signed version is there
  }, [sealing]);
  if (!data) return <Alert>{error}</Alert>;
  const act = (action: () => Promise<unknown>) => run(async () => { await action(); reload(); });
  const active = data.items.some((i) => i.status === "open" || i.status === "sealing" || i.signed_version === version);
  const change = (n: number, value: object) => setPeople(people!.map((p, i) => (i === n ? { ...p, ...value } : p)));
  return (
    <section className="panel" aria-label="Signature électronique">
      <div className="title-row"><h2>Signature électronique</h2>
        {data.can_manage && data.enabled && data.mail && !archived && !active && !people && <button className="secondary" onClick={() => setPeople([{ name: "", email: "" }])}>Faire signer</button>}</div>
      <Alert>{actionError}</Alert>
      {people && <form onSubmit={(e) => { e.preventDefault(); const f = new FormData(e.currentTarget); act(async () => { await api(path, { signers: people, message: f.get("message"), ordered: f.has("ordered"), days: Number(f.get("days")) }); setPeople(null); }); }}>
        <p className="muted">Chaque personne reçoit un lien personnel, lit le document et signe avec un code envoyé à son adresse. C'est une signature simple : pour un acte qui exige une signature avancée ou qualifiée, passez par un prestataire de confiance.</p>
        <datalist id="signers">{data.people.map((p) => <option key={p} value={p} />)}</datalist>
        {people.map((p, n) => <div className="fields" key={n}>
          <Field label={`Nom du signataire ${n + 1}`}><input required minLength={2} maxLength={120} value={p.name} onChange={(e) => change(n, { name: e.target.value })} /></Field>
          <Field label={`E-mail du signataire ${n + 1}`}><input type="email" required list="signers" value={p.email} onChange={(e) => change(n, { email: e.target.value })} /></Field>
          {people.length > 1 && <button type="button" className="link-button" onClick={() => setPeople(people.filter((_, i) => i !== n))}>Retirer le signataire {n + 1}</button>}
        </div>)}
        {people.length < 20 && <button type="button" className="link-button" onClick={() => setPeople([...people, { name: "", email: "" }])}>Ajouter un signataire</button>}
        <div className="fields"><Field label="Message (facultatif)"><input name="message" maxLength={2000} /></Field><Field label="Délai pour signer (jours)"><input type="number" name="days" required min={1} max={365} defaultValue={data.days} /></Field></div>
        {people.length > 1 && <label className="check"><input type="checkbox" name="ordered" /> Signer dans cet ordre, l'un après l'autre</label>}
        <div className="actions"><button disabled={busy}>Envoyer pour signature</button><button type="button" className="secondary" onClick={() => setPeople(null)}>Annuler</button></div>
      </form>}
      <ul className="talk">
        {data.items.map((r) => (
          <li key={r.id}>
            <header><b>Version {r.version}</b> <span className={`status ${STATUS[r.status][1]}`}>{STATUS[r.status][0]}</span> <span>demandée par {r.requested_by} le {day(r.created_at)}{r.status === "open" && `, à signer avant le ${day(r.expires_at)}`}{r.signed_version && `, fichier signé en version ${r.signed_version}`}</span></header>
            {r.message && <p>{r.message}</p>}
            <div className="table-wrap"><table><thead><tr><th>Signataire</th><th>E-mail</th><th>Suivi</th><th /></tr></thead>
              <tbody>{r.signers.map((s) => <tr key={s.id}><td>{s.name}</td><td>{s.email}</td><td>{progress(s, r.status === "open")}</td>
                <td>{data.can_manage && r.status === "open" && s.status === "pending" && s.mail !== "waiting" && <button className="link-button" disabled={busy} aria-label={`Relancer ${s.name}`} onClick={() => act(() => api(`${path}/${r.id}/signers/${s.id}/reminder`, undefined, "POST"))}>Relancer</button>}</td></tr>)}</tbody></table></div>
            {data.can_manage && r.status === "open" && <button className="link-button" disabled={busy} onClick={() => act(() => api(`${path}/${r.id}/cancel`, undefined, "POST"))}>Annuler la demande de signature</button>}
          </li>
        ))}
      </ul>
      {!data.items.length && !people && <p className="muted">{!data.enabled ? "Votre entreprise n'autorise pas la signature électronique." : !data.mail ? "La signature passe par l'e-mail, dont l'envoi n'est pas activé sur la plateforme." : "Aucune demande de signature."}</p>}
    </section>
  );
}
