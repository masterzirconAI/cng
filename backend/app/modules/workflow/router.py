"""Approval circuits: who approves what, from which amount and in which order."""
from datetime import date
from decimal import Decimal
from typing import Annotated, Literal
from uuid import UUID

from fastapi import APIRouter, Depends
from pydantic import Field, model_validator

from ...auth import Supabase
from ...tenants import Access, call, require, tenant_access
from ..people.schemas import Input, Required

router = APIRouter(prefix="/api/v1/tenants/{tenant_id}/approvals", tags=["approvals"])
Member = Annotated[Access, Depends(tenant_access)]
Reader = Annotated[Access, Depends(require("workflow.manage"))]
Manager = Annotated[Access, Depends(require("workflow.manage", "workflows"))]


class Step(Input):
    name: Required
    kind: Literal["manager", "role", "person"] = Field(description="`manager`: the direct manager of whoever sent the request")
    role_id: UUID | None = None
    user_id: UUID | None = None

    @model_validator(mode="after")
    def complete(self):
        if (self.kind == "role") != bool(self.role_id) or (self.kind == "person") != bool(self.user_id):
            raise ValueError("Choisissez un rôle ou une personne pour cette étape")
        return self


class Circuit(Input):
    name: Required
    subject: Literal["purchase_order", "supplier_invoice", "expense", "leave", "record"]
    structure_id: UUID | None = Field(None, description="For `record`: the structure whose records are approved")
    entity_id: UUID | None = Field(None, description="Empty: every entity")
    minimum: Annotated[Decimal, Field(ge=0, lt=1_000_000_000, decimal_places=2, description="Euros before tax, or days for a leave")] = Decimal(0)
    steps: Annotated[list[Step], Field(min_length=1, max_length=10)]
    is_active: bool = True

    @model_validator(mode="after")
    def target(self):
        if (self.subject == "record") != bool(self.structure_id):
            raise ValueError("Choisissez l'objet dont les fiches suivent ce circuit")
        return self


class CircuitDecision(Input):
    approved: bool
    comment: Annotated[str, Field(max_length=1000)] = ""


class Delegation(Input):
    from_user_id: UUID | None = Field(None, description="Empty: the caller. Someone else needs `workflow.manage`")
    to_user_id: UUID
    starts_on: date
    ends_on: date


@router.get("")
def get_approvals(tenant_id: UUID, member: Member, sb: Supabase):
    """What waits for the caller, what they sent and what they decided."""
    return call(sb, "workflow", "overview", tenant_id, member.user)


@router.post("/requests/{request_id}/decision")
def decide_request(tenant_id: UUID, request_id: UUID, payload: CircuitDecision, member: Member, sb: Supabase):
    """`pending` means that another step follows. A refusal needs a comment and ends the circuit."""
    return {"status": call(sb, "workflow", "decide", tenant_id, member.user, id=str(request_id), approved=payload.approved, comment=payload.comment)}


@router.get("/delegations")
def list_delegations(tenant_id: UUID, member: Member, sb: Supabase):
    """Who stands in for whom, now or later. The caller's own ones, or all of them with `workflow.manage`."""
    return call(sb, "workflow", "list_delegations", tenant_id, member.user)


@router.post("/delegations", status_code=201)
def create_delegation(tenant_id: UUID, payload: Delegation, member: Member, sb: Supabase):
    """During these days, the other person can take the same decisions, except on their own requests."""
    data = payload.model_dump(mode="json")
    return {"id": call(sb, "workflow", "save_delegation", tenant_id, member.user, to=data["to_user_id"], starts_on=data["starts_on"], ends_on=data["ends_on"],
                       **{"from": data["from_user_id"]})}


@router.delete("/delegations/{delegation_id}", status_code=204)
def cancel_delegation(tenant_id: UUID, delegation_id: UUID, member: Member, sb: Supabase):
    call(sb, "workflow", "cancel_delegation", tenant_id, member.user, id=str(delegation_id))


@router.get("/circuits")
def list_circuits(tenant_id: UUID, member: Reader, sb: Supabase):
    return call(sb, "workflow", "list_circuits", tenant_id, member.user)


def save(sb, tenant_id: UUID, member: Access, id: UUID | None, payload: Circuit) -> dict:
    data = payload.model_dump(mode="json")
    return {"id": call(sb, "workflow", "save_circuit", tenant_id, member.user, id=id and str(id), entity=data.pop("entity_id"), structure=data.pop("structure_id"), **data)}


@router.post("/circuits", status_code=201)
def create_circuit(tenant_id: UUID, payload: Circuit, member: Manager, sb: Supabase):
    """The most precise active circuit is used: the one of the entity first, then the highest minimum."""
    return save(sb, tenant_id, member, None, payload)


@router.put("/circuits/{circuit_id}")
def update_circuit(tenant_id: UUID, circuit_id: UUID, payload: Circuit, member: Manager, sb: Supabase):
    """Requests already sent keep their former steps."""
    return save(sb, tenant_id, member, circuit_id, payload)


@router.delete("/circuits/{circuit_id}", status_code=204)
def delete_circuit(tenant_id: UUID, circuit_id: UUID, member: Reader, sb: Supabase):
    call(sb, "workflow", "delete_circuit", tenant_id, member.user, id=str(circuit_id))
