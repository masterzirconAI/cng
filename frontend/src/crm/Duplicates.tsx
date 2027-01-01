import { useLoad } from "../lib/ui";

type Duplicate = { kind: "customer" | "lead"; id: string; name: string; detail: string; archived: boolean; why: string[] };

/** Customers and leads that look like the one being written. A warning only: two companies may share a name. */
export function Duplicates({ base, name, email, phone, siren = "", except }: { base: string; name: string; email: string; phone: string; siren?: string; except?: string }) {
  const asked = name.trim().length > 2 || email.includes("@") || phone.length > 8 || siren.length > 8;
  const { data } = useLoad<{ items: Duplicate[] }>(asked ? `${base}/crm/duplicates` : "", { name, email, phone, siren, except_id: except ?? null });
  if (!asked || !data?.items.length) return null;
  return (
    <div className="notice banner" role="status"><b>Cette fiche existe peut-être déjà.</b>
      <ul className="entries">{data.items.map((d) => <li key={d.id}>{d.kind === "customer" ? "Client" : "Prospect"} <b>{d.name}</b>{d.detail && `, ${d.detail}`}{d.archived && " (archivé)"} : {d.why.join(", ")}</li>)}</ul></div>
  );
}
