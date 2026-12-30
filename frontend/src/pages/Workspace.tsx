import type { Membership, Role } from "../lib/api";

const roles: Record<Role, string> = {
  tenant_admin: "Administrateur", manager: "Responsable", employee: "Collaborateur", finance: "Finance", hr: "Ressources humaines",
};

export function Workspace({ membership }: { membership: Membership }) {
  const { tenant, role } = membership;
  return (
    <>
      <h1>{tenant.legal_name}</h1>
      <p className="muted">Les clients, devis et factures arriveront ici.</p>
      <div className="metrics">
        <article className="metric"><span>Votre rôle</span><strong>{roles[role]}</strong></article>
        <article className="metric"><span>Identifiant</span><strong>{tenant.slug}</strong></article>
        <article className="metric"><span>Pays</span><strong>{tenant.country_code}</strong></article>
      </div>
    </>
  );
}
