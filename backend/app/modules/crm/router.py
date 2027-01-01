"""Leads, contacts, opportunities and follow-up. Customers are those of the invoicing module."""
from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends

from ...auth import Supabase
from ...tenants import Access, call, require, tenant_access
from .schemas import Activity, Contact, Conversion, DuplicateSearch, Lead, Opportunity

router = APIRouter(prefix="/api/v1/tenants/{tenant_id}/crm", tags=["crm"])

Reader = Annotated[Access, Depends(require("crm.read"))]
Seller = Annotated[Access, Depends(require("crm.manage", "crm"))]


@router.get("/choices")
def list_choices(tenant_id: UUID, reader: Reader, sb: Supabase):
    """The customers, and the members who can follow a lead or an opportunity."""
    return call(sb, "crm", "choices", tenant_id, reader.user)


@router.post("/duplicates")
def find_duplicates(tenant_id: UUID, payload: DuplicateSearch, member: Annotated[Access, Depends(tenant_access)], sb: Supabase):
    """Customers and leads that look like this one: same SIREN, name, e-mail or phone. Needs `crm.read` or `finance.read`. Nothing is blocked."""
    data = payload.model_dump(mode="json")
    return {"items": call(sb, "crm", "find_duplicates", tenant_id, member.user, **{"except": data.pop("except_id")}, **data)}


@router.get("/leads")
def list_leads(tenant_id: UUID, reader: Reader, sb: Supabase):
    """The 500 most recent leads."""
    return {"items": call(sb, "crm", "list_leads", tenant_id, reader.user)}


@router.post("/leads", status_code=201)
def create_lead(tenant_id: UUID, payload: Lead, seller: Seller, sb: Supabase):
    return {"id": call(sb, "crm", "save_lead", tenant_id, seller.user, id=None, data=payload.model_dump(mode="json"))}


@router.put("/leads/{lead_id}", status_code=204)
def update_lead(tenant_id: UUID, lead_id: UUID, payload: Lead, seller: Seller, sb: Supabase):
    call(sb, "crm", "save_lead", tenant_id, seller.user, id=str(lead_id), data=payload.model_dump(mode="json"))


@router.post("/leads/{lead_id}/convert", status_code=201)
def convert_lead(tenant_id: UUID, lead_id: UUID, payload: Conversion, seller: Seller, sb: Supabase):
    """Turns a lead into a customer, with its contact and a first opportunity, whose id is returned."""
    data = payload.model_dump(mode="json")
    return {"id": call(sb, "crm", "convert_lead", tenant_id, seller.user, id=str(lead_id), entity=data.pop("entity_id"), customer=data.pop("customer_id"), **data)}


@router.get("/opportunities")
def list_opportunities(tenant_id: UUID, reader: Reader, sb: Supabase):
    """Every open opportunity of the entities the caller can read, and the 200 most recently closed."""
    return {"items": call(sb, "crm", "pipeline", tenant_id, reader.user)}


@router.post("/opportunities", status_code=201)
def create_opportunity(tenant_id: UUID, payload: Opportunity, seller: Seller, sb: Supabase):
    return {"id": call(sb, "crm", "save_opportunity", tenant_id, seller.user, id=None, data=payload.model_dump(mode="json"))}


@router.put("/opportunities/{opportunity_id}", status_code=204)
def update_opportunity(tenant_id: UUID, opportunity_id: UUID, payload: Opportunity, seller: Seller, sb: Supabase):
    call(sb, "crm", "save_opportunity", tenant_id, seller.user, id=str(opportunity_id), data=payload.model_dump(mode="json"))


@router.post("/opportunities/{opportunity_id}/quote", status_code=201)
def quote_opportunity(tenant_id: UUID, opportunity_id: UUID, seller: Seller, sb: Supabase):
    """Creates a draft quote linked to the opportunity. Also requires `finance.manage` and the finance feature."""
    return {"id": call(sb, "crm", "quote_opportunity", tenant_id, seller.user, id=str(opportunity_id))}


@router.get("/customers/{customer_id}")
def get_customer(tenant_id: UUID, customer_id: UUID, reader: Reader, sb: Supabase):
    """Contacts, opportunities and activities of a customer. Its invoices and quotes are listed for those who can read them."""
    return call(sb, "crm", "get_customer", tenant_id, reader.user, id=str(customer_id))


@router.post("/customers/{customer_id}/contacts", status_code=201)
def create_contact(tenant_id: UUID, customer_id: UUID, payload: Contact, seller: Seller, sb: Supabase):
    return {"id": call(sb, "crm", "save_contact", tenant_id, seller.user, id=None, customer=str(customer_id), data=payload.model_dump(mode="json"))}


@router.put("/customers/{customer_id}/contacts/{contact_id}", status_code=204)
def update_contact(tenant_id: UUID, customer_id: UUID, contact_id: UUID, payload: Contact, seller: Seller, sb: Supabase):
    call(sb, "crm", "save_contact", tenant_id, seller.user, id=str(contact_id), customer=str(customer_id), data=payload.model_dump(mode="json"))


@router.get("/activities")
def list_activities(tenant_id: UUID, reader: Reader, sb: Supabase):
    """What is still to do, the most urgent first."""
    return {"items": call(sb, "crm", "list_activities", tenant_id, reader.user)}


@router.post("/activities", status_code=201)
def create_activity(tenant_id: UUID, payload: Activity, seller: Seller, sb: Supabase):
    return {"id": call(sb, "crm", "save_activity", tenant_id, seller.user, id=None, data=payload.model_dump(mode="json"))}


@router.put("/activities/{activity_id}", status_code=204)
def update_activity(tenant_id: UUID, activity_id: UUID, payload: Activity, seller: Seller, sb: Supabase):
    call(sb, "crm", "save_activity", tenant_id, seller.user, id=str(activity_id), data=payload.model_dump(mode="json"))
