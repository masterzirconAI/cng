import { useEffect, useState, type FormEvent } from "react";
import { AgentsAdmin } from "../agents/AgentsAdmin";
import { percent } from "../billing/types";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { SettingsForm } from "../lib/SettingsForm";
import { Usage } from "../lib/Usage";
import { api, message, type Tenant } from "../lib/api";
import { Packages, Seats } from "./Packages";

type TenantRow = Tenant & { created_at: string; package_code: string | null };
const STATUSES = { trial: "Essai", active: "Active", suspended: "Suspendue", closed: "Fermée" };
type Package = { id: string; code: string; name: string; max_users: number | null };

const emptyTenant = { legal_name: "", slug: "", package_code: "STARTER", country_code: "FR" };

const TABS = { companies: "Entreprises", packages: "Offres", settings: "Réglages", agents: "Agents IA", activity: "Activité" };

export function Platform() {
  const [tab, setTab] = useState<keyof typeof TABS>("companies");
  return (
    <>
      <nav className="tabs" aria-label="Administration">
        {(Object.keys(TABS) as (keyof typeof TABS)[]).map((t) => <button key={t} className={t === tab ? "active" : ""} aria-current={t === tab ? "page" : undefined} onClick={() => setTab(t)}>{TABS[t]}</button>)}
      </nav>
      {tab === "companies" && <Companies />}
      {tab === "packages" && <Packages />}
      {tab === "settings" && <><h1>Réglages</h1><p className="muted">Ce que CNG applique à toutes les entreprises.</p><SettingsForm path="/api/v1/settings" platform /><MailTest /><LostTelephone /></>}
      {tab === "agents" && <AgentsAdmin />}
      {tab === "activity" && <><h1>Activité</h1><Backups /><DocumentReading /><Usage path="/api/v1/api-usage" /></>}
    </>
  );
}

function MailTest() {
  const [sent, setSent] = useState("");
  const { busy, error, run } = useAction();
  return (
    <form className="panel" onSubmit={(e) => { e.preventDefault(); const to = String(new FormData(e.currentTarget).get("to")); run(async () => { setSent(""); await api("/api/v1/settings/mail-test", { to }); setSent(to); }); }}>
      <h2>Essayer l'envoi d'e-mails</h2>
      <Alert>{error}</Alert>
      {sent && <div className="success banner" role="status">Message envoyé à {sent}.</div>}
      <Field label="Adresse qui reçoit l'essai"><input type="email" name="to" required /></Field>
      <div className="actions"><button className="secondary" disabled={busy}>Envoyer un essai</button></div>
    </form>
  );
}

function LostTelephone() {
  const [done, setDone] = useState("");
  const { busy, error, run } = useAction();
  return (
    <form className="panel" onSubmit={(e) => { e.preventDefault(); const form = e.currentTarget, email = String(new FormData(form).get("email")); run(async () => { setDone(""); await api("/api/v1/accounts/two-factor-reset", { email }); form.reset(); setDone(email); }); }}>
      <h2>Téléphone perdu</h2>
      <p className="muted">Retire la double authentification d'un compte. Vérifiez d'abord, par un autre moyen que l'e-mail, que la demande vient bien de cette personne.</p>
      <Alert>{error}</Alert>
      {done && <div className="success banner" role="status">{done} peut se connecter avec son seul mot de passe.</div>}
      <Field label="E-mail du compte"><input type="email" name="email" required /></Field>
      <div className="actions"><button className="secondary" disabled={busy}>Retirer la double authentification</button></div>
    </form>
  );
}

function Companies() {
  const [seats, setSeats] = useState<TenantRow | null>(null);
  const [tenants, setTenants] = useState<TenantRow[]>([]);
  const [packages, setPackages] = useState<Package[]>([]);
  const [form, setForm] = useState(emptyTenant);
  const [invite, setInvite] = useState({ tenant: "", email: "" });
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");

  async function refresh() {
    const [t, p] = await Promise.all([api<{ items: TenantRow[] }>("/api/v1/tenants"), api<{ items: Package[] }>("/api/v1/packages")]);
    setTenants(t.items);
    setPackages(p.items);
  }

  async function run(action: () => Promise<string>) {
    setBusy(true);
    setError("");
    setNotice("");
    try {
      setNotice(await action());
    } catch (e) {
      setError(message(e));
    } finally {
      setBusy(false);
    }
  }

  useEffect(() => {
    refresh().catch((e) => setError(message(e)));
  }, []);

  function createTenant(event: FormEvent) {
    event.preventDefault();
    run(async () => {
      await api("/api/v1/tenants", form);
      setForm(emptyTenant);
      await refresh();
      return "Entreprise créée.";
    });
  }

  const update = (tenant: TenantRow, status: string, package_code: string) => run(async () => {
    await api(`/api/v1/tenants/${tenant.id}`, { status, package_code }, "PUT");
    await refresh();
    return `${tenant.legal_name} mise à jour.`;
  });

  function sendInvite(event: FormEvent) {
    event.preventDefault();
    run(async () => {
      await api(`/api/v1/tenants/${invite.tenant}/invite-admin`, { email: invite.email });
      setInvite({ ...invite, email: "" });
      return `Invitation envoyée à ${invite.email}.`;
    });
  }

  return (
    <>
      <h1>Entreprises</h1>
      <p className="muted">Création des entreprises clientes et invitation de leur administrateur.</p>
      {error && <div className="error banner" role="alert">{error}</div>}
      {notice && <div className="success banner" role="status">{notice}</div>}
      <div className="work-grid">
        <form className="panel" onSubmit={createTenant}>
          <h2>Créer une entreprise</h2>
          <label htmlFor="legal-name">Raison sociale</label>
          <input id="legal-name" required minLength={2} value={form.legal_name} onChange={(e) => setForm({ ...form, legal_name: e.target.value })} />
          <label htmlFor="slug">Identifiant (minuscules, chiffres et tirets)</label>
          <input id="slug" required pattern="[a-z0-9]+(-[a-z0-9]+)*" value={form.slug} onChange={(e) => setForm({ ...form, slug: e.target.value.toLowerCase() })} />
          <label htmlFor="package">Offre</label>
          <select id="package" value={form.package_code} onChange={(e) => setForm({ ...form, package_code: e.target.value })}>
            {packages.map((p) => <option key={p.code} value={p.code}>{p.name} ({p.max_users ? `${p.max_users} utilisateurs` : "illimité"})</option>)}
          </select>
          <button disabled={busy || !packages.length}>Créer l'entreprise</button>
        </form>
        <form className="panel" onSubmit={sendInvite}>
          <h2>Inviter l'administrateur</h2>
          <label htmlFor="invite-tenant">Entreprise</label>
          <select id="invite-tenant" required value={invite.tenant} onChange={(e) => setInvite({ ...invite, tenant: e.target.value })}>
            <option value="">Sélectionner…</option>
            {tenants.filter((t) => ["trial", "active"].includes(t.status)).map((t) => <option key={t.id} value={t.id}>{t.legal_name}</option>)}
          </select>
          <label htmlFor="invite-email">Email</label>
          <input id="invite-email" type="email" required value={invite.email} onChange={(e) => setInvite({ ...invite, email: e.target.value })} />
          <button disabled={busy}>Envoyer l'invitation</button>
        </form>
      </div>
      <section className="panel table-panel">
        <h2>Entreprises enregistrées</h2>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Entreprise</th><th>Identifiant</th><th>Pays</th><th>Offre</th><th>Statut</th><th>Création</th><th /></tr></thead>
            <tbody>
              {tenants.map((t) => (
                <tr key={t.id}>
                  <td>{t.legal_name}</td><td>{t.slug}</td><td>{t.country_code}</td>
                  <td><select aria-label={`Offre de ${t.legal_name}`} disabled={busy} value={t.package_code ?? ""} onChange={(e) => update(t, t.status, e.target.value)}>{!t.package_code && <option value="">Aucune</option>}{packages.map((p) => <option key={p.code} value={p.code}>{p.name}</option>)}</select></td>
                  <td><select aria-label={`Statut de ${t.legal_name}`} disabled={busy || !t.package_code} value={t.status} onChange={(e) => update(t, e.target.value, t.package_code!)}>{Object.entries(STATUSES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></td>
                  <td>{new Date(t.created_at).toLocaleDateString("fr-FR")}</td>
                  <td><button className="link-button" aria-label={`Licences de ${t.legal_name}`} onClick={() => setSeats(t)}>Licences</button></td>
                </tr>
              ))}
              {!tenants.length && <tr><td colSpan={7}>Aucune entreprise pour le moment.</td></tr>}
            </tbody>
          </table>
        </div>
      </section>
      {seats && <Seats key={seats.id} tenant={seats} onClose={() => setSeats(null)} />}
    </>
  );
}

type ReadingSettings = { is_enabled: boolean; languages: string; max_pages: number; page_timeout: number; max_attempts: number; review_threshold: number };
type Monitor = {
  settings: ReadingSettings; worker_active: boolean; queued: number; running: number; failed: number; done: number; to_review: number;
  oldest_queued_at: string | null; average_confidence: number | null; average_seconds: number | null;
};
const LIMITS: [keyof Omit<ReadingSettings, "is_enabled" | "languages" | "review_threshold">, string, number, number][] = [
  ["max_pages", "Pages lues par document", 1, 200], ["page_timeout", "Temps maximal par page (secondes)", 5, 600], ["max_attempts", "Nombre d'essais", 1, 10],
];

type Backup = { id: string; status: "requested" | "running" | "done" | "failed"; started_at: string; finished_at: string | null; name: string | null; database_bytes: number | null; files: number | null; files_added: number | null; error: string | null };
const BACKUP: Record<Backup["status"], [string, string]> = { requested: ["Demandée", "info"], running: ["En cours", "info"], done: ["Faite", "good"], failed: ["En échec", "bad"] };

function Backups() {
  const { data, error, reload } = useLoad<{ configured: boolean; items: Backup[] }>("/api/v1/backups");
  const { busy, error: actionError, run } = useAction();
  if (!data) return <Alert>{error}</Alert>;
  return (
    <section className="panel" aria-label="Sauvegardes">
      <div className="title-row"><h2>Sauvegardes</h2><div className="actions"><button className="secondary" onClick={reload}>Actualiser les sauvegardes</button>{data.configured && <button className="secondary" disabled={busy} onClick={() => run(async () => { await api("/api/v1/backups", undefined, "POST"); reload(); })}>Sauvegarder maintenant</button>}</div></div>
      <Alert>{actionError}</Alert>
      {!data.configured && <p className="muted">Le serveur n'a pas encore de dossier ou d'adresse de base pour les sauvegardes. Voir docs/en/operations.md.</p>}
      {data.items.length > 0 && <div className="table-wrap"><table>
        <thead><tr><th>Début</th><th>État</th><th className="num">Base</th><th className="num">Fichiers</th><th className="num">Dont nouveaux</th></tr></thead>
        <tbody>{data.items.map((b) => <tr key={b.id}><td>{new Date(b.started_at).toLocaleString("fr-FR", { dateStyle: "short", timeStyle: "short" })}</td>
          <td><span className={`status ${BACKUP[b.status][1]}`}>{BACKUP[b.status][0]}</span> {b.error}</td><td className="num">{b.database_bytes === null ? "" : `${(b.database_bytes / 1024 / 1024).toLocaleString("fr-FR", { maximumFractionDigits: 1 })} Mo`}</td><td className="num">{b.files}</td><td className="num">{b.files_added}</td></tr>)}</tbody>
      </table></div>}
    </section>
  );
}

function DocumentReading() {
  const { data, error, reload } = useLoad<Monitor>("/api/v1/document-reading");
  const [form, setForm] = useState<ReadingSettings | null>(null);
  const { busy, error: saveError, run } = useAction();
  if (!data) return <Alert>{error}</Alert>;
  const set = (change: Partial<ReadingSettings>) => form && setForm({ ...form, ...change });
  return (
    <section className="panel">
      <div className="title-row"><h2>Lecture automatique des documents <span className={`status ${data.settings.is_enabled && data.worker_active ? "good" : "bad"}`}>{!data.settings.is_enabled ? "Désactivée" : data.worker_active ? "Active" : "Programme de lecture arrêté"}</span></h2>
        <div className="actions"><button className="secondary" onClick={reload}>Actualiser</button>{!form && <button className="secondary" onClick={() => setForm(data.settings)}>Régler</button>}</div></div>
      <Alert>{error || saveError}</Alert>
      <dl className="facts">
        <div><dt>En attente</dt><dd>{data.queued + data.running}</dd></div><div><dt>Lus</dt><dd>{data.done}</dd></div><div><dt>À vérifier</dt><dd>{data.to_review}</dd></div><div><dt>En échec</dt><dd>{data.failed}</dd></div>
        <div><dt>Durée moyenne</dt><dd>{data.average_seconds === null ? "—" : `${data.average_seconds.toLocaleString("fr-FR")} s`}</dd></div><div><dt>Confiance moyenne</dt><dd>{data.average_confidence === null ? "—" : percent(Math.round(data.average_confidence * 100))}</dd></div>
        {data.oldest_queued_at && <div><dt>Plus ancien en attente</dt><dd>{new Date(data.oldest_queued_at).toLocaleString("fr-FR")}</dd></div>}
      </dl>
      {form && <form onSubmit={(e) => { e.preventDefault(); run(async () => { await api("/api/v1/document-reading", form, "PUT"); setForm(null); reload(); }); }}>
        <div className="fields">
          <Field label="Langues (codes Tesseract)"><input required pattern="[a-z_]{3,}(\+[a-z_]{3,})*" value={form.languages} onChange={(e) => set({ languages: e.target.value })} /></Field>
          {LIMITS.map(([key, label, min, max]) => <Field key={key} label={label}><input type="number" required min={min} max={max} value={form[key]} onChange={(e) => set({ [key]: Number(e.target.value) })} /></Field>)}
          <Field label="À vérifier sous (% de confiance)"><input type="number" required min={0} max={100} value={Math.round(form.review_threshold * 100)} onChange={(e) => set({ review_threshold: Number(e.target.value) / 100 })} /></Field>
        </div>
        <label className="check"><input type="checkbox" checked={form.is_enabled} onChange={(e) => set({ is_enabled: e.target.checked })} /> Lire automatiquement les documents ajoutés</label>
        <div className="actions"><button disabled={busy}>Enregistrer les réglages</button><button type="button" className="secondary" onClick={() => setForm(null)}>Annuler</button></div>
      </form>}
    </section>
  );
}
