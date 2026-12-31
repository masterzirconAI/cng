"""Structures: the business objects a company defines itself, by hand or with an agent, and their records."""
from decimal import Decimal
from typing import Annotated, Any, Literal
from uuid import UUID

from fastapi import APIRouter, Depends, Query
from pydantic import Field, StringConstraints, field_validator, model_validator

from ...auth import Supabase
from ...tenants import Access, call, require, require_feature, tenant_access
from ..people.schemas import Input, Required, Text
from .router import Step

router = APIRouter(prefix="/api/v1/tenants/{tenant_id}", tags=["structures"])
Member = Annotated[Access, Depends(tenant_access)]
Filler = Annotated[Access, Depends(require_feature("workflows"))]
Reader = Annotated[Access, Depends(require("workflow.manage"))]
Manager = Annotated[Access, Depends(require("workflow.manage", "workflows"))]
FieldCode = Annotated[str, StringConstraints(pattern=r"^[a-z][a-z0-9_]{0,39}$")]


class StructureField(Input):
    code: Annotated[FieldCode, Field(description="Stable name of the field, without accents. Keep it when the label changes")]
    label: Required
    kind: Literal["text", "long_text", "number", "amount", "date", "boolean", "choice", "email", "person", "link"] = Field(
        description="`amount`: euros; `choice`: one of `options`; `person`: a member of the company; `link`: a record of the structure `structure_id`")
    required: bool = False
    options: Annotated[list[Required], Field(max_length=100, description="Only for `choice`")] = []
    structure_id: UUID | None = Field(None, description="Only for `link`")

    @model_validator(mode="after")
    def complete(self):
        if (self.kind == "choice") != bool(self.options) or len(set(self.options)) != len(self.options):
            raise ValueError(f"Donnez des choix différents pour le champ « {self.label} »")
        if (self.kind == "link") != bool(self.structure_id):
            raise ValueError(f"Choisissez l'objet lié du champ « {self.label} »")
        return self


class Structure(Input):
    name: Annotated[str, StringConstraints(strip_whitespace=True, min_length=2, max_length=80)]
    description: Text = ""
    fields: Annotated[list[StructureField], Field(min_length=1, max_length=40, description="The first one is the title of each record")]
    amount_field: FieldCode | None = Field(None, description="Code of the `number` or `amount` field compared with the threshold of the circuits")
    read_access: Literal["author", "roles", "everyone"] = Field("author", description="Who sees all records. `author`: each person only sees their own")
    read_roles: list[UUID] = Field([], description="Only for `roles`")
    write_roles: list[UUID] = Field([], description="Who can add records. Empty: every member")
    is_active: bool = True

    @field_validator("fields")
    @classmethod
    def different(cls, value):
        if len({f.code for f in value}) != len(value):
            raise ValueError("Deux champs ont le même code")
        return value

    @model_validator(mode="after")
    def complete(self):
        if self.amount_field and not any(f.code == self.amount_field and f.kind in ("number", "amount") for f in self.fields):
            raise ValueError("Le montant comparé aux seuils doit être un champ de type nombre ou montant")
        if (self.read_access == "roles") != bool(self.read_roles):
            raise ValueError("Choisissez les rôles qui voient toutes les fiches")
        return self


class RecordCircuit(Input):
    minimum: Annotated[Decimal, Field(ge=0, lt=1_000_000_000, decimal_places=2, description="Compared with `amount_field`. 0: always")] = Decimal(0)
    steps: Annotated[list[Step], Field(min_length=1, max_length=10)]


class PromptModel(Input):
    kind: Literal["workflow", "structure"]
    name: Required
    prompt: Annotated[str, StringConstraints(strip_whitespace=True, min_length=5, max_length=3000)] = Field(description="Words between [brackets] are asked one by one")


class RecordInput(Input):
    entity_id: UUID
    data: dict[str, Any] = Field(description="Values by field code. Dates are YYYY-MM-DD, a person or a linked record is its id")


def save(sb, tenant_id, user, id: UUID | None, structure: Structure, circuit: RecordCircuit | None = None) -> str:
    return call(sb, "workflow", "save_structure", tenant_id, user, id=id and str(id), data=structure.model_dump(mode="json"), circuit=circuit and circuit.model_dump(mode="json"))


@router.get("/structures")
def list_structures(tenant_id: UUID, member: Member, sb: Supabase):
    """The ones the caller can fill in (`entities`: for which ones) or read."""
    return call(sb, "workflow", "list_structures", tenant_id, member.user)


@router.get("/structures/builder")
def get_builder(tenant_id: UUID, member: Reader, sb: Supabase):
    """Every structure with its rights, the models of prompts, and the agents that prepare circuits and structures."""
    return call(sb, "workflow", "builder", tenant_id, member.user)


@router.post("/structures", status_code=201)
def create_structure(tenant_id: UUID, payload: Structure, member: Manager, sb: Supabase):
    return {"id": save(sb, tenant_id, member.user, None, payload)}


@router.put("/structures/{structure_id}")
def update_structure(tenant_id: UUID, structure_id: UUID, payload: Structure, member: Manager, sb: Supabase):
    """The kind of a field cannot change once there are records. Values of a removed field are kept."""
    return {"id": save(sb, tenant_id, member.user, structure_id, payload)}


@router.delete("/structures/{structure_id}", status_code=204)
def delete_structure(tenant_id: UUID, structure_id: UUID, member: Reader, sb: Supabase):
    """Only without records. Otherwise, switch it off."""
    call(sb, "workflow", "delete_structure", tenant_id, member.user, id=str(structure_id))


@router.post("/prompt-models", status_code=201)
def create_prompt_model(tenant_id: UUID, payload: PromptModel, member: Manager, sb: Supabase):
    return {"id": call(sb, "workflow", "save_prompt_model", tenant_id, member.user, id=None, **payload.model_dump())}


@router.put("/prompt-models/{model_id}")
def update_prompt_model(tenant_id: UUID, model_id: UUID, payload: PromptModel, member: Manager, sb: Supabase):
    return {"id": call(sb, "workflow", "save_prompt_model", tenant_id, member.user, id=str(model_id), **payload.model_dump())}


@router.delete("/prompt-models/{model_id}", status_code=204)
def delete_prompt_model(tenant_id: UUID, model_id: UUID, member: Manager, sb: Supabase):
    call(sb, "workflow", "delete_prompt_model", tenant_id, member.user, id=str(model_id))


@router.get("/structures/{structure_id}/choices")
def get_choices(tenant_id: UUID, structure_id: UUID, member: Member, sb: Supabase):
    """The people and records that the fields can point to."""
    return call(sb, "workflow", "record_choices", tenant_id, member.user, structure=str(structure_id))


@router.get("/structures/{structure_id}/records")
def list_records(tenant_id: UUID, structure_id: UUID, member: Member, sb: Supabase, search: Annotated[str, Query(max_length=100)] = "",
                 status: Literal["open", "pending", "approved", "rejected"] | None = None, offset: Annotated[int, Query(ge=0)] = 0, limit: Annotated[int, Query(ge=1, le=200)] = 50):
    """`data` holds the raw values and `shown` the same ones written for a person."""
    return call(sb, "workflow", "list_records", tenant_id, member.user, structure=str(structure_id), search=search.strip(), status=status, offset=offset, limit=limit)


def save_one(sb, tenant_id: UUID, structure_id: UUID, member: Access, id: UUID | None, payload: RecordInput) -> dict:
    return {"id": call(sb, "workflow", "save_record", tenant_id, member.user, structure=str(structure_id), id=id and str(id), entity=str(payload.entity_id), data=payload.data)}


@router.post("/structures/{structure_id}/records", status_code=201)
def create_record(tenant_id: UUID, structure_id: UUID, payload: RecordInput, member: Filler, sb: Supabase):
    """If an approval circuit applies, the record waits for its first step."""
    return save_one(sb, tenant_id, structure_id, member, None, payload)


@router.get("/structures/{structure_id}/records/{record_id}")
def get_record(tenant_id: UUID, structure_id: UUID, record_id: UUID, member: Member, sb: Supabase):
    return call(sb, "workflow", "get_record", tenant_id, member.user, structure=str(structure_id), id=str(record_id))


@router.put("/structures/{structure_id}/records/{record_id}")
def update_record(tenant_id: UUID, structure_id: UUID, record_id: UUID, payload: RecordInput, member: Filler, sb: Supabase):
    """Starts the approval circuit again. An approved record cannot change."""
    return save_one(sb, tenant_id, structure_id, member, record_id, payload)


@router.delete("/structures/{structure_id}/records/{record_id}", status_code=204)
def delete_record(tenant_id: UUID, structure_id: UUID, record_id: UUID, member: Member, sb: Supabase):
    call(sb, "workflow", "delete_record", tenant_id, member.user, structure=str(structure_id), id=str(record_id))
