"""Payroll preparation and payslips. Contributions, tax and net pay come from the payroll software, not from CNG."""
import csv
import io
from datetime import date
from decimal import Decimal
from typing import Annotated, Literal
from uuid import UUID

from fastapi import APIRouter, Depends, File, Response, UploadFile
from pydantic import Field

from ...auth import Supabase
from ...tenants import Access, call, require, tenant_access
from ..documents.service import send, store
from ..people.schemas import Code, Input, Required, Text
from ..reports.router import cell

router = APIRouter(prefix="/api/v1/tenants/{tenant_id}/payroll", tags=["payroll"])
Member = Annotated[Access, Depends(tenant_access)]
Reader = Annotated[Access, Depends(require("payroll.read"))]
Manager = Annotated[Access, Depends(require("payroll.manage", "payroll"))]
ManagerOfAll = Annotated[Access, Depends(require("payroll.manage", "payroll", everywhere=True))]
Approver = Annotated[Access, Depends(require("payroll.approve", "payroll"))]
Amount = Annotated[Decimal, Field(ge=0, lt=1_000_000, decimal_places=2)]


class Period(Input):
    entity_id: UUID
    month: date = Field(description="Any day of the month")


class Element(Input):
    component_id: UUID
    quantity: Annotated[Decimal, Field(gt=0, lt=1_000_000, decimal_places=2, description="Amount, hours or days, following the unit of the component")]


class Elements(Input):
    lines: Annotated[list[Element], Field(max_length=100)]
    note: Text = ""


class Component(Input):
    code: Code
    name: Required
    component_type: Literal["earning", "deduction"]
    unit: Literal["amount", "hours", "days"]
    is_active: bool = True


class Amounts(Input):
    gross: Amount
    net: Amount


@router.get("")
def payroll_overview(tenant_id: UUID, member: Member, sb: Supabase):
    """The caller's own payslips, and the months they may prepare."""
    return call(sb, "payroll", "overview", tenant_id, member.user)


@router.post("/periods", status_code=201)
def create_period(tenant_id: UUID, payload: Period, manager: Manager, sb: Supabase):
    data = payload.model_dump(mode="json")
    return {"id": call(sb, "payroll", "create_period", tenant_id, manager.user, entity=data["entity_id"], month=data["month"])}


@router.get("/periods/{period_id}")
def get_period(tenant_id: UUID, period_id: UUID, reader: Reader, sb: Supabase):
    """The elements of the month: read from the other modules while it is open, frozen once approved."""
    return call(sb, "payroll", "get_period", tenant_id, reader.user, id=str(period_id))


@router.put("/periods/{period_id}/employees/{employee_id}", status_code=204)
def save_elements(tenant_id: UUID, period_id: UUID, employee_id: UUID, payload: Elements, manager: Manager, sb: Supabase):
    data = payload.model_dump(mode="json")
    call(sb, "payroll", "save_elements", tenant_id, manager.user, id=str(period_id), employee=str(employee_id), **data)


@router.post("/periods/{period_id}/approve", status_code=204)
def approve_period(tenant_id: UUID, period_id: UUID, approver: Approver, sb: Supabase):
    call(sb, "payroll", "approve_period", tenant_id, approver.user, id=str(period_id))


@router.post("/periods/{period_id}/reopen", status_code=204)
def reopen_period(tenant_id: UUID, period_id: UUID, approver: Approver, sb: Supabase):
    call(sb, "payroll", "reopen_period", tenant_id, approver.user, id=str(period_id))


CONTRACTS = {"permanent": "CDI", "fixed_term": "CDD", "apprenticeship": "Apprentissage", "professionalization": "Professionnalisation", "internship": "Stage", "other": "Autre"}
FACTS = [("employee_number", "Matricule", "text"), ("name", "Salarié", "text"), ("contract_type", "Contrat", "text"), ("entry", "Entrée", "date"), ("exit", "Sortie", "date"),
         ("weekly_hours", "Heures par semaine", "number"), ("monthly_gross", "Brut mensuel", "number"), ("raised_on", "Salaire changé le", "date"), ("hours", "Heures validées", "number")]
UNITS = {"amount": "€", "hours": "h", "days": "j"}


@router.get("/periods/{period_id}/csv", response_class=Response)
def export_period(tenant_id: UUID, period_id: UUID, reader: Reader, sb: Supabase):
    """One line per employee, for the payroll software or the accountant."""
    period = call(sb, "payroll", "get_period", tenant_id, reader.user, id=str(period_id))
    components = call(sb, "payroll", "overview", tenant_id, reader.user)["components"]
    items = period["items"]
    absences = sorted({a["name"] for i in items for a in i["absences"]})
    used = [c for c in components if any(line["component_id"] == c["id"] for i in items for line in i["lines"])]
    out = io.StringIO()
    writer = csv.writer(out, delimiter=";")
    writer.writerow([label for _, label, _ in FACTS] + [f"{name} (j)" for name in absences]
                    + [f"{c['name']} ({UNITS[c['unit']]}{', à déduire' if c['component_type'] == 'deduction' else ''})" for c in used] + ["Frais validés à rembourser", "Remarque"])
    for item in items:
        days = {a["name"]: a["days"] for a in item["absences"]}
        quantities = {line["component_id"]: line["quantity"] for line in item["lines"]}
        facts = item | {"contract_type": CONTRACTS[item["contract_type"]]}
        writer.writerow([cell(facts[key], kind) for key, _, kind in FACTS] + [cell(days.get(name), "number") for name in absences]
                        + [cell(quantities.get(c["id"]), "number") for c in used] + [cell(item["expenses"], "number"), cell(item["note"], "text")])
    call(sb, "payroll", "log_export", tenant_id, reader.user, id=str(period_id))
    return Response(out.getvalue().encode("utf-8-sig"), media_type="text/csv; charset=utf-8",
                    headers={"Content-Disposition": f"attachment; filename=paie-{period['month'][:7]}.csv", "Cache-Control": "private, no-store"})


@router.post("/components", status_code=201)
def create_component(tenant_id: UUID, payload: Component, manager: ManagerOfAll, sb: Supabase):
    return {"id": call(sb, "payroll", "save_component", tenant_id, manager.user, id=None, **payload.model_dump())}


@router.put("/components/{component_id}", status_code=204)
def update_component(tenant_id: UUID, component_id: UUID, payload: Component, manager: ManagerOfAll, sb: Supabase):
    call(sb, "payroll", "save_component", tenant_id, manager.user, id=str(component_id), **payload.model_dump())


@router.put("/payslips/{payslip_id}/file")
def upload_payslip(tenant_id: UUID, payslip_id: UUID, manager: Manager, sb: Supabase, file: Annotated[UploadFile, File()]):
    """The PDF made by the payroll software. The employee sees it once published."""
    return store(sb, tenant_id, manager.user, file, "payroll", "begin_payslip_file", id=str(payslip_id))


@router.post("/payslips/{payslip_id}/publish", status_code=204)
def publish_payslip(tenant_id: UUID, payslip_id: UUID, payload: Amounts, manager: Manager, sb: Supabase):
    call(sb, "payroll", "publish_payslip", tenant_id, manager.user, id=str(payslip_id), **payload.model_dump(mode="json"))


@router.get("/payslips/{payslip_id}/file", response_class=Response)
def download_payslip(tenant_id: UUID, payslip_id: UUID, member: Member, sb: Supabase):
    return send(sb, call(sb, "payroll", "open_payslip", tenant_id, member.user, id=str(payslip_id)))
