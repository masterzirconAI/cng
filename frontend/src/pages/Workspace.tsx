import { useEffect, useState } from "react";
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
import { Forms } from "../smart/Forms";
import { Stock } from "../stock/Stock";
import { followed, link } from "../lib/link";
import { SettingsForm } from "../lib/SettingsForm";
import type { Access, Membership } from "../lib/api";

const BILLING = { dashboard: "Tableau de bord", invoices: "Factures", quotes: "Devis", customers: "Clients", products: "Produits", accounting: "Comptabilité", mails: "E-mails", settings: "Paramètres" };
const CRM = { opportunities: "Opportunités", leads: "Prospects", activities: "Activités", relations: "Relation client" };
const PROJECTS = { projects: "Projets" };
const PEOPLE = { employees: "Salariés", contracts: "Contrats", leave: "Congés", time: "Temps", payroll: "Paie", expenses: "Notes de frais" };
const PURCHASING = { orders: "Commandes", supplier_invoices: "Factures fournisseurs", suppliers: "Fournisseurs" };
const STOCK = { stock: "Stock" };
const REPORTS = { reports: "Rapports" };
const REPORT_RIGHTS = ["finance.read", "procurement.read", "inventory.read", "hr.employee.manage", "crm.read", "projects.read"];
const OTHER = { documents: "Documents" };
const APPROVALS = { approvals: "Validations", forms: "Formulaires" };
const AGENTS = { agents: "Agents IA" };
const ADMIN = { team: "Équipe", roles: "Rôles", entities: "Sociétés", circuits: "Circuits", smart: "Créateur", rules: "Réglages", api: "API", audit: "Journal d'audit" };
const ADMIN_RIGHTS: Record<keyof typeof ADMIN, string> = { team: "users.read", roles: "users.read", entities: "entities.manage", circuits: "workflow.manage", smart: "workflow.manage", rules: "tenant.manage", api: "users.manage", audit: "audit.read" };
// Each module's documents follow the rights of that module. The API gives the exact list.
const FILE_RIGHTS = ["documents.read", "documents.manage", "hr.contract.read", "payroll.read", "finance.read", "procurement.read", "workflow.read", "crm.read", "inventory.manage", "projects.read"];
const PER_ENTITY: string[] = ["dashboard", "invoices", "quotes", "settings"];
type Tab = keyof typeof BILLING | keyof typeof CRM | keyof typeof PROJECTS | keyof typeof PEOPLE | keyof typeof PURCHASING | keyof typeof STOCK | keyof typeof REPORTS | keyof typeof OTHER | keyof typeof APPROVALS | keyof typeof AGENTS | keyof typeof ADMIN;
type Group = { name: string; tabs: Partial<Record<Tab, string>> };

export function Workspace({ membership, access, userId, onAccessChange }: { membership: Membership; access: Access; userId: string; onAccessChange: () => void }) {
  const { tenant, features } = membership;
  const licensed = features.includes("finance");
  const readable = access.entities.filter((e) => e.permissions.includes("finance.read"));
  const writable = licensed ? readable.filter((e) => e.permissions.includes("finance.manage")) : [];
  const admin = Object.fromEntries(Object.entries(ADMIN).filter(([t]) => access.permissions.includes(ADMIN_RIGHTS[t as keyof typeof ADMIN]) && (!["circuits", "smart"].includes(t) || features.includes("workflows"))));
  const hasRight = (rights: string[]) => access.entities.some((e) => e.permissions.some((p) => rights.includes(p)));
  // Every member can ask for leave, enter their hours and their expenses. Existing data stays readable without the module.
  const people = {
    ...(hasRight(["hr.employee.read", "hr.employee.manage"]) && { employees: PEOPLE.employees }),
    ...((features.includes("hr") || hasRight(["hr.contract.read"])) && { contracts: PEOPLE.contracts }),
    ...((features.includes("hr") || hasRight(["hr.leave.approve"])) && { leave: PEOPLE.leave }),
    ...((features.includes("time_tracking") || hasRight(["hr.time.approve"])) && { time: PEOPLE.time }),
    ...((features.includes("payroll") || hasRight(["payroll.read"])) && { payroll: PEOPLE.payroll }),
    ...((licensed || hasRight(["finance.manage"])) && { expenses: PEOPLE.expenses }),
  };
  const buys = access.entities.filter((e) => e.permissions.includes("procurement.read"));
  const buyers = features.includes("procurement") ? buys.filter((e) => e.permissions.includes("procurement.manage")) : [];
  const sells = access.entities.filter((e) => e.permissions.includes("crm.read"));
  const sellers = features.includes("crm") ? sells.filter((e) => e.permissions.includes("crm.manage")) : [];
  const leads = features.includes("projects") ? access.entities.filter((e) => e.permissions.includes("projects.manage")) : [];
  const groups: Group[] = [
    { name: "Finance", tabs: readable.length ? BILLING : {} }, { name: "CRM", tabs: sells.length && (features.includes("crm") || hasRight(["crm.manage"])) ? CRM : {} },
    { name: "Ressources humaines", tabs: people },
    // Everyone sees the projects they work on.
    { name: "Projets", tabs: features.includes("projects") || hasRight(["projects.read"]) ? PROJECTS : {} },
    { name: "Achats", tabs: buys.length ? PURCHASING : {} }, { name: "Stock", tabs: hasRight(["inventory.read"]) && (features.includes("inventory") || hasRight(["inventory.manage"])) ? STOCK : {} },
    // A colleague can share a document with any member.
    { name: "Documents", tabs: features.includes("documents") || hasRight(FILE_RIGHTS) ? OTHER : {} }, { name: "Rapports", tabs: hasRight(REPORT_RIGHTS) ? REPORTS : {} }, { name: "Validations", tabs: features.includes("workflows") ? APPROVALS : {} }, { name: "Agents IA", tabs: features.includes("ai") ? AGENTS : {} }, { name: "Administration", tabs: admin },
  ].filter((g) => Object.keys(g.tabs).length);
  const [tab, setTab] = useState<Tab>(() => groups.some((g) => link.tab in g.tabs) && link.company === tenant.id ? link.tab as Tab : Object.keys((!licensed && groups.find((g) => g.name !== "Finance") || groups[0])?.tabs ?? {})[0] as Tab);
  const group = groups.find((g) => tab in g.tabs);
  const { inbox, reload: reloadInbox } = useInbox(`/api/v1/tenants/${tenant.id}`);
  const [target, setTarget] = useState(link.company === tenant.id ? link.open : null); // a document to open at once
  useEffect(followed, []);
  const [showInbox, setShowInbox] = useState(false);
  const [visit, setVisit] = useState(0); // clicking a tab again returns to its list
  const [entity, setEntity] = useState(""); // empty: all of them
  const open = (t: Tab, id: string | null = null) => { setShowInbox(false); setTab(t); setTarget(id); setVisit(visit + 1); };
  const root = `/api/v1/tenants/${tenant.id}`, base = `${root}/billing`;
  const canWrite = writable.length > 0;
  const chosen = readable.find((e) => e.id === entity) ?? readable[0];
  const documents = { base, entity, entities: readable, writable };

  if (!group) {
    return <><h1>{tenant.legal_name}</h1><p>Aucun module n'est encore disponible pour votre rôle.</p></>;
  }
  return (
    <>
      <nav className="groups" aria-label="Modules">
        {groups.map((g) => <button key={g.name} className={g === group && !showInbox ? "active" : ""} aria-current={(g === group && !showInbox) || undefined} onClick={() => open(Object.keys(g.tabs)[0] as Tab)}>{g.name}</button>)}
        <button className={showInbox ? "active" : ""} aria-current={showInbox || undefined} onClick={() => { setShowInbox(true); reloadInbox(); }}>Notifications{!!inbox?.unread && <b className="count" aria-label={`${inbox.unread} non lues`}>{inbox.unread}</b>}</button>
      </nav>
      {showInbox ? <Notifications base={root} inbox={inbox} onChange={reloadInbox} onOpen={(t, id) => { if (groups.some((g) => t in g.tabs)) open(t as Tab, id); }} /> : <>
      {Object.keys(group.tabs).length > 1 && <nav className="tabs" aria-label={group.name}>
        {(Object.keys(group.tabs) as Tab[]).map((t) => <button key={t} className={t === tab ? "active" : ""} aria-current={t === tab ? "page" : undefined} onClick={() => open(t)}>{group.tabs[t]}</button>)}
      </nav>}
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
        {tab === "invoices" && <Documents {...documents} kind="invoice" target={target} />}
        {tab === "quotes" && <Documents {...documents} kind="quote" target={target} />}
        {tab === "customers" && <Customers base={base} canWrite={canWrite} />}
        {tab === "products" && <Products base={base} canWrite={canWrite} />}
        {tab === "accounting" && <Accounting base={root} entities={readable} licensed={licensed} />}
        {tab === "mails" && <MailTemplates base={base} canWrite={licensed && access.permissions.includes("finance.manage")} />}
        {tab === "settings" && <Settings base={base} canWrite={writable.includes(chosen)} entity={chosen} />}
        {tab === "opportunities" && <Opportunities base={root} entities={sells} writable={sellers} userId={userId} />}
        {tab === "leads" && <Leads base={root} writable={sellers} userId={userId} />}
        {tab === "activities" && <Activities base={root} canWrite={sellers.length > 0} userId={userId} />}
        {tab === "relations" && <CustomerCards base={root} writable={sellers} userId={userId} />}
        {tab === "projects" && <Projects base={root} entities={access.entities} writable={leads} crm={sells.length > 0} />}
        {tab === "employees" && <Employees base={root} entities={access.entities} licensed={features.includes("hr")} />}
        {tab === "contracts" && <Contracts base={root} licensed={features.includes("hr")} />}
        {tab === "leave" && <Leave base={root} />}
        {tab === "time" && <Time base={root} />}
        {tab === "payroll" && <Payroll base={root} entities={access.entities} licensed={features.includes("payroll")} />}
        {tab === "expenses" && <Expenses base={root} />}
        {tab === "orders" && <Orders base={root} entities={buys} writable={buyers} stock={hasRight(["inventory.read"])} />}
        {tab === "supplier_invoices" && <SupplierInvoices base={root} entities={buys} writable={buyers} />}
        {tab === "suppliers" && <Suppliers base={root} canWrite={buyers.length > 0} />}
        {tab === "stock" && <Stock base={root} entities={access.entities.filter((e) => e.permissions.includes("inventory.read"))} licensed={features.includes("inventory")} />}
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
        {tab === "rules" && <><h1>Réglages</h1><p className="muted">Les règles de votre entreprise. Tant que vous ne changez rien, celles de CNG s'appliquent.</p><SettingsForm path={`${root}/settings`} /></>}
        {tab === "api" && <ApiKeys tenantId={tenant.id} canManage={access.permissions.includes("users.manage")} canAudit={access.permissions.includes("audit.read")} />}
        {tab === "audit" && <AuditLog tenantId={tenant.id} />}
      </div></>}
    </>
  );
}
