import { useState } from "react";
import { Customers } from "../billing/Customers";
import { Dashboard } from "../billing/Dashboard";
import { Documents } from "../billing/Documents";
import { Products } from "../billing/Products";
import { Settings } from "../billing/Settings";
import { AuditLog } from "../company/AuditLog";
import { Team } from "../company/Team";
import type { Membership } from "../lib/api";

const BILLING = { dashboard: "Tableau de bord", invoices: "Factures", quotes: "Devis", customers: "Clients", products: "Produits", settings: "Paramètres" };
const ADMIN = { team: "Équipe", audit: "Journal d'audit" };
type Tab = keyof typeof BILLING | keyof typeof ADMIN;

export function Workspace({ membership, userId }: { membership: Membership; userId: string }) {
  const { tenant, role, features } = membership;
  const licensed = features.includes("finance");
  const writer = ["tenant_admin", "platform_admin", "accountant"].includes(role);
  const tabs = { ...(writer || role === "manager" ? BILLING : {}), ...(role === "tenant_admin" ? ADMIN : {}) } as Partial<Record<Tab, string>>;
  const [tab, setTab] = useState<Tab>(licensed || role !== "tenant_admin" ? "dashboard" : "team");
  const [visit, setVisit] = useState(0); // clicking a tab again returns to its list
  const base = `/v1/tenants/${tenant.id}/billing`;
  const canWrite = writer && licensed;

  if (!Object.keys(tabs).length) {
    return <><h1>{tenant.legal_name}</h1><p>Aucun module n'est encore disponible pour votre rôle.</p></>;
  }
  return (
    <>
      <nav className="tabs" aria-label="Modules">
        {(Object.keys(tabs) as Tab[]).map((t) => <button key={t} className={t === tab ? "active" : ""} aria-current={t === tab ? "page" : undefined} onClick={() => { setTab(t); setVisit(visit + 1); }}>{tabs[t]}</button>)}
      </nav>
      {!licensed && tab in BILLING && <div className="notice banner">L'offre de votre entreprise ne comprend pas la facturation, ou son abonnement n'est plus actif. Vos documents restent consultables.</div>}
      <div key={visit}>
        {tab === "dashboard" && <Dashboard base={base} />}
        {tab === "invoices" && <Documents base={base} kind="invoice" canWrite={canWrite} />}
        {tab === "quotes" && <Documents base={base} kind="quote" canWrite={canWrite} />}
        {tab === "customers" && <Customers base={base} canWrite={canWrite} />}
        {tab === "products" && <Products base={base} canWrite={canWrite} />}
        {tab === "settings" && <Settings base={base} canWrite={canWrite} companyName={tenant.legal_name} />}
        {tab === "team" && <Team tenantId={tenant.id} userId={userId} />}
        {tab === "audit" && <AuditLog tenantId={tenant.id} />}
      </div>
    </>
  );
}
