from datetime import date
from decimal import Decimal
from typing import Annotated, Literal
from uuid import UUID

from pydantic import Field

from ..billing.schemas import Input, Money, Required, Text
from ..people.schemas import Email

Percent = Annotated[Decimal, Field(ge=0, le=100, decimal_places=2)]


class Lead(Input):
    company_name: Required
    contact_name: Text = ""
    email: Email = None
    phone: Text = ""
    source: Text = ""
    notes: Text = ""
    status: Literal["new", "contacted", "lost"] = "new"
    owner_user_id: UUID | None = None


class DuplicateSearch(Input):
    name: Text = ""
    email: Text = ""  # may still be half typed
    phone: Text = ""
    siren: Text = ""
    except_id: UUID | None = None  # the record being edited


class Conversion(Input):
    entity_id: UUID
    customer_id: UUID | None = None  # None: creates the customer from the lead
    name: Required  # of the opportunity
    expected_value: Money = Decimal(0)


class Opportunity(Input):
    entity_id: UUID
    customer_id: UUID
    name: Required
    stage: Literal["qualification", "proposal", "negotiation", "won", "lost"] = "qualification"
    expected_value: Money = Decimal(0)  # euros, before tax
    probability: Percent = Decimal(20)  # 100 once won, 0 once lost
    expected_close: date | None = None
    owner_user_id: UUID | None = None
    lost_reason: Text = ""  # required when lost
    notes: Text = ""


class Contact(Input):
    first_name: Text = ""
    last_name: Required
    job_title: Text = ""
    email: Email = None
    phone: Text = ""
    notes: Text = ""
    is_active: bool = True


class Activity(Input):
    """About a customer, one of its opportunities, or a lead."""
    kind: Literal["call", "email", "meeting", "task", "note"]
    subject: Required
    notes: Text = ""
    due_on: date
    done: bool = False
    customer_id: UUID | None = None
    lead_id: UUID | None = None
    opportunity_id: UUID | None = None  # gives the customer
    assigned_to: UUID | None = None
