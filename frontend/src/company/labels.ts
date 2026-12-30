const ROLES: Record<string, string> = {
  platform_admin: "Administrateur de la plateforme", tenant_admin: "Administrateur", manager: "Responsable", accountant: "Comptable",
  hr_manager: "Ressources humaines", employee: "Salarié", tenant_user: "Utilisateur", finance_manager: "Direction financière",
  procurement_manager: "Responsable achats", hr_user: "Consultation RH", ai_governance_admin: "Gouvernance IA",
};
/** CNG's own roles are translated here; custom roles carry the name chosen by the company. */
export const roleName = (role: { code: string; name?: string }) => ROLES[role.code] ?? role.name ?? "Rôle personnalisé";

export const STATUSES: Record<string, string> = { invited: "Invitation envoyée", active: "Actif", suspended: "Suspendu", revoked: "Retiré" };

export const MODULES: Record<string, string> = {
  platform: "Entreprise", iam: "Membres et rôles", core: "Sociétés", hr: "Ressources humaines", payroll: "Paie", finance: "Finance et facturation",
  procurement: "Achats", documents: "Documents", workflow: "Workflows", ai: "Agents IA", crm: "CRM", inventory: "Stock", projects: "Projets", audit: "Audit",
};
export const PERMISSIONS: Record<string, string> = {
  "tenant.read": "Voir l'entreprise", "tenant.manage": "Configurer l'entreprise", "users.read": "Voir les membres", "users.manage": "Inviter et gérer les membres",
  "roles.manage": "Gérer les rôles", "entities.manage": "Gérer les sociétés", "hr.employee.read": "Voir les salariés", "hr.employee.manage": "Gérer les salariés",
  "hr.contract.read": "Voir les contrats", "hr.contract.manage": "Gérer les contrats", "hr.leave.request": "Demander des congés", "hr.leave.approve": "Valider les congés", "hr.time.approve": "Valider les feuilles de temps",
  "payroll.read": "Voir la paie", "payroll.manage": "Préparer la paie", "payroll.approve": "Valider la paie", "finance.read": "Voir les données financières",
  "finance.manage": "Gérer les données financières", "finance.post": "Comptabiliser les écritures", "procurement.read": "Voir les achats", "procurement.manage": "Gérer les achats",
  "procurement.approve": "Valider les achats", "documents.read": "Voir les documents", "documents.manage": "Gérer les documents", "workflow.read": "Voir les workflows",
  "workflow.manage": "Gérer les workflows", "ai.read": "Voir l'usage de l'IA", "ai.manage": "Configurer les agents", "ai.approve": "Valider les actions sensibles de l'IA",
  "crm.read": "Voir le CRM", "crm.manage": "Gérer le CRM", "inventory.read": "Voir le stock", "inventory.manage": "Gérer le stock", "projects.read": "Voir tous les projets", "projects.manage": "Gérer les projets", "audit.read": "Voir le journal d'audit",
};
