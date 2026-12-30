"""Reports on the other modules, on screen and as CSV. The database limits each one to the entities the caller can read."""
import csv
import io
from datetime import date
from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, Response

from ...auth import Supabase
from ...tenants import Access, call, tenant_access

router = APIRouter(prefix="/api/v1/tenants/{tenant_id}/reports", tags=["reports"])
Member = Annotated[Access, Depends(tenant_access)]

# code: (permission, domain, title, uses the period, columns as key, label, type). A type other than text, date and month is summed.
REPORTS = {
    "activity_by_month": ("finance.read", "Finance", "Activité par mois", True, [
        ("month", "Mois", "month"), ("invoiced_ht", "Facturé HT", "money"), ("collected", "Encaissé TTC", "money"),
        ("purchases_ht", "Achats validés HT", "money"), ("expenses", "Notes de frais TTC", "money")]),
    "sales_by_customer": ("finance.read", "Finance", "Ventes par client", True, [
        ("customer", "Client", "text"), ("invoices", "Factures", "integer"), ("invoiced_ht", "Facturé HT", "money"), ("invoiced_ttc", "Facturé TTC", "money")]),
    "receivables": ("finance.read", "Finance", "Factures à encaisser, par retard", False, [
        ("customer", "Client", "text"), ("not_due", "Non échu", "money"), ("late_30", "1 à 30 jours", "money"), ("late_60", "31 à 60 jours", "money"),
        ("late_more", "Plus de 60 jours", "money"), ("total", "Total TTC", "money")]),
    "expenses_by_employee": ("finance.read", "Finance", "Notes de frais par salarié", True, [
        ("employee", "Salarié", "text"), ("expenses", "Dépenses", "integer"), ("amount", "Montant TTC", "money"), ("to_reimburse", "À rembourser", "money")]),
    "purchases_by_supplier": ("procurement.read", "Achats", "Achats par fournisseur", True, [
        ("supplier", "Fournisseur", "text"), ("ordered_ht", "Commandé HT", "money"), ("invoiced_ht", "Facturé HT", "money"), ("to_pay", "Reste à payer TTC", "money")]),
    "stock_value": ("inventory.read", "Stock", "Valeur du stock par entrepôt", False, [
        ("warehouse", "Entrepôt", "text"), ("items", "Articles", "integer"), ("value", "Valeur", "money")]),
    "headcount": ("hr.employee.manage", "Ressources humaines", "Effectif par service", False, [
        ("department", "Service", "text"), ("employees", "Salariés", "integer"), ("weekly_hours", "Heures par semaine", "number"), ("full_time", "Équivalent temps plein (35 h)", "number")]),
    "absences": ("hr.employee.manage", "Ressources humaines", "Absences acceptées", True, [
        ("employee", "Salarié", "text"), ("type", "Type", "text"), ("requests", "Demandes", "integer"), ("days", "Jours", "number")]),
    "hours_by_employee": ("hr.employee.manage", "Ressources humaines", "Heures validées par salarié", True, [
        ("employee", "Salarié", "text"), ("hours", "Heures", "number"), ("project_hours", "Dont sur projet", "number")]),
    "sales_pipeline": ("crm.read", "CRM", "Opportunités par commercial", True, [
        ("owner", "Suivie par", "text"), ("open_deals", "En cours", "integer"), ("open_ht", "Montant en cours", "money"), ("probable_ht", "Montant probable", "money"),
        ("won_ht", "Gagné sur la période", "money"), ("lost_ht", "Perdu sur la période", "money")]),
    "project_tracking": ("projects.read", "Projets", "Suivi des projets ouverts", False, [
        ("project", "Projet", "text"), ("customer", "Client", "text"), ("end_date", "Fin prévue", "date"), ("tasks", "Tâches", "integer"), ("tasks_done", "Terminées", "integer"),
        ("budget_hours", "Heures prévues", "number"), ("hours", "Heures validées", "number")]),
}


def describe(code: str) -> dict:
    permission, domain, title, period, columns = REPORTS[code]
    return {"code": code, "domain": domain, "title": title, "uses_period": period, "permission": permission,
            "columns": [{"key": k, "label": label, "type": t} for k, label, t in columns]}


def run(sb, tenant_id: UUID, member: Access, code: str, start: date, end: date, entity_id: UUID | None) -> tuple[dict, list[dict]]:
    if code not in REPORTS:
        raise HTTPException(404, "Rapport introuvable.")
    rows = call(sb, "reports", "run", tenant_id, member.user, report=code, entity=str(entity_id) if entity_id else None, **{"from": start.isoformat(), "to": end.isoformat()})
    return describe(code), rows


@router.get("")
def list_reports(tenant_id: UUID, member: Member):
    """The reports the caller can run, with their columns."""
    return {"items": [describe(code) for code, report in REPORTS.items() if member.can_somewhere(report[0])]}


@router.get("/{code}")
def run_report(tenant_id: UUID, code: str, start: date, end: date, member: Member, sb: Supabase, entity_id: UUID | None = None):
    """Runs a report over the entities the caller can read, or one of them. Some describe the present and ignore the dates (`uses_period`)."""
    report, rows = run(sb, tenant_id, member, code, start, end, entity_id)
    totals = {c["key"]: round(sum(r[c["key"]] for r in rows), 2) for c in report["columns"] if c["type"] in ("money", "number", "integer")}
    return report | {"rows": rows, "totals": totals}


def cell(value, kind: str) -> str:
    if value is None:
        return ""
    if kind in ("money", "number"):
        return (f"{value:.2f}" if kind == "money" else str(value)).replace(".", ",")
    if kind == "date":
        return "/".join(reversed(value.split("-")))
    text = str(value)
    # A spreadsheet would run a name that starts like a formula.
    return f"'{text}" if kind == "text" and text.lstrip()[:1] in ("=", "+", "-", "@") else text


@router.get("/{code}/csv", response_class=Response)
def export_report(tenant_id: UUID, code: str, start: date, end: date, member: Member, sb: Supabase, entity_id: UUID | None = None):
    """The same rows for a French spreadsheet: semicolons, decimal commas and UTF-8 with its mark."""
    report, rows = run(sb, tenant_id, member, code, start, end, entity_id)
    out = io.StringIO()
    writer = csv.writer(out, delimiter=";")
    writer.writerow([c["label"] for c in report["columns"]])
    writer.writerows([cell(r[c["key"]], c["type"]) for c in report["columns"]] for r in rows)
    return Response(out.getvalue().encode("utf-8-sig"), media_type="text/csv; charset=utf-8", headers={"Content-Disposition": f"attachment; filename={code}.csv"})
