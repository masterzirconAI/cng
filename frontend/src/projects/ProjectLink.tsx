import { api } from "../lib/api";
import { Alert, useAction, useLoad } from "../lib/ui";

/** The project a document belongs to, for its margin. Saved at once, even when the document itself can no longer change. */
export function ProjectLink({ base, kind, id, name }: { base: string; kind: "document" | "supplier_invoice" | "purchase_order" | "expense"; id: string; name: string }) {
  const path = `${base}/projects/links/${kind}/${id}`;
  const { data, error, reload } = useLoad<{ project_id: string | null; can_change: boolean; projects: { id: string; name: string }[] }>(path);
  const { busy, error: saveError, run } = useAction();
  if (error) return <Alert>{error}</Alert>;
  if (!data || (!data.project_id && !(data.can_change && data.projects.length))) return null;
  return (
    <div className="project-link">
      <label>Projet <select aria-label={`Projet de ${name}`} disabled={busy || !data.can_change} value={data.project_id ?? ""} onChange={(e) => run(async () => { await api(path, { project_id: e.target.value || null }, "PUT"); reload(); })}>
        <option value="">Aucun</option>{data.projects.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
      <Alert>{saveError}</Alert>
    </div>
  );
}
