import { useState, type FormEvent } from "react";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { roleName, STATUSES } from "./labels";

export type Assignment = { role: string; entity_id: string | null };
type Member = { id: string; user_id: string; email: string; name: string | null; roles: Assignment[]; status: string };
type Role = { code: string; name: string };
type Entity = { id: string; name: string };
export type RoleChoices = { roles: Role[]; entities: Entity[] };
type TeamData = RoleChoices & { items: Member[]; license: { package_name: string; used_users: number; max_users: number } | null };

type Addon = { code: string; name: string; seats: number; user_ids: string[] };

const tone = (status: string) => ({ active: "good", invited: "info", suspended: "bad" })[status] ?? "neutral";
const NEW: Assignment = { role: "employee", entity_id: null };

export function describeRole(data: RoleChoices, a: Assignment) {
  const name = roleName(data.roles.find((r) => r.code === a.role) ?? { code: a.role });
  return a.entity_id ? `${name} (${data.entities.find((e) => e.id === a.entity_id)?.name})` : name;
}

export function RoleEditor({ data, value, onChange }: { data: RoleChoices; value: Assignment[]; onChange: (value: Assignment[]) => void }) {
  const set = (i: number, change: Partial<Assignment>) => onChange(value.map((a, j) => (i === j ? { ...a, ...change } : a)));
  return (
    <div className="role-editor">
      {value.map((a, i) => (
        <div className="role-row" key={i}>
          <select aria-label={`Rôle ${i + 1}`} value={a.role} onChange={(e) => set(i, { role: e.target.value })}>
            {data.roles.map((r) => <option key={r.code} value={r.code}>{roleName(r)}</option>)}
          </select>
          {data.entities.length > 1 && (
            <select aria-label={`Société du rôle ${i + 1}`} value={a.entity_id ?? ""} onChange={(e) => set(i, { entity_id: e.target.value || null })}>
              <option value="">Toutes les sociétés</option>
              {data.entities.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}
            </select>
          )}
          {value.length > 1 && <button type="button" className="link-button" aria-label={`Supprimer le rôle ${i + 1}`} onClick={() => onChange(value.filter((_, j) => j !== i))}>Supprimer</button>}
        </div>
      ))}
      <button type="button" className="link-button" onClick={() => onChange([...value, NEW])}>Ajouter un rôle</button>
    </div>
  );
}

export function Team({ tenantId, userId, canManage }: { tenantId: string; userId: string; canManage: boolean }) {
  const path = `/api/v1/tenants/${tenantId}/members`;
  const { data, error, reload } = useLoad<TeamData>(path);
  const licences = useLoad<{ items: Addon[] }>(`/api/v1/tenants/${tenantId}/licences`);
  const offered = licences.data?.items.filter((a) => a.seats > 0) ?? [];
  const [email, setEmail] = useState("");
  const [roles, setRoles] = useState([NEW]);
  const [editing, setEditing] = useState<Member | null>(null);
  const [notice, setNotice] = useState("");
  const { busy, error: actionError, run } = useAction();

  const act = (text: string, action: () => Promise<unknown>) => run(async () => { setNotice(""); await action(); setNotice(text); reload(); });
  const change = (m: Member, status: string) =>
    act("Accès mis à jour.", async () => { await api(`${path}/${m.id}`, { roles: m.roles, status }, "PUT"); setEditing(null); });
  const submit = (event: FormEvent) => {
    event.preventDefault();
    act(`${email} a été ajouté à l'équipe.`, async () => { await api(path, { email, roles }); setEmail(""); setRoles([NEW]); });
  };

  return (
    <>
      <h1>Équipe</h1>
      {data?.license && <p className="muted">Offre {data.license.package_name} : {data.license.used_users} utilisateur{data.license.used_users > 1 ? "s" : ""} sur {data.license.max_users}.</p>}
      {offered.map((a) => <p className="muted" key={a.code}>Licence « {a.name} » : {a.user_ids.length} attribuée{a.user_ids.length > 1 ? "s" : ""} sur {a.seats}.</p>)}
      <Alert>{error || licences.error || actionError}</Alert>
      {notice && <div className="success banner" role="status">{notice}</div>}
      {canManage && data && (
        <form className="panel" onSubmit={submit}>
          <h2>Inviter une personne</h2>
          <Field label="Email"><input type="email" required value={email} onChange={(e) => setEmail(e.target.value)} /></Field>
          <RoleEditor data={data} value={roles} onChange={setRoles} />
          <div className="actions"><button disabled={busy}>Inviter</button></div>
        </form>
      )}
      <section className="panel">
        <div className="table-wrap">
          <table>
            <thead><tr><th>Email</th><th>Rôles</th><th>Statut</th>{offered.map((a) => <th key={a.code} className="text">{a.name}</th>)}<th /></tr></thead>
            <tbody>
              {data?.items.map((m) => {
                const self = m.user_id === userId;
                const manageable = canManage && !self && !m.roles.some((r) => r.role === "platform_admin");
                const current = m.status === "invited" ? "active" : m.status; // the API keeps "invited" until the address is confirmed
                if (editing?.id === m.id) {
                  return (
                    <tr key={m.id}>
                      <td>{m.email}</td>
                      <td colSpan={2 + offered.length}><RoleEditor data={data} value={editing.roles} onChange={(value) => setEditing({ ...editing, roles: value })} /></td>
                      <td><span className="row-actions">
                        <button className="link-button" disabled={busy} onClick={() => change(editing, current)}>Enregistrer</button>
                        <button className="link-button" onClick={() => setEditing(null)}>Annuler</button>
                      </span></td>
                    </tr>
                  );
                }
                return (
                  <tr key={m.id}>
                    <td>{m.email}{self && " (vous)"}{m.name && <div className="muted">{m.name}</div>}</td>
                    <td>{m.roles.map((r) => describeRole(data, r)).join(", ")}</td>
                    <td><span className={`status ${tone(m.status)}`}>{STATUSES[m.status]}</span></td>
                    {offered.map((a) => <td key={a.code}><input type="checkbox" aria-label={`${a.name} pour ${m.email}`} disabled={!canManage || busy || (m.status !== "active" && m.status !== "invited")} checked={a.user_ids.includes(m.user_id)}
                      onChange={(e) => { const assigned = e.target.checked; act("Licence enregistrée.", async () => { await api(`/api/v1/tenants/${tenantId}/licences/${a.code}/${m.user_id}`, { assigned }, "PUT"); licences.reload(); }); }} /></td>)}
                    <td>{manageable && <span className="row-actions">
                      <button className="link-button" disabled={busy} aria-label={`Modifier les rôles de ${m.email}`} onClick={() => setEditing(m)}>Modifier</button>
                      {m.status === "active" && <button className="link-button" disabled={busy} onClick={() => change(m, "suspended")}>Suspendre</button>}
                      {(m.status === "suspended" || m.status === "revoked") && <button className="link-button" disabled={busy} onClick={() => change(m, "active")}>Réactiver</button>}
                      {m.status === "invited" && <button className="link-button" disabled={busy} onClick={() => act("Invitation renvoyée.", () => api(path, { email: m.email, roles: m.roles }))}>Renvoyer</button>}
                      {m.status !== "revoked" && <button className="link-button" disabled={busy} onClick={() => change(m, "revoked")}>Retirer</button>}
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
