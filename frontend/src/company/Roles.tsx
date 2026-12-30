import { useState, type FormEvent } from "react";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { MODULES, PERMISSIONS, roleName } from "./labels";

type Role = { id: string; code: string; name: string; custom: boolean; permissions: string[] };
type RolesData = { items: Role[]; permissions: { code: string; module: string; description: string }[] };
type Form = { id?: string; name: string; permissions: string[] };
const empty: Form = { name: "", permissions: [] };

export function Roles({ tenantId, canManage }: { tenantId: string; canManage: boolean }) {
  const path = `/api/v1/tenants/${tenantId}/roles`;
  const { data, error, reload } = useLoad<RolesData>(path);
  const [form, setForm] = useState<Form | null>(null);
  const { busy, error: actionError, run } = useAction();
  const modules = [...new Set(data?.permissions.map((p) => p.module))];

  const submit = (event: FormEvent) => {
    event.preventDefault();
    const { id, ...body } = form!;
    run(async () => { await api(id ? `${path}/${id}` : path, body, id ? "PUT" : "POST"); setForm(null); reload(); });
  };
  const toggle = (code: string, on: boolean) =>
    setForm({ ...form!, permissions: on ? [...form!.permissions, code] : form!.permissions.filter((p) => p !== code) });

  return (
    <>
      <div className="title-row"><h1>Rôles</h1>{canManage && !form && <button className="primary" disabled={!data} onClick={() => setForm(empty)}>Nouveau rôle</button>}</div>
      <Alert>{error || actionError}</Alert>
      {form && (
        <form className="panel" onSubmit={submit}>
          <h2>{form.id ? "Modifier le rôle" : "Nouveau rôle"}</h2>
          <Field label="Nom du rôle"><input required minLength={2} maxLength={60} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></Field>
          <div className="permissions">
            {modules.map((m) => (
              <fieldset key={m}>
                <legend>{MODULES[m] ?? m}</legend>
                {data!.permissions.filter((p) => p.module === m).map((p) => (
                  <label className="check" key={p.code}><input type="checkbox" checked={form.permissions.includes(p.code)} onChange={(e) => toggle(p.code, e.target.checked)} /> {PERMISSIONS[p.code] ?? p.description}</label>
                ))}
              </fieldset>
            ))}
          </div>
          <div className="actions"><button disabled={busy || !form.permissions.length}>Enregistrer</button><button type="button" className="secondary" onClick={() => setForm(null)}>Annuler</button></div>
        </form>
      )}
      <section className="panel">
        <div className="table-wrap">
          <table>
            <thead><tr><th>Rôle</th><th>Droits</th><th /></tr></thead>
            <tbody>
              {data?.items.map((r) => (
                <tr key={r.id}>
                  <td>{roleName(r)}{r.custom && <small className="muted"> (personnalisé)</small>}</td>
                  <td className="text">{r.permissions.map((p) => PERMISSIONS[p] ?? p).join(", ")}</td>
                  <td>{r.custom && canManage && <span className="row-actions">
                    <button className="link-button" onClick={() => setForm({ id: r.id, name: r.name, permissions: r.permissions })}>Modifier</button>
                    <button className="link-button" disabled={busy} onClick={() => run(async () => { await api(`${path}/${r.id}`, undefined, "DELETE"); reload(); })}>Supprimer</button>
                  </span>}</td>
                </tr>
              ))}
              {!data && <tr><td colSpan={3}>Chargement…</td></tr>}
            </tbody>
          </table>
        </div>
      </section>
    </>
  );
}
