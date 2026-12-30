import { useState, type FormEvent } from "react";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { Usage } from "../lib/Usage";
import { describeRole, RoleEditor, type Assignment, type RoleChoices } from "./Team";

type Key = { id: string; name: string; roles: Assignment[]; status: "active" | "expired" | "revoked"; created_by: string | null; expires_at: string; last_used_at: string | null; requests: number };
type KeysData = RoleChoices & { items: Key[] };
type Form = { name: string; roles: Assignment[]; days: number };

const STATUS = { active: ["Active", "good"], expired: ["Expirée", "neutral"], revoked: ["Révoquée", "bad"] };
const NEW: Form = { name: "", roles: [{ role: "accountant", entity_id: null }], days: 90 };

export function ApiKeys({ tenantId, canManage, canAudit }: { tenantId: string; canManage: boolean; canAudit: boolean }) {
  const root = `/api/v1/tenants/${tenantId}`, path = `${root}/api-keys`;
  const { data, error, reload } = useLoad<KeysData>(canManage ? path : "");
  const [form, setForm] = useState<Form | null>(null);
  const [created, setCreated] = useState("");
  const [copied, setCopied] = useState(false);
  const [revoking, setRevoking] = useState("");
  const { busy, error: actionError, run } = useAction();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    const { name, roles, days } = form!;
    run(async () => {
      const { key } = await api<{ key: string }>(path, { name, roles, expires_at: new Date(Date.now() + days * 86_400_000).toISOString() });
      setCreated(key); setCopied(false); setForm(null); reload();
    });
  };
  return (
    <>
      <div className="title-row"><h1>API</h1>{canManage && !form && <button className="primary" disabled={!data} onClick={() => { setCreated(""); setForm(NEW); }}>Nouvelle clé</button>}</div>
      <p className="muted">Une clé permet à un autre logiciel d'utiliser CNG sans compte personnel. <a href="/about-api" target="_blank" rel="noreferrer">Voir la documentation de l'API</a></p>
      <Alert>{error || actionError}</Alert>
      {created && <section className="panel" role="status">
        <h2>Copiez la clé maintenant</h2>
        <p>Elle ne sera plus jamais affichée. Gardez-la dans un endroit sûr, comme un mot de passe.</p>
        <pre tabIndex={0} aria-label="Nouvelle clé">{created}</pre>
        <div className="actions"><button className="primary" onClick={() => run(async () => { await navigator.clipboard.writeText(created); setCopied(true); })}>{copied ? "Copiée" : "Copier"}</button><button className="secondary" onClick={() => setCreated("")}>J'ai gardé la clé</button></div>
      </section>}
      {form && data && <form className="panel" onSubmit={submit}>
        <h2>Nouvelle clé</h2>
        <div className="fields">
          <Field label="Nom (logiciel qui l'utilisera)"><input required minLength={2} maxLength={60} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></Field>
          <Field label="Durée"><select value={form.days} onChange={(e) => setForm({ ...form, days: Number(e.target.value) })}><option value={30}>30 jours</option><option value={90}>90 jours</option><option value={180}>6 mois</option><option value={365}>1 an</option></select></Field>
        </div>
        <RoleEditor data={data} value={form.roles} onChange={(roles) => setForm({ ...form, roles })} />
        <p className="muted">Donnez le rôle le plus limité possible. Une clé ne peut jamais gérer les membres, les rôles ou d'autres clés.</p>
        <div className="actions"><button disabled={busy}>Créer la clé</button><button type="button" className="secondary" onClick={() => setForm(null)}>Annuler</button></div>
      </form>}
      {canManage && <section className="panel">
        <h2>Clés</h2>
        <div className="table-wrap"><table>
          <thead><tr><th>Nom</th><th>Rôles</th><th>Statut</th><th>Expire le</th><th>Dernière connexion</th><th className="num">Requêtes (30 j)</th><th>Créée par</th><th /></tr></thead>
          <tbody>
            {data?.items.map((k) => <tr key={k.id}>
              <td>{k.name}</td><td>{k.roles.map((r) => describeRole(data, r)).join(", ")}</td><td><span className={`status ${STATUS[k.status][1]}`}>{STATUS[k.status][0]}</span></td>
              <td>{new Date(k.expires_at).toLocaleDateString("fr-FR")}</td><td>{k.last_used_at ? new Date(k.last_used_at).toLocaleString("fr-FR", { dateStyle: "short", timeStyle: "short" }) : "Jamais"}</td>
              <td className="num">{k.requests.toLocaleString("fr-FR")}</td><td>{k.created_by ?? "—"}</td>
              <td>{k.status === "active" && (revoking === k.id
                ? <span className="row-actions"><button className="link-button" disabled={busy} onClick={() => run(async () => { await api(`${path}/${k.id}`, undefined, "DELETE"); setRevoking(""); reload(); })}>Confirmer</button><button className="link-button" onClick={() => setRevoking("")}>Annuler</button></span>
                : <button className="link-button" aria-label={`Révoquer la clé ${k.name}`} onClick={() => setRevoking(k.id)}>Révoquer</button>)}</td>
            </tr>)}
            {!data?.items.length && <tr><td colSpan={8}>{data ? "Aucune clé." : "Chargement…"}</td></tr>}
          </tbody>
        </table></div>
      </section>}
      {canAudit && <Usage path={`${root}/api-usage`} />}
    </>
  );
}
