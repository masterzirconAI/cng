import { useState } from "react";
import { Accounting } from "../accounting/Accounting";
import { Customers } from "../billing/Customers";
import { Dashboard } from "../billing/Dashboard";
import { Documents } from "../billing/Documents";
import { MailTemplates } from "../billing/Mails";
import { Products } from "../billing/Products";
import { Settings } from "../billing/Settings";
import { ApiKeys } from "../company/ApiKeys";
import { AuditLog } from "../company/AuditLog";
import { Entities } from "../company/Entities";
import { Notifications, useInbox } from "../company/Notifications";
import { Roles } from "../company/Roles";
import { Team } from "../company/Team";
import { Activities } from "../crm/Activities";
import { CustomerCards } from "../crm/CustomerCards";
import { Leads } from "../crm/Leads";
import { Opportunities } from "../crm/Opportunities";
import { Files } from "../documents/Files";
import { Contracts } from "../people/Contracts";
import { Employees } from "../people/Employees";
import { Expenses } from "../people/Expenses";
import { Leave } from "../people/Leave";
import { Time } from "../people/Time";
import { Payroll } from "../people/Payroll";
import { Projects } from "../projects/Projects";
import { Orders } from "../purchasing/Orders";
import { SupplierInvoices } from "../purchasing/SupplierInvoices";
import { Approvals } from "../approvals/Approvals";
import { Circuits } from "../approvals/Circuits";
import { Agents } from "../agents/Agents";
import { Suppliers } from "../purchasing/Suppliers";
import { Reports } from "../reports/Reports";
import { Builder } from "../smart/Builder";
import { Help } from "../help/Help";
import { Forms } from "../smart/Forms";
import { Stock } from "../stock/Stock";
import { Imports } from "../company/Imports";
import { ExportData } from "../company/ExportData";
import type { Place } from "../lib/link";
import { Frame, type Console } from "../shell/Frame";
import { Home } from "../shell/Home";
import { HELP, HOME, INBOX, menuOf } from "../shell/navigation";
import { SettingsForm } from "../lib/SettingsForm";
import type { Access, Membership } from "../lib/api";

const PER_ENTITY = ["dashboard", "invoices", "quotes", "settings"];
const BILLING = [...PER_ENTITY, "customers", "products", "accounting", "mails"];

type Props = { console: Console; place: Place; visit: number; membership: Membership; access: Access; userId: string; onAccessChange: () => void };

export function Workspace({ console, place, visit, membership, access, userId, onAccessChange }: Props) {
  const { tenant, features } = membership;
  const licensed = features.includes("finance");
  const readable = access.entities.filter((e) => e.permissions.includes("finance.read"));
  const writable = licensed ? readable.filter((e) => e.permissions.includes("finance.manage")) : [];
  const hasRight = (right: string) => access.entities.some((e) => e.permissions.includes(right));
  const buys = access.entities.filter((e) => e.permissions.includes("procurement.read"));
  const buyers = features.includes("procurement") ? buys.filter((e) => e.permissions.includes("procurement.manage")) : [];
  const sells = access.entities.filter((e) => e.permissions.includes("crm.read"));
  const sellers = features.includes("crm") ? sells.filter((e) => e.permissions.includes("crm.manage")) : [];
  const leads = features.includes("projects") ? access.entities.filter((e) => e.permissions.includes("projects.manage")) : [];
  const sections = menuOf(membership, access);
  // A page this member cannot open, in an old link for example, leads to the home page.
  const tab = place.tab === INBOX || place.tab === HELP || sections.some((s) => s.pages.some((p) => p.id === place.tab)) ? place.tab : HOME;
  const target = tab === place.tab ? place.open : null; // a document to open at once
  const { inbox, reload: reloadInbox } = useInbox(`/api/v1/tenants/${tenant.id}`);
  const [entity, setEntity] = useState(""); // empty: all of them
  const open = (t: string, id: string | null = null) => { if (t === INBOX) reloadInbox(); console.go(tenant.id, t, id); };
  const root = `/api/v1/tenants/${tenant.id}`, base = `${root}/billing`;
  const canWrite = writable.length > 0;
  const chosen = readable.find((e) => e.id === entity) ?? readable[0];
  const documents = { base, entity, entities: readable, writable, projects: features.includes("projects") };

  const load = (kind: string) => (sections.some((s) => s.pages.some((p) => p.id === "imports")) ? () => open("imports", kind) : undefined);

  return (
    <Frame console={{ ...console, go: (space, t, id) => (space === tenant.id && t ? open(t, id) : console.go(space, t, id)) }} sections={sections} page={tab} unread={inbox?.unread} company={root}>
      {!sections.length && <div className="notice banner">Aucun module n'est encore disponible pour votre rôle.</div>}
      {!licensed && BILLING.includes(tab) && <div className="notice banner">L'offre de votre entreprise ne comprend pas la facturation, ou son abonnement n'est plus actif. Vos documents restent consultables.</div>}
      {readable.length > 1 && PER_ENTITY.includes(tab) && (
        <label className="entity-picker">Société{" "}
          <select value={tab === "settings" ? chosen.id : entity} onChange={(e) => setEntity(e.target.value)}>
            {tab !== "settings" && <option value="">Toutes</option>}
            {readable.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}
          </select>
        </label>
      )}
      {/* Opening a page again returns to its list. */}
      <div key={`${visit} ${entity}`}>
        {tab === HOME && <Home company={tenant.legal_name} billing={base} sections={sections} inbox={inbox} onOpen={open} />}
        {tab === INBOX && <Notifications base={root} inbox={inbox} onChange={reloadInbox} onOpen={open} />}
        {tab === HELP && <Help sections={sections} from={target} onOpen={open} />}
        {tab === "dashboard" && <Dashboard base={base} entity={entity} />}
        {tab === "invoices" && <Documents {...documents} kind="invoice" target={target} />}
        {tab === "quotes" && <Documents {...documents} kind="quote" target={target} />}
        {tab === "customers" && <Customers base={base} canWrite={canWrite} target={target} onImport={load("customers")} />}
        {tab === "products" && <Products base={base} stock={hasRight("inventory.read") ? `${root}/stock` : ""} canWrite={canWrite} onImport={load("products")} />}
        {tab === "accounting" && <Accounting base={root} entities={readable} licensed={licensed} />}
        {tab === "mails" && <MailTemplates base={base} canWrite={licensed && access.permissions.includes("finance.manage")} />}
        {tab === "settings" && <Settings base={base} canWrite={writable.includes(chosen)} entity={chosen} />}
        {tab === "opportunities" && <Opportunities base={root} entities={sells} writable={sellers} userId={userId} target={target} />}
        {tab === "leads" && <Leads base={root} writable={sellers} userId={userId} target={target} onImport={load("leads")} />}
        {tab === "activities" && <Activities base={root} canWrite={sellers.length > 0} userId={userId} />}
        {tab === "relations" && <CustomerCards base={root} writable={sellers} userId={userId} />}
        {tab === "projects" && <Projects base={root} entities={access.entities} writable={leads} crm={sells.length > 0} target={target} />}
        {tab === "employees" && <Employees base={root} entities={access.entities} licensed={features.includes("hr")} target={target} onImport={load("employees")} />}
        {tab === "contracts" && <Contracts base={root} licensed={features.includes("hr")} />}
        {tab === "leave" && <Leave base={root} />}
        {tab === "time" && <Time base={root} />}
        {tab === "payroll" && <Payroll base={root} entities={access.entities} licensed={features.includes("payroll")} />}
        {tab === "expenses" && <Expenses base={root} projects={features.includes("projects")} />}
        {tab === "orders" && <Orders base={root} projects={features.includes("projects")} entities={buys} writable={buyers} stock={hasRight("inventory.read")} target={target} />}
        {tab === "supplier_invoices" && <SupplierInvoices base={root} projects={features.includes("projects")} entities={buys} writable={buyers} target={target} />}
        {tab === "suppliers" && <Suppliers base={root} canWrite={buyers.length > 0} target={target} onImport={load("suppliers")} />}
        {tab === "stock" && <Stock base={root} entities={access.entities.filter((e) => e.permissions.includes("inventory.read"))} licensed={features.includes("inventory")} onImport={load("stock_items")} suppliers={buys.length > 0 ? `${root}/suppliers` : ""} onOrders={() => open("orders")} />}
        {tab === "documents" && <Files tenantId={tenant.id} entities={access.entities} licensed={features.includes("documents")} admin={access.permissions.includes("tenant.manage")} target={target} />}
        {tab === "reports" && <Reports base={root} entities={access.entities} canManage={access.permissions.includes("tenant.manage")} />}
        {tab === "approvals" && <Approvals base={root} target={target} />}
        {tab === "circuits" && <Circuits base={root} />}
        {tab === "smart" && <Builder base={root} />}
        {tab === "forms" && <Forms base={root} />}
        {tab === "agents" && <Agents base={root} target={target} />}
        {tab === "team" && <Team tenantId={tenant.id} userId={userId} canManage={access.permissions.includes("users.manage")} />}
        {tab === "roles" && <Roles tenantId={tenant.id} canManage={access.permissions.includes("roles.manage")} />}
        {tab === "entities" && <Entities tenantId={tenant.id} onChange={onAccessChange} />}
        {tab === "imports" && <Imports base={root} entities={access.entities} target={target} />}
        {tab === "rules" && <><h1>Réglages</h1><p className="muted">Les règles de votre entreprise. Tant que vous ne changez rien, celles de CNG s'appliquent.</p><SettingsForm path={`${root}/settings`} /><ExportData base={root} /></>}
        {tab === "api" && <ApiKeys tenantId={tenant.id} canManage={access.permissions.includes("users.manage")} canAudit={access.permissions.includes("audit.read")} />}
        {tab === "audit" && <AuditLog tenantId={tenant.id} />}
      </div>
    </Frame>
  );
}
