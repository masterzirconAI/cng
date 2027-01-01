import { useState } from "react";
import { api } from "../lib/api";
import { money } from "../billing/types";
import { Alert, useAction, useLoad } from "../lib/ui";
import { roleName, STATUSES } from "./labels";

type Metadata = Partial<Record<"number" | "invoice" | "email" | "name" | "package" | "status" | "total_ttc" | "amount", string | number | null>> & { roles?: { role: string }[] };
type Event = { id: number; action: string; metadata: Metadata; occurred_at: string; actor_email: string | null };
type Page = { items: Event[]; has_more: boolean };

const ACTIONS: Record<string, string> = {
  "tenant.created": "Entreprise créée", "tenant.updated": "Entreprise modifiée", "member.invited": "Membre invité", "member.updated": "Accès d'un membre modifié",
  "entity.created": "Société ajoutée", "entity.updated": "Société modifiée", "role.saved": "Rôle enregistré", "role.deleted": "Rôle supprimé",
  "api_key.created": "Clé d'API créée", "api_key.revoked": "Clé d'API révoquée",
  "document.uploaded": "Document ajouté", "document.downloaded": "Document téléchargé", "document.updated": "Document modifié",
  "reading.validated": "Lecture validée", "reading.rejected": "Lecture refusée", "reading.restarted": "Lecture relancée",
  "document.reader_added": "Document partagé avec un collègue", "document.reader_removed": "Partage avec un collègue retiré", "document.commented": "Document commenté", "document.comment_deleted": "Commentaire supprimé",
  "document.approval_requested": "Validation demandée", "document.approved": "Document validé", "document.rejected": "Document refusé", "document.approval_cancelled": "Demande de validation annulée",
  "document.signature_requested": "Signature demandée", "document.signature_opened": "Document ouvert par un signataire", "document.signed": "Document signé", "document.signature_declined": "Signature refusée",
  "document.signature_cancelled": "Demande de signature annulée", "document.signature_expired": "Demande de signature expirée", "document.signature_completed": "Document signé par tous",
  "document.guest_added": "Document partagé avec un invité", "document.guest_removed": "Lien d'un invité retiré", "document.guest_opened": "Document ouvert par un invité", "document.guest_downloaded": "Document téléchargé par un invité",
  "document.mailed": "Document envoyé au client", "invoice.reminded": "Client relancé", "reminders.held": "Relances suspendues", "reminders.resumed": "Relances reprises", "mail_template.saved": "Texte d'e-mail modifié",
  "account.mfa_removed": "Double authentification retirée",
  "circuit.saved": "Circuit de validation enregistré", "circuit.deleted": "Circuit de validation supprimé", "structure.saved": "Objet enregistré", "structure.deleted": "Objet supprimé", "record.created": "Fiche ajoutée", "record.updated": "Fiche modifiée", "record.deleted": "Fiche supprimée", "prompt_model.saved": "Modèle de prompt enregistré", "prompt_model.deleted": "Modèle de prompt supprimé", "approval.approved": "Étape de validation acceptée", "approval.rejected": "Étape de validation refusée", "project.linked": "Projet d'un document changé", "delegation.saved": "Remplacement prévu", "delegation.cancelled": "Remplacement arrêté",
  "ai_provider.saved": "Fournisseur d'IA enregistré", "ai_model.saved": "Modèle d'IA enregistré", "ai_agent.saved": "Agent IA enregistré", "ai_run.started": "Question posée à un agent IA",
  "ai_proposal.approved": "Proposition d'un agent approuvée", "ai_proposal.refused": "Proposition d'un agent refusée",
  "setting.changed": "Réglage modifié", "licence.seats": "Nombre de licences modifié", "licence.assigned": "Licence attribuée", "licence.removed": "Licence retirée",
  "document.archived": "Document archivé", "document.restored": "Document restauré", "document.destroyed": "Document supprimé définitivement", "document.retention_rules": "Durées de conservation modifiées", "document.retention_changed": "Conservation d'un document modifiée",
  "employee.created": "Salarié ajouté", "employee.updated": "Fiche salarié modifiée", "department.saved": "Service enregistré",
  "contract.saved": "Contrat enregistré", "contract.signed": "Contrat signé", "contract.ended": "Fin de contrat", "contract.deleted": "Brouillon de contrat supprimé",
  "salary.saved": "Salaire enregistré",
  "pay_period.created": "Paie du mois ouverte", "pay_period.approved": "Paie du mois validée", "pay_period.reopened": "Paie du mois rouverte", "pay_period.exported": "Paie du mois exportée",
  "pay_elements.saved": "Éléments de paie enregistrés", "pay_component.saved": "Élément de paie configuré", "payslip.published": "Bulletin remis",
  "report.scheduled": "Envoi d'un rapport à un collègue", "asset.saved": "Immobilisation enregistrée", "asset.deleted": "Immobilisation supprimée", "asset.disposed": "Immobilisation sortie",
  "report.saved": "Rapport partagé enregistré", "report.deleted": "Rapport partagé supprimé",
  "leave_type.saved": "Type de congé enregistré", "leave.credited": "Soldes de congés modifiés", "leave.requested": "Congé demandé", "leave.approved": "Congé accepté",
  "leave.rejected": "Congé refusé", "leave.cancelled": "Congé annulé", "timesheet.submitted": "Feuille de temps envoyée", "timesheet.approved": "Feuille de temps acceptée",
  "timesheet.rejected": "Feuille de temps refusée", "expense.submitted": "Dépense envoyée", "expense.approved": "Dépense acceptée", "expense.rejected": "Dépense refusée",
  "expense.reimbursed": "Dépense remboursée",
  "stock_item.saved": "Article enregistré", "warehouse.saved": "Entrepôt enregistré", "stock.moved": "Mouvement de stock", "supplier.saved": "Fournisseur enregistré",
  "supplier.iban_changed": "IBAN d'un fournisseur modifié", "purchase_order.submitted": "Commande envoyée pour validation", "purchase_order.approved": "Commande validée",
  "purchase_order.rejected": "Commande refusée", "purchase_order.ordered": "Commande passée", "purchase_order.received": "Livraison reçue",
  "purchase_order.cancelled": "Commande annulée", "purchase_order.closed": "Commande close", "supplier_invoice.saved": "Facture fournisseur enregistrée",
  "supplier_invoice.approved": "Facture fournisseur validée", "supplier_invoice.rejected": "Facture fournisseur refusée", "supplier_invoice.paid": "Paiement d'une facture fournisseur", "supplier_credit.refunded": "Remboursement d'un fournisseur reçu", "supplier_credit.used": "Avoir fournisseur utilisé", "supplier_payment.voided": "Paiement d'un fournisseur annulé", "purchase_order.mailed": "Commande envoyée au fournisseur",
  "account.saved": "Compte enregistré", "fiscal_year.created": "Exercice créé", "entries.posted": "Écritures validées", "period.locked": "Période verrouillée",
  "fiscal_year.closed": "Exercice clos", "bank_account.saved": "Compte bancaire enregistré", "bank_statement.imported": "Relevé bancaire chargé", "vat_return.closed": "Déclaration de TVA arrêtée", "vat_return.cancelled": "Déclaration de TVA annulée", "fec.exported": "FEC exporté",
  "lead.saved": "Prospect enregistré", "lead.converted": "Prospect devenu client", "contact.saved": "Contact enregistré", "opportunity.saved": "Opportunité enregistrée",
  "opportunity.won": "Opportunité gagnée", "opportunity.lost": "Opportunité perdue", "opportunity.quoted": "Devis créé depuis une opportunité",
  "project.saved": "Projet enregistré", "task.deleted": "Tâche supprimée", "milestone.deleted": "Jalon supprimé",
  "customer.saved": "Client enregistré", "product.saved": "Produit enregistré", "data.imported": "Fichier importé", "data.exported": "Fiches exportées vers Excel",
  "quote.issued": "Devis émis", "quote.accepted": "Devis accepté", "quote.refused": "Devis refusé", "invoice.issued": "Facture émise",
  "credit_note.issued": "Avoir émis", "payment.added": "Paiement enregistré", "payment.voided": "Paiement annulé",
};

function details({ metadata: m, action }: Event) {
  const amount = m.total_ttc ?? m.amount;
  const status = m.status && (action === "tenant.updated" ? String(m.status) : STATUSES[m.status]);
  return [m.number ?? m.invoice, m.email, m.name, m.roles?.map((r) => roleName({ code: r.role })).join(", "), m.package, status, amount != null && money(Number(amount))].filter(Boolean).join(" · ");
}

export function AuditLog({ tenantId }: { tenantId: string }) {
  const path = `/api/v1/tenants/${tenantId}/audit`;
  const { data, error } = useLoad<Page>(path);
  const [more, setMore] = useState<Page | null>(null);
  const { busy, error: moreError, run } = useAction();
  const items = [...(data?.items ?? []), ...(more?.items ?? [])];
  return (
    <>
      <h1>Journal d'audit</h1>
      <Alert>{error || moreError}</Alert>
      <section className="panel">
        <div className="table-wrap">
          <table>
            <thead><tr><th>Date</th><th>Action</th><th>Détail</th><th>Par</th></tr></thead>
            <tbody>
              {items.map((e) => <tr key={e.id}><td>{new Date(e.occurred_at).toLocaleString("fr-FR", { dateStyle: "short", timeStyle: "short" })}</td><td>{ACTIONS[e.action] ?? e.action}</td><td>{details(e)}</td><td>{e.actor_email ?? "—"}</td></tr>)}
              {!items.length && <tr><td colSpan={4}>{data ? "Aucun événement." : "Chargement…"}</td></tr>}
            </tbody>
          </table>
        </div>
        {(more ?? data)?.has_more && <button className="secondary" disabled={busy} onClick={() => run(async () => {
          const next = await api<Page>(`${path}?offset=${items.length}`);
          setMore({ items: [...(more?.items ?? []), ...next.items], has_more: next.has_more });
        })}>Afficher plus</button>}
      </section>
    </>
  );
}
