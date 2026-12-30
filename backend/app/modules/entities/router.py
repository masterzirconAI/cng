from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends
from pydantic import BaseModel, StringConstraints

from ...auth import Supabase
from ...tenants import Access, call, require

router = APIRouter(prefix="/api/v1/tenants/{tenant_id}/entities", tags=["entities"])
Admin = Annotated[Access, Depends(require("entities.manage", everywhere=True))]


class Entity(BaseModel):
    code: Annotated[str, StringConstraints(strip_whitespace=True, to_upper=True, pattern=r"^[A-Za-z0-9][A-Za-z0-9_-]{0,19}$")]
    name: Annotated[str, StringConstraints(strip_whitespace=True, min_length=2, max_length=200)]
    country_code: Annotated[str, StringConstraints(to_upper=True, pattern=r"^[A-Za-z]{2}$")] = "FR"
    currency_code: Annotated[str, StringConstraints(to_upper=True, pattern=r"^[A-Za-z]{3}$")] = "EUR"
    is_active: bool = True


@router.get("")
def list_entities(tenant_id: UUID, admin: Admin, sb: Supabase):
    return {"items": call(sb, "core", "list_entities", tenant_id, admin.user)}


@router.post("", status_code=201)
def create_entity(tenant_id: UUID, payload: Entity, admin: Admin, sb: Supabase):
    return {"id": call(sb, "core", "save_entity", tenant_id, admin.user, id=None, **payload.model_dump())}


@router.put("/{entity_id}")
def update_entity(tenant_id: UUID, entity_id: UUID, payload: Entity, admin: Admin, sb: Supabase):
    return {"id": call(sb, "core", "save_entity", tenant_id, admin.user, id=str(entity_id), **payload.model_dump())}
