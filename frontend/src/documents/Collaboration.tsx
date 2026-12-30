import { useState } from "react";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";

type Access = "read" | "edit";
type Data = {
  licensed: boolean; can_share: boolean; mail: boolean;
  comments: { id: string; version: number; author: string | null; own: boolean; body: string; created_at: string }[];
  approvals: { id: string; version: number; requested_by: string | null; approver: string; message: string; due_on: string | null; status: string; comment: string; can_decide: boolean; can_cancel: boolean }[];
  readers: { user_id: string; email: string; can_edit: boolean }[];
  people: { user_id: string; email: string; licensed: boolean; can_read: boolean }[];
  guests: { id: string; email: string; version: number; can_download: boolean; has_code: boolean; expires_at: string; openings: number; last_opened_at: string | null; status: string }[];
  guest_rules: { enabled: boolean; max_days: number; code_required: boolean; download: boolean };
};
type Created = { token: string; code: string | null; emailed: boolean; email: string };

const DECISIONS: Record<string, [string, string]> = { pending: ["En attente", "info"], approved: ["Validé", "good"], rejected: ["Refusé", "bad"], cancelled: ["Annulée", "neutral"] };
const GUESTS: Record<string, [string, string]> = { active: ["Actif", "good"], expired: ["Expiré", "neutral"], revoked: ["Retiré", "neutral"], locked: ["Bloqué", "bad"] };
const time = (value: string) => new Date(value).toLocaleString("fr-FR", { dateStyle: "short", timeStyle: "short" });
const day = (value: string) => new Date(value).toLocaleDateString("fr-FR");
const Tag = ({ of: [label, tone] }: { of: [string, string] }) => <span className={`status ${tone}`}>{label}</span>;

/** Approvals, comments and sharing of one document. */
export function Collaboration({ path, archived }: { path: string; archived: boolean }) {
  const { data, error, reload } = useLoad<Data>(`${path}/collaboration`);
  const { busy, error: actionError, run } = useAction();
  if (!data) return <Alert>{error}</Alert>;
  const act = (action: () => Promise<unknown>) => run(async () => { await action(); reload(); });
  const props = { path, data, busy, act, archived };
  return (
    <>
      <Alert>{actionError}</Alert>
      <Approvals {...props} />
      <Comments {...props} />
      {data.can_share && <Colleagues {...props} />}
      {data.can_share && <Guests {...props} />}
    </>
  );
}
type Props = { path: string; data: Data; busy: boolean; archived: boolean; act: (action: () => Promise<unknown>) => void };

function Approvals({ path, data, busy, archived, act }: Props) {
  const [chosen, setChosen] = useState<string[] | null>(null);
  const [answers, setAnswers] = useState<Record<string, string>>({});
  // Someone who cannot open the document can only be asked by those who may share it.
  const able = data.people.filter((p) => p.licensed && (p.can_read || data.can_share));
  return (
    <section className="panel" aria-label="Validation">
      <div className="title-row"><h2>Validation</h2>{data.licensed && !archived && !chosen && <button className="secondary" onClick={() => setChosen([])}>Demander une validation</button>}</div>
      {chosen && <form onSubmit={(e) => { e.preventDefault(); const f = new FormData(e.currentTarget); act(async () => { await api(`${path}/approvals`, { approver_ids: chosen, message: f.get("message"), due_on: f.get("due_on") || null }); setChosen(null); }); }}>
        <fieldset className="choices"><legend>Qui doit valider ?</legend>
          {able.map((p) => <label className="check" key={p.user_id}><input type="checkbox" checked={chosen.includes(p.user_id)} onChange={(e) => setChosen(e.target.checked ? [...chosen, p.user_id] : chosen.filter((id) => id !== p.user_id))} /> {p.email}</label>)}
          {!able.length && <p className="muted">Aucun collègue n'a la licence pour valider. Votre administrateur l'attribue dans Équipe.</p>}
        </fieldset>
        <div className="fields"><Field label="Message (facultatif)"><input name="message" maxLength={2000} /></Field><Field label="Réponse avant le (facultatif)"><input type="date" name="due_on" /></Field></div>
        <div className="actions"><button disabled={busy || !chosen.length}>Envoyer la demande</button><button type="button" className="secondary" onClick={() => setChosen(null)}>Annuler</button></div>
      </form>}
      <ul className="talk">
        {data.approvals.map((a) => (
          <li key={a.id}>
            <header><b>{a.approver}</b> <Tag of={DECISIONS[a.status]} /> <span>version {a.version}, demandé par {a.requested_by ?? "un compte supprimé"}{a.due_on && `, avant le ${day(a.due_on)}`}</span></header>
            {a.message && <p>{a.message}</p>}{a.comment && <p>Réponse : {a.comment}</p>}
            {a.can_decide && <><Field label="Commentaire (obligatoire pour refuser)"><textarea rows={2} maxLength={2000} value={answers[a.id] ?? ""} onChange={(e) => setAnswers({ ...answers, [a.id]: e.target.value })} /></Field>
              <div className="actions">
                <button disabled={busy} onClick={() => act(() => api(`${path}/approvals/${a.id}/decision`, { approved: true, comment: answers[a.id] ?? "" }))}>Valider le document</button>
                <button className="secondary" disabled={busy || !answers[a.id]?.trim()} onClick={() => act(() => api(`${path}/approvals/${a.id}/decision`, { approved: false, comment: answers[a.id] }))}>Refuser</button>
              </div></>}
            {a.can_cancel && <button className="link-button" disabled={busy} onClick={() => act(() => api(`${path}/approvals/${a.id}/cancel`, undefined, "POST"))}>Annuler la demande</button>}
          </li>
        ))}
      </ul>
      {!data.approvals.length && !chosen && <p className="muted">Aucune demande de validation.</p>}
    </section>
  );
}

function Comments({ path, data, busy, archived, act }: Props) {
  const [body, setBody] = useState("");
  return (
    <section className="panel" aria-label="Commentaires">
      <h2>Commentaires</h2>
      <ul className="talk">
        {data.comments.map((c) => <li key={c.id}><header><b>{c.author ?? "Compte supprimé"}</b> <span>{time(c.created_at)}, version {c.version}</span>{c.own && <button className="link-button" disabled={busy} aria-label="Supprimer mon commentaire" onClick={() => act(() => api(`${path}/comments/${c.id}`, undefined, "DELETE"))}>Supprimer</button>}</header><p>{c.body}</p></li>)}
      </ul>
      {data.licensed
        ? !archived && <form onSubmit={(e) => { e.preventDefault(); act(async () => { await api(`${path}/comments`, { body }); setBody(""); }); }}>
            <Field label="Votre commentaire"><textarea rows={3} required maxLength={2000} value={body} onChange={(e) => setBody(e.target.value)} /></Field>
            <div className="actions"><button disabled={busy || !body.trim()}>Commenter</button></div>
          </form>
        : <p className="muted">Pour commenter ou valider un document, il faut la licence « Validation et commentaires de documents ». Votre administrateur l'attribue dans Équipe.</p>}
    </section>
  );
}

function Colleagues({ path, data, busy, archived, act }: Props) {
  const [person, setPerson] = useState("");
  const [access, setAccess] = useState<Access>("read");
  const others = data.people.filter((p) => !data.readers.some((r) => r.user_id === p.user_id));
  const save = (user: string, value: Access | null) => act(async () => { await api(`${path}/readers/${user}`, { access: value }, "PUT"); setPerson(""); });
  return (
    <section className="panel" aria-label="Partage avec un collègue">
      <h2>Partage avec un collègue</h2>
      <p className="muted">La personne reçoit une notification avec le lien du document.</p>
      {data.readers.length > 0 && <div className="table-wrap"><table>
        <thead><tr><th>Collègue</th><th>Accès</th><th /></tr></thead>
        <tbody>{data.readers.map((r) => <tr key={r.user_id}><td>{r.email}</td>
          <td><select aria-label={`Accès de ${r.email}`} disabled={busy} value={r.can_edit ? "edit" : "read"} onChange={(e) => save(r.user_id, e.target.value as Access)}><option value="read">Consultation</option><option value="edit">Modification</option></select></td>
          <td><button className="link-button" disabled={busy} aria-label={`Retirer ${r.email}`} onClick={() => save(r.user_id, null)}>Retirer</button></td></tr>)}</tbody>
      </table></div>}
      {!archived && others.length > 0 && <form onSubmit={(e) => { e.preventDefault(); save(person, access); }}>
        <div className="fields">
          <Field label="Collègue"><select required value={person} onChange={(e) => setPerson(e.target.value)}><option value="">Sélectionner…</option>{others.map((p) => <option key={p.user_id} value={p.user_id}>{p.email}</option>)}</select></Field>
          <Field label="Accès"><select value={access} onChange={(e) => setAccess(e.target.value as Access)}><option value="read">Consultation</option><option value="edit">Modification (ajouter une version)</option></select></Field>
        </div>
        <div className="actions"><button disabled={busy}>Partager</button></div>
      </form>}
    </section>
  );
}

function Guests({ path, data, busy, archived, act }: Props) {
  const rules = data.guest_rules;
  const [created, setCreated] = useState<Created | null>(null);
  const [copied, setCopied] = useState(false);
  const address = created && `${window.location.origin}/shared#${created.token}`;
  return (
    <section className="panel" aria-label="Partage avec un invité">
      <h2>Partage avec un invité</h2>
      <p className="muted">Un invité lit la version actuelle par un lien personnel, sans compte. Il ne peut ni la modifier ni la commenter.</p>
      {created && <div className="notice banner" role="status">
        <p>{created.emailed ? `Le lien a été envoyé à ${created.email}.` : data.mail ? "L'e-mail n'est pas parti. Copiez le lien et envoyez-le vous-même." : "Copiez ce lien et envoyez-le vous-même : l'envoi d'e-mails n'est pas activé."} Il ne sera plus affiché.</p>
        <p><code>{address}</code></p>
        {created.code && <p>Code à donner par un autre moyen : <b>{created.code}</b></p>}
        <button className="secondary" onClick={() => navigator.clipboard.writeText(address!).then(() => setCopied(true), () => {})}>{copied ? "Lien copié" : "Copier le lien"}</button>
      </div>}
      {data.guests.length > 0 && <div className="table-wrap"><table>
        <thead><tr><th>Invité</th><th>Version</th><th>Jusqu'au</th><th className="num">Ouvertures</th><th>Statut</th><th /></tr></thead>
        <tbody>{data.guests.map((g) => <tr key={g.id}><td>{g.email}</td><td>{g.version}{g.can_download && ", téléchargement"}{g.has_code && ", code"}</td><td>{day(g.expires_at)}</td>
          <td className="num" title={g.last_opened_at ? `Dernière : ${time(g.last_opened_at)}` : undefined}>{g.openings}</td><td><Tag of={GUESTS[g.status]} /></td>
          <td>{g.status !== "revoked" && g.status !== "expired" && <button className="link-button" disabled={busy} aria-label={`Retirer le lien de ${g.email}`} onClick={() => act(() => api(`${path}/guests/${g.id}`, undefined, "DELETE"))}>Retirer</button>}</td></tr>)}</tbody>
      </table></div>}
      {!archived && (rules.enabled ? <form onSubmit={(e) => {
        e.preventDefault();
        const form = e.currentTarget, f = new FormData(form), email = String(f.get("email"));
        act(async () => {
          setCreated(null); setCopied(false);
          const made = await api<Created>(`${path}/guests`, { email, days: Number(f.get("days")), can_download: f.has("download"), with_code: rules.code_required || f.has("code") });
          setCreated({ ...made, email });
          form.reset();
        });
      }}>
        <div className="fields">
          <Field label="E-mail de l'invité"><input type="email" name="email" required /></Field>
          <Field label={`Durée du lien (jours, ${rules.max_days} au maximum)`}><input type="number" name="days" required min={1} max={rules.max_days} defaultValue={Math.min(7, rules.max_days)} /></Field>
        </div>
        {rules.download && <label className="check"><input type="checkbox" name="download" /> Autoriser le téléchargement</label>}
        {rules.code_required ? <p className="muted">Votre entreprise exige un code en plus du lien.</p> : <label className="check"><input type="checkbox" name="code" /> Ajouter un code à donner par un autre moyen</label>}
        <div className="actions"><button disabled={busy}>{data.mail ? "Envoyer le lien" : "Créer le lien"}</button></div>
      </form> : <p className="muted">Ce document ne peut pas être partagé avec un invité. Votre administrateur peut changer cette règle dans Réglages.</p>)}
    </section>
  );
}
