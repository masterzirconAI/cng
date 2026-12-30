import { useState } from "react";
import { Customers } from "../billing/Customers";
import { Dashboard } from "../billing/Dashboard";
import { Documents } from "../billing/Documents";
import { Products } from "../billing/Products";
import { Settings } from "../billing/Settings";
import { AuditLog } from "../company/AuditLog";
import { Entities } from "../company/Entities";
import { Roles } from "../company/Roles";
import { Team } from "../company/Team";
import { Files } from "../documents/Files";
import type { Access, Membership } from "../lib/api";

const BILLING = { dashboard: "Tableau de bord", invoices: "Factures", quotes: "Devis", customers: "Clients", products: "Produits", settings: "Paramètres" };
const OTHER = { documents: "Documents" };
const ADMIN = { team: "Équipe", roles: "Rôles", entities: "Sociétés", audit: "Journal d'audit" };
const ADMIN_RIGHTS: Record<keyof typeof ADMIN, string> = { team: "users.read", roles: "users.read", entities: "entities.manage", audit: "audit.read" };
// Each module's documents follow the rights of that module. The API gives the exact list.
const FILE_RIGHTS = ["documents.read", "documents.manage", "hr.contract.read", "payroll.read", "finance.read", "procurement.read", "workflow.read", "crm.manage", "inventory.manage", "projects.manage"];
const PER_ENTITY: string[] = ["dashboard", "invoices", "quotes", "settings"];
type Tab = keyof typeof BILLING | keyof typeof OTHER | keyof typeof ADMIN;

export function Workspace({ membership, access, userId, onAccessChange }: { membership: Membership; access: Access; userId: string; onAccessChange: () => void }) {
  const { tenant, features } = membership;
  const licensed = features.includes("finance");
  const readable = access.entities.filter((e) => e.permissions.includes("finance.read"));
  const writable = licensed ? readable.filter((e) => e.permissions.includes("finance.manage")) : [];
  const admin = Object.fromEntries(Object.entries(ADMIN).filter(([t]) => access.permissions.includes(ADMIN_RIGHTS[t as keyof typeof ADMIN])));
  const files = access.entities.some((e) => e.permissions.some((p) => FILE_RIGHTS.includes(p)));
  const tabs = { ...(readable.length ? BILLING : {}), ...(files ? OTHER : {}), ...admin } as Partial<Record<Tab, string>>;
  const [tab, setTab] = useState<Tab>((readable.length && (licensed || !Object.keys(admin).length) ? "dashboard" : Object.keys({ ...(files ? OTHER : {}), ...admin })[0] ?? "dashboard") as Tab);
  const [visit, setVisit] = useState(0); // clicking a tab again returns to its list
  const [entity, setEntity] = useState(""); // empty: all of them
  const base = `/api/v1/tenants/${tenant.id}/billing`;
  const canWrite = writable.length > 0;
  const chosen = readable.find((e) => e.id === entity) ?? readable[0];
  const documents = { base, entity, entities: readable, writable };

  if (!Object.keys(tabs).length) {
    return <><h1>{tenant.legal_name}</h1><p>Aucun module n'est encore disponible pour votre rôle.</p></>;
  }
  return (
    <>
      <nav className="tabs" aria-label="Modules">
        {(Object.keys(tabs) as Tab[]).map((t) => <button key={t} className={t === tab ? "active" : ""} aria-current={t === tab ? "page" : undefined} onClick={() => { setTab(t); setVisit(visit + 1); }}>{tabs[t]}</button>)}
      </nav>
      {!licensed && tab in BILLING && <div className="notice banner">L'offre de votre entreprise ne comprend pas la facturation, ou son abonnement n'est plus actif. Vos documents restent consultables.</div>}
      {readable.length > 1 && PER_ENTITY.includes(tab) && (
        <label className="entity-picker">Société{" "}
          <select value={tab === "settings" ? chosen.id : entity} onChange={(e) => { setEntity(e.target.value); setVisit(visit + 1); }}>
            {tab !== "settings" && <option value="">Toutes</option>}
            {readable.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}
          </select>
        </label>
      )}
      <div key={visit}>
        {tab === "dashboard" && <Dashboard base={base} entity={entity} />}
        {tab === "invoices" && <Documents {...documents} kind="invoice" />}
        {tab === "quotes" && <Documents {...documents} kind="quote" />}
        {tab === "customers" && <Customers base={base} canWrite={canWrite} />}
        {tab === "products" && <Products base={base} canWrite={canWrite} />}
        {tab === "settings" && <Settings base={base} canWrite={writable.includes(chosen)} entity={chosen} />}
        {tab === "documents" && <Files tenantId={tenant.id} entities={access.entities} licensed={features.includes("documents")} />}
        {tab === "team" && <Team tenantId={tenant.id} userId={userId} canManage={access.permissions.includes("users.manage")} />}
        {tab === "roles" && <Roles tenantId={tenant.id} canManage={access.permissions.includes("roles.manage")} />}
        {tab === "entities" && <Entities tenantId={tenant.id} onChange={onAccessChange} />}
        {tab === "audit" && <AuditLog tenantId={tenant.id} />}
      </div>
    </>
  );
}
