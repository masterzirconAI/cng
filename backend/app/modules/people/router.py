"""Employees, leave, timesheets and expenses. The database decides what each caller may see and do."""
from datetime import date
from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends, File, Response, UploadFile

from ...auth import Supabase
from ...tenants import Access, call, require, require_feature, tenant_access
from ..documents.service import send, store
from .schemas import Contract, ContractEnd, Decision, Department, Distance, Employee, Expense, LeaveCredit, LeaveRequest, LeaveType, Salary, Timesheet, Vehicle

router = APIRouter(prefix="/api/v1/tenants/{tenant_id}")

Member = Annotated[Access, Depends(tenant_access)]
HrMember = Annotated[Access, Depends(require_feature("hr"))]
TimeMember = Annotated[Access, Depends(require_feature("time_tracking"))]
ExpenseMember = Annotated[Access, Depends(require_feature("finance"))]
HrManager = Annotated[Access, Depends(require("hr.employee.manage", "hr"))]
ContractManager = Annotated[Access, Depends(require("hr.contract.manage", "hr"))]
HrAdmin = Annotated[Access, Depends(require("hr.employee.manage", "hr", everywhere=True))]


# Employees

@router.get("/employees", tags=["employees"])
def list_employees(tenant_id: UUID, member: Member, sb: Supabase):
    """Full files for HR, managers and the employee; a directory for others with `hr.employee.read`."""
    return call(sb, "hr", "list_employees", tenant_id, member.user)


@router.post("/employees", status_code=201, tags=["employees"])
def create_employee(tenant_id: UUID, payload: Employee, hr: HrManager, sb: Supabase):
    return {"id": call(sb, "hr", "save_employee", tenant_id, hr.user, id=None, data=payload.model_dump(mode="json"))}


@router.put("/employees/{employee_id}", status_code=204, tags=["employees"])
def update_employee(tenant_id: UUID, employee_id: UUID, payload: Employee, hr: HrManager, sb: Supabase):
    call(sb, "hr", "save_employee", tenant_id, hr.user, id=str(employee_id), data=payload.model_dump(mode="json"))


@router.post("/departments", status_code=201, tags=["employees"])
def create_department(tenant_id: UUID, payload: Department, hr: HrAdmin, sb: Supabase):
    return {"id": call(sb, "hr", "save_department", tenant_id, hr.user, id=None, **payload.model_dump())}


@router.put("/departments/{department_id}", status_code=204, tags=["employees"])
def update_department(tenant_id: UUID, department_id: UUID, payload: Department, hr: HrAdmin, sb: Supabase):
    call(sb, "hr", "save_department", tenant_id, hr.user, id=str(department_id), **payload.model_dump())


# Contracts and salaries

@router.get("/contracts", tags=["contracts"])
def contract_overview(tenant_id: UUID, member: Member, sb: Supabase):
    """Contracts and salaries the caller may see: every one for HR, only their own for an employee."""
    return call(sb, "hr", "contract_overview", tenant_id, member.user)


@router.post("/contracts", status_code=201, tags=["contracts"])
def create_contract(tenant_id: UUID, payload: Contract, hr: ContractManager, sb: Supabase):
    return {"id": call(sb, "hr", "save_contract", tenant_id, hr.user, id=None, data=payload.model_dump(mode="json"))}


@router.put("/contracts/{contract_id}", status_code=204, tags=["contracts"])
def update_contract(tenant_id: UUID, contract_id: UUID, payload: Contract, hr: ContractManager, sb: Supabase):
    call(sb, "hr", "save_contract", tenant_id, hr.user, id=str(contract_id), data=payload.model_dump(mode="json"))


@router.delete("/contracts/{contract_id}", status_code=204, tags=["contracts"])
def delete_contract(tenant_id: UUID, contract_id: UUID, hr: ContractManager, sb: Supabase):
    """Only a draft can be deleted."""
    call(sb, "hr", "delete_contract", tenant_id, hr.user, id=str(contract_id))


@router.post("/contracts/{contract_id}/sign", status_code=204, tags=["contracts"])
def sign_contract(tenant_id: UUID, contract_id: UUID, hr: ContractManager, sb: Supabase):
    """Records that both parties signed. This is not an electronic signature."""
    call(sb, "hr", "sign_contract", tenant_id, hr.user, id=str(contract_id))


@router.post("/contracts/{contract_id}/end", status_code=204, tags=["contracts"])
def end_contract(tenant_id: UUID, contract_id: UUID, payload: ContractEnd, hr: ContractManager, sb: Supabase):
    call(sb, "hr", "end_contract", tenant_id, hr.user, id=str(contract_id), **payload.model_dump(mode="json"))


@router.put("/contracts/{contract_id}/file", tags=["contracts"])
def upload_contract(tenant_id: UUID, contract_id: UUID, hr: ContractManager, sb: Supabase, file: Annotated[UploadFile, File()]):
    return store(sb, tenant_id, hr.user, file, "hr", "begin_contract_file", id=str(contract_id))


@router.get("/contracts/{contract_id}/file", response_class=Response, tags=["contracts"])
def download_contract(tenant_id: UUID, contract_id: UUID, member: Member, sb: Supabase):
    return send(sb, call(sb, "hr", "open_contract_file", tenant_id, member.user, id=str(contract_id)))


@router.post("/salaries", status_code=201, tags=["contracts"])
def save_salary(tenant_id: UUID, payload: Salary, hr: ContractManager, sb: Supabase):
    """A new line of the salary history, or the correction of the one with the same date."""
    data = payload.model_dump(mode="json")
    return {"id": call(sb, "hr", "save_salary", tenant_id, hr.user, employee=data.pop("employee_id"), **data)}


# Leave

@router.get("/leave", tags=["leave"])
def leave_overview(tenant_id: UUID, member: Member, sb: Supabase):
    """Leave types, balances and requests the caller may see: their own, and those of the people they manage."""
    return call(sb, "hr", "leave_overview", tenant_id, member.user)


@router.get("/leave/calendar", tags=["leave"])
def leave_calendar(tenant_id: UUID, month: date, member: Member, sb: Supabase):
    """Absences of the month that contains this day. Colleagues of the same team are shown without the type, if the company allows it."""
    return call(sb, "hr", "leave_calendar", tenant_id, member.user, month=str(month))


@router.post("/leave/types", status_code=201, tags=["leave"])
def create_leave_type(tenant_id: UUID, payload: LeaveType, hr: HrAdmin, sb: Supabase):
    return {"id": call(sb, "hr", "save_leave_type", tenant_id, hr.user, id=None, data=payload.model_dump(mode="json"))}


@router.put("/leave/types/{type_id}", status_code=204, tags=["leave"])
def update_leave_type(tenant_id: UUID, type_id: UUID, payload: LeaveType, hr: HrAdmin, sb: Supabase):
    call(sb, "hr", "save_leave_type", tenant_id, hr.user, id=str(type_id), data=payload.model_dump(mode="json"))


@router.get("/leave/history", tags=["leave"])
def leave_history(tenant_id: UUID, employee_id: UUID, type_id: UUID, member: Member, sb: Supabase):
    """Credits and approved leave behind a balance."""
    return {"items": call(sb, "hr", "leave_history", tenant_id, member.user, employee=str(employee_id), type=str(type_id))}


@router.post("/leave/credits", status_code=201, tags=["leave"])
def credit_leave(tenant_id: UUID, payload: LeaveCredit, hr: HrManager, sb: Supabase):
    """Adds days to a balance, or removes them with a negative number."""
    data = payload.model_dump(mode="json")
    return {"employees": call(sb, "hr", "credit_leave", tenant_id, hr.user, employee=data["employee_id"], type=data["type_id"],
                              days=data["days"], reason=data["reason"])}


@router.post("/leave/requests", status_code=201, tags=["leave"])
def request_leave(tenant_id: UUID, payload: LeaveRequest, member: HrMember, sb: Supabase):
    data = payload.model_dump(mode="json")
    return {"id": call(sb, "hr", "request_leave", tenant_id, member.user, employee=data["employee_id"], type=data["type_id"], start=data["start_date"],
                       end=data["end_date"], starts_at_noon=payload.starts_at_noon, ends_at_noon=payload.ends_at_noon, reason=payload.reason)}


@router.post("/leave/requests/{request_id}/decision", status_code=204, tags=["leave"])
def decide_leave(tenant_id: UUID, request_id: UUID, payload: Decision, member: HrMember, sb: Supabase):
    call(sb, "hr", "decide_leave", tenant_id, member.user, id=str(request_id), **payload.model_dump())


@router.post("/leave/requests/{request_id}/cancel", status_code=204, tags=["leave"])
def cancel_leave(tenant_id: UUID, request_id: UUID, member: HrMember, sb: Supabase):
    call(sb, "hr", "cancel_leave", tenant_id, member.user, id=str(request_id))


# Timesheets

@router.get("/timesheets", tags=["timesheets"])
def time_overview(tenant_id: UUID, week: date, member: Member, sb: Supabase):
    """The caller's timesheet for the week of the given day, and those waiting for their decision."""
    return call(sb, "hr", "time_overview", tenant_id, member.user, week=week.isoformat())


@router.put("/timesheets/{week}", tags=["timesheets"])
def save_timesheet(tenant_id: UUID, week: date, payload: Timesheet, member: TimeMember, sb: Supabase):
    """Replaces the caller's timesheet for the week of the given day."""
    return {"id": call(sb, "hr", "save_timesheet", tenant_id, member.user, week=week.isoformat(),
                       entries=[e.model_dump(mode="json") for e in payload.entries], submit=payload.submit)}


@router.post("/timesheets/{timesheet_id}/decision", status_code=204, tags=["timesheets"])
def decide_timesheet(tenant_id: UUID, timesheet_id: UUID, payload: Decision, member: TimeMember, sb: Supabase):
    call(sb, "hr", "decide_timesheet", tenant_id, member.user, id=str(timesheet_id), **payload.model_dump())


# Expenses

def expense_params(payload: Expense) -> dict:
    data = payload.model_dump(mode="json")
    return {"date": data.pop("expense_date"), "vehicle": data.pop("vehicle_id")} | data


@router.get("/expenses", tags=["expenses"])
def expense_overview(tenant_id: UUID, member: Member, sb: Supabase):
    return call(sb, "hr", "expense_overview", tenant_id, member.user)


@router.post("/expenses", status_code=201, tags=["expenses"])
def create_expense(tenant_id: UUID, payload: Expense, member: ExpenseMember, sb: Supabase):
    return {"id": call(sb, "hr", "save_expense", tenant_id, member.user, id=None, **expense_params(payload))}


@router.post("/expenses/vehicles", status_code=201, tags=["expenses"])
def create_vehicle(tenant_id: UUID, payload: Vehicle, member: ExpenseMember, sb: Supabase):
    """A vehicle of the caller, for the mileage scale."""
    return {"id": call(sb, "hr", "save_vehicle", tenant_id, member.user, id=None, **payload.model_dump())}


@router.put("/expenses/vehicles/{vehicle_id}", status_code=204, tags=["expenses"])
def update_vehicle(tenant_id: UUID, vehicle_id: UUID, payload: Vehicle, member: ExpenseMember, sb: Supabase):
    call(sb, "hr", "save_vehicle", tenant_id, member.user, id=str(vehicle_id), **payload.model_dump())


@router.get("/expenses/mileage", tags=["expenses"])
def mileage_amount(tenant_id: UUID, vehicle_id: UUID, expense_date: date, distance_km: Distance, member: ExpenseMember, sb: Supabase, expense_id: UUID | None = None):
    """What a trip is worth, given the distance already declared this year with this vehicle."""
    return {"amount": call(sb, "hr", "mileage_amount", tenant_id, member.user, vehicle=str(vehicle_id), date=str(expense_date), distance=str(distance_km), id=expense_id and str(expense_id))}


@router.put("/expenses/{expense_id}", status_code=204, tags=["expenses"])
def update_expense(tenant_id: UUID, expense_id: UUID, payload: Expense, member: ExpenseMember, sb: Supabase):
    call(sb, "hr", "save_expense", tenant_id, member.user, id=str(expense_id), **expense_params(payload))


@router.delete("/expenses/{expense_id}", status_code=204, tags=["expenses"])
def delete_expense(tenant_id: UUID, expense_id: UUID, member: ExpenseMember, sb: Supabase):
    call(sb, "hr", "delete_expense", tenant_id, member.user, id=str(expense_id))


@router.post("/expenses/{expense_id}/decision", status_code=204, tags=["expenses"])
def decide_expense(tenant_id: UUID, expense_id: UUID, payload: Decision, member: ExpenseMember, sb: Supabase):
    call(sb, "hr", "decide_expense", tenant_id, member.user, id=str(expense_id), **payload.model_dump())


@router.post("/expenses/{expense_id}/reimburse", status_code=204, tags=["expenses"])
def reimburse_expense(tenant_id: UUID, expense_id: UUID, member: ExpenseMember, sb: Supabase):
    """Records that an accepted expense was paid back. No payment is made."""
    call(sb, "hr", "reimburse_expense", tenant_id, member.user, id=str(expense_id))


@router.put("/expenses/{expense_id}/receipt", tags=["expenses"])
def upload_receipt(tenant_id: UUID, expense_id: UUID, member: ExpenseMember, sb: Supabase, file: Annotated[UploadFile, File()]):
    return store(sb, tenant_id, member.user, file, "hr", "begin_receipt", id=str(expense_id))


@router.get("/expenses/{expense_id}/receipt", response_class=Response, tags=["expenses"])
def download_receipt(tenant_id: UUID, expense_id: UUID, member: Member, sb: Supabase):
    return send(sb, call(sb, "hr", "open_receipt", tenant_id, member.user, id=str(expense_id)))
