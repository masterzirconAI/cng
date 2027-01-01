from datetime import date
from decimal import Decimal
from typing import Annotated, Literal
from uuid import UUID

from pydantic import Field

from ..billing.schemas import Input, Money, Required, Text
from ..people.schemas import Code

TaskState = Literal["todo", "in_progress", "done"]


class Project(Input):
    entity_id: UUID
    code: Code
    name: Required
    description: Text = ""
    status: Literal["planned", "active", "on_hold", "completed", "cancelled"] = "planned"  # time is charged to active projects
    customer_id: UUID | None = None  # None: internal project
    opportunity_id: UUID | None = None  # a won opportunity of the same customer
    manager_user_id: UUID | None = None
    team: Annotated[list[UUID], Field(max_length=200)] = []
    start_date: date | None = None
    end_date: date | None = None
    budget_hours: Annotated[Decimal, Field(ge=0, max_digits=10, decimal_places=2)] = Decimal(0)
    budget_amount: Money = Decimal(0)  # euros, before tax


class ProjectCopy(Input):
    code: Code
    name: Required
    customer_id: UUID | None = None
    start_date: date | None = None  # due dates move by the same number of days


class ProjectLink(Input):
    project_id: UUID | None


class Task(Input):
    title: Required
    description: Text = ""
    status: TaskState = "todo"
    priority: Literal["low", "normal", "high"] = "normal"
    due_on: date | None = None
    assignee_user_id: UUID | None = None  # in the team, or the manager
    milestone_id: UUID | None = None


class TaskStatus(Input):
    status: TaskState


class Milestone(Input):
    name: Required
    due_on: date
    reached_on: date | None = None
