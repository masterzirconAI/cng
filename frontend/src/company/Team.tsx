import { useState, type FormEvent } from "react";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";

type Member = { id: string; user_id: string; email: string; role: string; status: string };
type TeamData = { items: Member[]; roles: { code: string }[]; license: { package_name: string; used_users: number; max_users: number } | null };

export const ROLES: Record<string, string> = {
  platform_admin: "Administrateur de la plateforme", tenant_admin: "Administrateur", manager: "Responsable", accountant: "Comptable",
  hr_manager: "Ressources humaines", employee: "Salarié", tenant_user: "Utilisateur",
};
export const STATUSES: Record<string, string> = { invited: "Invitation envoyée", active: "Actif", suspended: "Suspendu", revoked: "Retiré" };
const tone = (status: string) => ({ active: "good", invited: "info", suspended: "bad" })[status] ?? "neutral";

export function Team({ tenantId, userId }: { tenantId: string; userId: string }) {
  const path = `/v1/tenants/${tenantId}/members`;
  const { data, error, reload } = useLoad<TeamData>(path);
  const [form, setForm] = useState({ email: "", role: "employee" });
  const [notice, setNotice] = useState("");
  const { busy, error: actionError, run } = useAction();

  const act = (text: string, action: () => Promise<unknown>) => run(async () => { setNotice(""); await action(); setNotice(text); reload(); });
  const change = (m: Member, role: string, status: string) =>
    act("Accès mis à jour.", () => api(`${path}/${m.id}`, { role, status }, "PUT"));
  const submit = (event: FormEvent) => {
    event.preventDefault();
    act(`${form.email} a été ajouté à l'équipe.`, async () => { await api(path, form); setForm({ ...form, email: "" }); });
  };
  const roles = data?.roles.map((r) => <option key={r.code} value={r.code}>{ROLES[r.code] ?? r.code}</option>);

  return (
    <>
      <h1>Équipe</h1>
      {data?.license && <p className="muted">Offre {data.license.package_name} : {data.license.used_users} utilisateur{data.license.used_users > 1 ? "s" : ""} sur {data.license.max_users}.</p>}
      <Alert>{error || actionError}</Alert>
      {notice && <div className="success banner" role="status">{notice}</div>}
      <form className="panel" onSubmit={submit}>
        <h2>Inviter une personne</h2>
        <div className="fields">
          <Field label="Email"><input type="email" required value={form.email} onChange={(e) => setForm({ ...form, email: e.target.value })} /></Field>
          <Field label="Rôle"><select value={form.role} onChange={(e) => setForm({ ...form, role: e.target.value })}>{roles}</select></Field>
        </div>
        <div className="actions"><button disabled={busy || !data}>Inviter</button></div>
      </form>
      <section className="panel">
        <div className="table-wrap">
          <table>
            <thead><tr><th>Email</th><th>Rôle</th><th>Statut</th><th /></tr></thead>
            <tbody>
              {data?.items.map((m) => {
                const self = m.user_id === userId;
                return (
                  <tr key={m.id}>
                    <td>{m.email}{self && " (vous)"}</td>
                    <td>{self || m.role === "platform_admin" ? ROLES[m.role] : <select aria-label={`Rôle de ${m.email}`} disabled={busy} value={m.role} onChange={(e) => change(m, e.target.value, m.status === "invited" ? "active" : m.status)}>{roles}</select>}</td>
                    <td><span className={`status ${tone(m.status)}`}>{STATUSES[m.status]}</span></td>
                    <td>{!self && <span className="row-actions">
                      {m.status === "active" && <button className="link-button" disabled={busy} onClick={() => change(m, m.role, "suspended")}>Suspendre</button>}
                      {(m.status === "suspended" || m.status === "revoked") && <button className="link-button" disabled={busy} onClick={() => change(m, m.role, "active")}>Réactiver</button>}
                      {m.status === "invited" && <button className="link-button" disabled={busy} onClick={() => act("Invitation renvoyée.", () => api(path, { email: m.email, role: m.role }))}>Renvoyer</button>}
                      {m.status !== "revoked" && <button className="link-button" disabled={busy} onClick={() => change(m, m.role, "revoked")}>Retirer</button>}
                    </span>}</td>
                  </tr>
                );
              })}
              {!data && <tr><td colSpan={4}>Chargement…</td></tr>}
            </tbody>
          </table>
        </div>
      </section>
    </>
  );
}
