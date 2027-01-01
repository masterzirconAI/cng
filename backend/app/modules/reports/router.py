"""Reports on the other modules, on screen and as CSV. The database limits each one to the entities the caller can read."""
import csv
import io
from datetime import date
from typing import Annotated, Literal
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, Response
from pydantic import BaseModel, ConfigDict, Field, StringConstraints

from ...auth import Supabase
from ...spreadsheets import workbook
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


class Strict(BaseModel):
    model_config = ConfigDict(extra="forbid")


Key = Annotated[str, StringConstraints(max_length=60)]


class Column(Strict):
    field: Key
    by: Literal["month", "quarter", "year"] | None = Field(None, description="Groups a date by period")
    total: Literal["sum", "avg", "min", "max"] | None = Field(None, description="The rows are then grouped by the columns without a total")


class Filter(Strict):
    field: Key
    test: Literal["is", "is_not", "contains", "at_least", "at_most", "empty", "not_empty"]
    value: Annotated[str, StringConstraints(strip_whitespace=True, max_length=200)] = Field("", description="Dates as 2026-12-31, numbers with a point")


class Definition(Strict):
    source: Key
    columns: Annotated[list[Column], Field(max_length=15)]
    count: bool = Field(False, description="Adds the number of rows of each group")
    filters: Annotated[list[Filter], Field(max_length=10)] = []
    sort: Annotated[int, Field(ge=0, le=15)] | None = Field(None, description="The position of a column, from 0")
    descending: bool = False
    period: Literal["all", "this_month", "last_month", "this_quarter", "last_quarter", "this_year", "last_year", "last_12_months", "custom"] = "all"
    start: date | None = Field(None, alias="from")
    end: date | None = Field(None, alias="to")
    chart: bool = Field(False, description="Shown as bars when the rows have one grouping column")


class SavedReport(Strict):
    name: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=120)]
    definition: Definition
    shared: bool = Field(False, description="Everyone in the company who may read this data can open it, with their own rights")


SCREEN, FILE = 500, 50_000  # rows


def query(sb, tenant_id: UUID, member: Access, definition: Definition, entity_id: UUID | None, limit: int) -> dict:
    return call(sb, "reports", "query", tenant_id, member.user, definition=stored(definition), entity=str(entity_id) if entity_id else None, limit=limit)


def stored(definition: Definition) -> dict:
    return definition.model_dump(mode="json", by_alias=True)


@router.get("/custom")
def list_custom_reports(tenant_id: UUID, member: Member, sb: Supabase):
    """The data the caller can build reports with, their reports and those shared with them."""
    return call(sb, "reports", "custom", tenant_id, member.user)


@router.post("/custom", status_code=201)
def create_custom_report(tenant_id: UUID, body: SavedReport, member: Member, sb: Supabase):
    return {"id": call(sb, "reports", "save_custom", tenant_id, member.user, id=None, name=body.name, definition=stored(body.definition), shared=body.shared)}


@router.put("/custom/{report_id}", status_code=204)
def change_custom_report(tenant_id: UUID, report_id: UUID, body: SavedReport, member: Member, sb: Supabase):
    call(sb, "reports", "save_custom", tenant_id, member.user, id=str(report_id), name=body.name, definition=stored(body.definition), shared=body.shared)


@router.delete("/custom/{report_id}", status_code=204)
def delete_custom_report(tenant_id: UUID, report_id: UUID, member: Member, sb: Supabase):
    """One's own report, or a shared one for who manages the company."""
    call(sb, "reports", "delete_custom", tenant_id, member.user, id=str(report_id))


class Schedule(Strict):
    frequency: Literal["daily", "weekly", "monthly"] | None = Field(description="Nothing stops the sending")
    user_id: UUID | None = Field(None, description="A colleague, for the author of a shared report. Oneself by default")


@router.get("/custom/{report_id}/schedule")
def get_report_schedule(tenant_id: UUID, report_id: UUID, member: Member, sb: Supabase):
    """When the caller receives this report by e-mail and, for the author of a shared report, who else does."""
    return call(sb, "reports", "get_schedule", tenant_id, member.user, report=str(report_id))


@router.put("/custom/{report_id}/schedule", status_code=204)
def set_report_schedule(tenant_id: UUID, report_id: UUID, body: Schedule, member: Member, sb: Supabase):
    """Every day, on Mondays or on the first of the month. Each person gets what their own rights allow that day."""
    call(sb, "reports", "set_schedule", tenant_id, member.user, report=str(report_id), user=str(body.user_id) if body.user_id else None, frequency=body.frequency)


@router.post("/custom/run")
def run_custom_report(tenant_id: UUID, body: Definition, member: Member, sb: Supabase, entity_id: UUID | None = None):
    """Runs a definition, saved or not. Each row lists its values in the order of the columns. At most 500 rows; `totals` cover them all."""
    return query(sb, tenant_id, member, body, entity_id, SCREEN)


@router.post("/custom/csv", response_class=Response)
def export_custom_report(tenant_id: UUID, body: Definition, member: Member, sb: Supabase, entity_id: UUID | None = None):
    """The same for a French spreadsheet, up to 50,000 rows."""
    found = query(sb, tenant_id, member, body, entity_id, FILE)
    if found["total_rows"] > FILE:
        raise HTTPException(422, "Ce rapport dépasse 50 000 lignes. Réduisez la période ou ajoutez un filtre.")
    return sheet("rapport", [c["label"] for c in found["columns"]], ([cell(v, c["type"]) for v, c in zip(row, found["columns"])] for row in found["rows"]))


def sheet(name: str, head: list[str], rows) -> Response:
    out = io.StringIO()
    writer = csv.writer(out, delimiter=";")
    writer.writerow(head)
    writer.writerows(rows)
    return Response(out.getvalue().encode("utf-8-sig"), media_type="text/csv; charset=utf-8", headers={"Content-Disposition": f"attachment; filename={name}.csv"})


@router.post("/custom/xlsx", response_class=Response)
def export_custom_report_to_excel(tenant_id: UUID, body: Definition, member: Member, sb: Supabase, entity_id: UUID | None = None):
    found = query(sb, tenant_id, member, body, entity_id, FILE)
    if found["total_rows"] > FILE:
        raise HTTPException(422, "Ce rapport dépasse 50 000 lignes. Réduisez la période ou ajoutez un filtre.")
    return workbook("rapport", [(c["label"], c["type"]) for c in found["columns"]], found["rows"])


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
    return sheet(code, [c["label"] for c in report["columns"]], ([cell(r[c["key"]], c["type"]) for c in report["columns"]] for r in rows))


@router.get("/{code}/xlsx", response_class=Response)
def export_report_to_excel(tenant_id: UUID, code: str, start: date, end: date, member: Member, sb: Supabase, entity_id: UUID | None = None):
    """The same rows as an Excel file, with real dates and amounts."""
    report, rows = run(sb, tenant_id, member, code, start, end, entity_id)
    return workbook(code, [(c["label"], c["type"]) for c in report["columns"]], ([r[c["key"]] for c in report["columns"]] for r in rows))
