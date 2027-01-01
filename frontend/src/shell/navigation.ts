import type { Access, Membership } from "../lib/api";

export type Page = { id: string; name: string; also?: string }; // also: other words people search for
export type Section = { id: string; name: string; icon: string; pages: Page[] };

export const HOME = "home", INBOX = "notifications", HELP = "help";

/** The menu of a company, grouped by the work people do. A page's id is its `tab` in the links sent by e-mail. */
const MENU: Section[] = [
  { id: "sales", name: "Ventes", icon: "sales", pages: [
    { id: "opportunities", name: "Opportunités", also: "crm affaires pipeline" },
    { id: "leads", name: "Prospects", also: "crm" },
    { id: "activities", name: "Activités", also: "crm appels rendez-vous tâches" },
    { id: "relations", name: "Relation client", also: "crm contacts" },
    { id: "quotes", name: "Devis", also: "proposition commerciale" },
    { id: "invoices", name: "Factures", also: "facturation avoirs paiements relances" },
    { id: "customers", name: "Clients", also: "facturation" },
    { id: "products", name: "Produits", also: "articles prix catalogue services" },
  ] },
  { id: "purchasing", name: "Achats et stock", icon: "purchasing", pages: [
    { id: "orders", name: "Commandes", also: "achats bons de commande" },
    { id: "supplier_invoices", name: "Factures fournisseurs", also: "achats dépenses" },
    { id: "suppliers", name: "Fournisseurs", also: "achats" },
    { id: "stock", name: "Stock", also: "inventaire entrepôt mouvements" },
  ] },
  { id: "finance", name: "Finance", icon: "finance", pages: [
    { id: "dashboard", name: "Tableau de bord", also: "chiffre d'affaires encaissements retards" },
    { id: "accounting", name: "Comptabilité", also: "écritures balance grand livre banque rapprochement tva bilan résultat plan comptable exercices fec" },
    { id: "reports", name: "Rapports", also: "statistiques export sur mesure" },
  ] },
  { id: "people", name: "Ressources humaines", icon: "people", pages: [
    { id: "employees", name: "Salariés", also: "rh personnel" },
    { id: "contracts", name: "Contrats", also: "rh salaire" },
    { id: "leave", name: "Congés", also: "rh absences vacances" },
    { id: "time", name: "Temps", also: "rh heures" },
    { id: "payroll", name: "Paie", also: "rh bulletins salaires" },
    { id: "expenses", name: "Notes de frais", also: "rh remboursements justificatifs" },
  ] },
  { id: "work", name: "Projets et documents", icon: "work", pages: [
    { id: "projects", name: "Projets", also: "tâches jalons" },
    { id: "documents", name: "Documents", also: "fichiers ged partage signature recherche" },
    { id: "approvals", name: "Validations", also: "accords circuits" },
    { id: "forms", name: "Formulaires", also: "fiches demandes objets sur mesure" },
    { id: "agents", name: "Agents IA", also: "assistant intelligence artificielle" },
  ] },
  { id: "admin", name: "Administration", icon: "admin", pages: [
    { id: "team", name: "Équipe", also: "membres utilisateurs invitations accès" },
    { id: "roles", name: "Rôles", also: "permissions droits" },
    { id: "entities", name: "Sociétés", also: "entités juridiques" },
    { id: "circuits", name: "Circuits de validation", also: "workflow étapes" },
    { id: "smart", name: "Créateur", also: "smart workflow structure prompt formulaires sur mesure" },
    { id: "imports", name: "Importer des données", also: "excel csv reprise fichier exporter modèle" },
    { id: "settings", name: "Paramètres de facturation", also: "numérotation mentions tva siren iban" },
    { id: "mails", name: "E-mails de facturation", also: "modèles relances" },
    { id: "rules", name: "Réglages", also: "paramètres règles entreprise" },
    { id: "api", name: "API", also: "clés intégrations" },
    { id: "audit", name: "Journal d'audit", also: "historique événements" },
  ] },
];

/** The menu of the CNG team. */
export const PLATFORM_MENU: Section[] = [
  { id: "platform", name: "Plateforme CNG", icon: "admin", pages: [
    { id: "companies", name: "Entreprises", also: "clients locataires licences" },
    { id: "packages", name: "Offres", also: "modules prix" },
    { id: "settings", name: "Réglages", also: "e-mails smtp limites téléphone perdu double authentification" },
    { id: "agents", name: "Agents IA", also: "fournisseurs modèles" },
    { id: "activity", name: "Activité", also: "sauvegardes api consommation" },
  ] },
];

const REPORT_RIGHTS = ["finance.read", "procurement.read", "inventory.read", "hr.employee.manage", "crm.read", "projects.read"];
// Each module's documents follow the rights of that module. The API gives the exact list.
const FILE_RIGHTS = ["documents.read", "documents.manage", "hr.contract.read", "payroll.read", "finance.read", "procurement.read", "workflow.read", "crm.read", "inventory.manage", "projects.read"];

/** The part of the menu this member can open. The API checks every right again. */
export function menuOf({ features }: Membership, access: Access): Section[] {
  const has = (...rights: string[]) => access.entities.some((e) => e.permissions.some((p) => rights.includes(p)));
  const everywhere = (right: string) => access.permissions.includes(right);
  const offers = (feature: string) => features.includes(feature);
  const billing = has("finance.read"), crm = has("crm.read") && (offers("crm") || has("crm.manage")), buys = has("procurement.read");
  const visible: Record<string, boolean> = {
    dashboard: billing, invoices: billing, quotes: billing, customers: billing, products: billing, accounting: billing, mails: billing, settings: billing,
    opportunities: crm, leads: crm, activities: crm, relations: crm,
    orders: buys, supplier_invoices: buys, suppliers: buys,
    stock: has("inventory.read") && (offers("inventory") || has("inventory.manage")),
    // Every member can ask for leave, enter their hours and their expenses. Existing data stays readable without the module.
    employees: has("hr.employee.read", "hr.employee.manage"),
    contracts: offers("hr") || has("hr.contract.read"),
    leave: offers("hr") || has("hr.leave.approve"),
    time: offers("time_tracking") || has("hr.time.approve"),
    payroll: offers("payroll") || has("payroll.read"),
    expenses: offers("finance") || has("finance.manage"),
    projects: offers("projects") || has("projects.read"), // everyone sees the projects they work on
    documents: offers("documents") || has(...FILE_RIGHTS), // a colleague can share a document with any member
    reports: has(...REPORT_RIGHTS),
    approvals: offers("workflows"), forms: offers("workflows"),
    agents: offers("ai"),
    team: everywhere("users.read"), roles: everywhere("users.read"), entities: everywhere("entities.manage"),
    circuits: everywhere("workflow.manage") && offers("workflows"), smart: everywhere("workflow.manage") && offers("workflows"),
    imports: (billing && has("finance.manage") && offers("finance")) || (has("procurement.manage") && offers("procurement")) || (has("inventory.manage") && offers("inventory")) || (has("hr.employee.manage") && offers("hr")) || (has("crm.manage") && offers("crm")),
    rules: everywhere("tenant.manage"), api: everywhere("users.manage"), audit: everywhere("audit.read"),
  };
  return MENU.map((s) => ({ ...s, pages: s.pages.filter((p) => visible[p.id]) })).filter((s) => s.pages.length);
}

const plain = (text: string) => text.toLowerCase().normalize("NFD").replace(/\p{M}/gu, "");

/** Pages whose name, section or other words contain everything typed; those whose name starts with it come first. */
export function find(sections: Section[], typed: string) {
  const words = plain(typed).split(/\s+/).filter(Boolean), start = plain(typed.trim());
  return sections.flatMap((s) => s.pages.map((page) => ({ page, section: s })))
    .filter(({ page, section }) => words.every((w) => plain(`${page.name} ${section.name} ${page.also ?? ""}`).includes(w)))
    .sort((a, b) => Number(plain(b.page.name).startsWith(start)) - Number(plain(a.page.name).startsWith(start)));
}
