import { useState } from "react";
import { Customers } from "../billing/Customers";
import { Dashboard } from "../billing/Dashboard";
import { Documents } from "../billing/Documents";
import { Products } from "../billing/Products";
import { Settings } from "../billing/Settings";
import type { Membership } from "../lib/api";

const TABS = { dashboard: "Tableau de bord", invoices: "Factures", quotes: "Devis", customers: "Clients", products: "Produits", settings: "Paramètres" };
type Tab = keyof typeof TABS;

export function Workspace({ membership }: { membership: Membership }) {
  const [tab, setTab] = useState<Tab>("dashboard");
  const [visit, setVisit] = useState(0); // clicking a tab again returns to its list
  const { tenant, role } = membership;
  const base = `/v1/tenants/${tenant.id}/billing`;
  const canWrite = ["tenant_admin", "platform_admin", "accountant"].includes(role);

  if (!canWrite && role !== "manager") {
    return <><h1>{tenant.legal_name}</h1><p>Votre rôle ne donne pas accès à la facturation.</p></>;
  }
  return (
    <>
      <nav className="tabs" aria-label="Facturation">
        {(Object.keys(TABS) as Tab[]).map((t) => <button key={t} className={t === tab ? "active" : ""} aria-current={t === tab ? "page" : undefined} onClick={() => { setTab(t); setVisit(visit + 1); }}>{TABS[t]}</button>)}
      </nav>
      <div key={visit}>
        {tab === "dashboard" && <Dashboard base={base} />}
        {tab === "invoices" && <Documents base={base} kind="invoice" canWrite={canWrite} />}
        {tab === "quotes" && <Documents base={base} kind="quote" canWrite={canWrite} />}
        {tab === "customers" && <Customers base={base} canWrite={canWrite} />}
        {tab === "products" && <Products base={base} canWrite={canWrite} />}
        {tab === "settings" && <Settings base={base} canWrite={canWrite} companyName={tenant.legal_name} />}
      </div>
    </>
  );
}
