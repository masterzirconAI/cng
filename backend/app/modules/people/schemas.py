from datetime import date
from decimal import Decimal
from typing import Annotated, Literal
from uuid import UUID

from pydantic import BaseModel, BeforeValidator, ConfigDict, EmailStr, Field, StringConstraints

Required = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=200)]
Text = Annotated[str, StringConstraints(strip_whitespace=True, max_length=1000)]
Code = Annotated[str, StringConstraints(strip_whitespace=True, to_upper=True, pattern=r"^[A-Za-z0-9_-]{1,20}$")]
Email = Annotated[EmailStr | None, BeforeValidator(lambda v: v or None)]
Hours = Annotated[Decimal, Field(gt=0, le=24, decimal_places=2)]


class Input(BaseModel):
    model_config = ConfigDict(extra="forbid")


class Employee(Input):
    entity_id: UUID
    employee_number: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=40)]
    first_name: Required
    last_name: Required
    email: Email = None
    user_id: UUID | None = None  # the account of the employee, already a member of the company
    department_id: UUID | None = None
    manager_id: UUID | None = None
    job_title: Annotated[str, StringConstraints(strip_whitespace=True, max_length=200)] = ""
    status: Literal["active", "on_leave", "inactive", "terminated"] = "active"
    hire_date: date | None = None
    termination_date: date | None = None
    weekly_hours: Annotated[Decimal, Field(gt=0, le=60, decimal_places=2)] = Decimal(35)


class Department(Input):
    code: Code
    name: Required


class LeaveType(Input):
    code: Code
    name: Required
    is_paid: bool = True
    requires_approval: bool = True
    tracks_balance: bool = True
    is_active: bool = True


class LeaveCredit(Input):
    employee_id: UUID | None = None  # None: every active employee
    type_id: UUID
    days: Annotated[Decimal, Field(ge=-400, le=400, decimal_places=2)]
    reason: Required


class LeaveRequest(Input):
    employee_id: UUID | None = None  # None: the caller
    type_id: UUID
    start_date: date
    end_date: date
    starts_at_noon: bool = False
    ends_at_noon: bool = False
    reason: Text = ""


class Decision(Input):
    approved: bool
    comment: Text = ""


class TimeEntry(Input):
    work_date: date
    hours: Hours
    description: Text = ""
    project_id: UUID | None = None  # an active project of the caller


class Timesheet(Input):
    entries: Annotated[list[TimeEntry], Field(max_length=100)]
    submit: bool = False


class Expense(Input):
    expense_date: date
    category: Literal["transport", "meal", "lodging", "supplies", "mileage", "other"]
    description: Required
    amount: Annotated[Decimal, Field(gt=0, max_digits=12, decimal_places=2)]  # euros, taxes included
    submit: bool = False


class Contract(Input):
    employee_id: UUID
    contract_type: Literal["permanent", "fixed_term", "apprenticeship", "professionalization", "internship", "other"]
    start_date: date
    end_date: date | None = None  # required, except for a permanent contract
    trial_end_date: date | None = None
    job_title: Required
    weekly_hours: Annotated[Decimal, Field(gt=0, le=60, decimal_places=2)] = Decimal(35)
    fixed_term_reason: Annotated[str, StringConstraints(strip_whitespace=True, max_length=300)] = ""
    collective_agreement: Annotated[str, StringConstraints(strip_whitespace=True, max_length=200)] = ""
    notes: Text = ""  # for HR only


class ContractEnd(Input):
    date: date
    reason: Literal["resignation", "dismissal", "mutual_agreement", "end_of_term", "trial_period", "retirement", "other"]


class Salary(Input):
    employee_id: UUID
    effective_from: date
    monthly_gross: Annotated[Decimal, Field(ge=0, lt=1_000_000, decimal_places=2)]
    reason: Annotated[str, StringConstraints(strip_whitespace=True, max_length=200)] = ""
