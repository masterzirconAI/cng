import { useState, type FormEvent } from "react";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { day, type Document } from "./types";

type Text = { subject: string; body: string };
type Mails = {
  enabled: boolean; recipient: string; message: Text | null; held: boolean; reminder: (Text & { level: number; due_on: string; automatic: boolean }) | null;
  items: { id: string; level: number; recipient: string; subject: string; status: keyof typeof STATES; automatic: boolean; created_at: string; sent_at: string | null }[];
};
const STATES = { queued: ["En attente", "info"], sending: ["En cours", "info"], sent: ["Envoyé", "good"], failed: ["Échec", "bad"], cancelled: ["Annulé", "neutral"] } as const;
const LEVELS = ["Document", "Rappel 1", "Rappel 2", "Rappel 3"];
const moment = (value: string) => new Date(value).toLocaleString("fr-FR", { dateStyle: "short", timeStyle: "short" });

/** E-mails of one issued document: what was sent, and the next message. */
export function DocumentMails({ path, doc, canWrite }: { path: string; doc: Document; canWrite: boolean }) {
  const { data, error, reload } = useLoad<Mails>(`${path}/mails`);
  const [draft, setDraft] = useState<(Text & { level: number; recipient: string }) | null>(null);
  const { busy, error: actionError, run } = useAction();
  if (!data) return <Alert>{error}</Alert>;
  const overdue = doc.payment_status === "overdue";
  const send = (event: FormEvent) => { event.preventDefault(); run(async () => { await api(`${path}/mails`, draft); setDraft(null); reload(); }); };
  return (
    <section className="panel" aria-label="E-mails">
      <h2>E-mails au client</h2>
      <Alert>{error || actionError}</Alert>
      {data.items.length > 0 && <div className="table-wrap"><table>
        <thead><tr><th>Date</th><th>Envoi</th><th>Destinataire</th><th>Objet</th><th>Statut</th></tr></thead>
        <tbody>{data.items.map((m) => <tr key={m.id}><td>{moment(m.sent_at ?? m.created_at)}</td><td>{LEVELS[m.level]}{m.automatic && " (automatique)"}</td><td className="text">{m.recipient}</td><td className="text">{m.subject}</td><td><span className={`status ${STATES[m.status][1]}`}>{STATES[m.status][0]}</span></td></tr>)}</tbody>
      </table></div>}
      {!data.enabled && <p className="muted">CNG n'a pas encore activé l'envoi d'e-mails. Téléchargez le PDF pour l'envoyer vous-même.</p>}
      {data.held && <p className="muted">Les relances automatiques de cette facture sont suspendues.</p>}
      {!data.held && data.reminder?.automatic && <p className="muted">Prochaine relance automatique : le {day(data.reminder.due_on)}, si la facture n'est pas payée.</p>}
      {canWrite && !draft && <div className="actions">
        {data.enabled && data.message && <button onClick={() => setDraft({ ...data.message!, level: 0, recipient: data.recipient })}>Envoyer par e-mail</button>}
        {data.enabled && data.reminder && <button className="secondary" onClick={() => { const { subject, body, level } = data.reminder!; setDraft({ subject, body, level, recipient: data.recipient }); }}>Relancer</button>}
        {(overdue || data.held) && <button className="secondary" disabled={busy} onClick={() => run(async () => { await api(`${path}/reminders`, { held: !data.held }, "PUT"); reload(); })}>{data.held ? "Reprendre les relances" : "Suspendre les relances"}</button>}
      </div>}
      {draft && <form onSubmit={send}>
        <h2>{draft.level ? LEVELS[draft.level] : "Nouveau message"}</h2>
        <div className="fields">
          <Field label="Destinataire"><input type="email" required value={draft.recipient} onChange={(e) => setDraft({ ...draft, recipient: e.target.value })} /></Field>
          <Field label="Objet"><input required maxLength={200} value={draft.subject} onChange={(e) => setDraft({ ...draft, subject: e.target.value })} /></Field>
          <Field label="Message" wide><textarea required rows={9} maxLength={5000} value={draft.body} onChange={(e) => setDraft({ ...draft, body: e.target.value })} /></Field>
        </div>
        <p className="muted">Le PDF {doc.number} sera joint. Les réponses arriveront à l'e-mail indiqué dans vos paramètres de facturation.</p>
        <div className="actions"><button disabled={busy}>Envoyer</button><button type="button" className="secondary" onClick={() => setDraft(null)}>Annuler</button></div>
      </form>}
    </section>
  );
}

type Template = Text & { code: string; days: number | null; is_default: boolean };
const NAMES: Record<string, string> = { quote: "Envoi d'un devis", invoice: "Envoi d'une facture", credit_note: "Envoi d'un avoir", reminder_1: "Rappel 1", reminder_2: "Rappel 2", reminder_3: "Rappel 3" };

/** The texts of the company, and the delay of each reminder. */
export function MailTemplates({ base, canWrite }: { base: string; canWrite: boolean }) {
  const { data, error, reload } = useLoad<{ items: Template[] }>(`${base}/mail-templates`);
  return (
    <>
      <h1>E-mails aux clients</h1>
      <p className="muted">Ces mots sont remplacés à l'envoi : {"{numero}, {montant}, {reste}, {echeance}, {retard}, {client} et {societe}"}. Les relances automatiques s'activent dans Administration, Réglages.</p>
      <Alert>{error}</Alert>
      {data?.items.map((t) => <TemplateForm key={`${t.code}${t.is_default}`} base={base} template={t} canWrite={canWrite} onSaved={reload} />)}
    </>
  );
}

function TemplateForm({ base, template, canWrite, onSaved }: { base: string; template: Template; canWrite: boolean; onSaved: () => void }) {
  const [form, setForm] = useState({ subject: template.subject, body: template.body, days: String(template.days ?? "") });
  const [saved, setSaved] = useState(false);
  const { busy, error, run } = useAction();
  const path = `${base}/mail-templates/${template.code}`, reminder = template.code.startsWith("reminder");
  const set = (change: Partial<typeof form>) => { setSaved(false); setForm({ ...form, ...change }); };
  return (
    <form className="panel" aria-label={NAMES[template.code]} onSubmit={(e) => { e.preventDefault(); run(async () => { await api(path, { ...form, days: reminder && form.days ? Number(form.days) : null }, "PUT"); setSaved(true); onSaved(); }); }}>
      <h2>{NAMES[template.code]}</h2>
      <Alert>{error}</Alert>
      {saved && <div className="success banner" role="status">Texte enregistré.</div>}
      <fieldset disabled={!canWrite || busy}>
        <div className="fields">
          <Field label="Objet"><input required maxLength={200} value={form.subject} onChange={(e) => set({ subject: e.target.value })} /></Field>
          {reminder && <Field label="Jours après l'échéance (vide : non utilisé)"><input type="number" min={1} max={365} value={form.days} onChange={(e) => set({ days: e.target.value })} /></Field>}
          <Field label="Message" wide><textarea required rows={7} maxLength={5000} value={form.body} onChange={(e) => set({ body: e.target.value })} /></Field>
        </div>
        {canWrite && <div className="actions"><button>Enregistrer</button>{!template.is_default && <button type="button" className="secondary" onClick={() => run(async () => { await api(path, undefined, "DELETE"); onSaved(); })}>Revenir au texte de CNG</button>}</div>}
      </fieldset>
    </form>
  );
}
