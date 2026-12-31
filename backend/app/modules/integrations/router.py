from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends, Query, Request, Response
from pydantic import AwareDatetime, BaseModel, Field, SecretStr, StringConstraints
from supabase import Client

from ... import limits
from ...auth import Operator, Supabase, get_supabase
from ...tenants import Access, call, require
from ..members.router import RoleAssignment, dump
from . import keys

router = APIRouter(prefix="/api/v1", tags=["integrations"])
Admin = Annotated[Access, Depends(require("users.manage", everywhere=True))]
Auditor = Annotated[Access, Depends(require("audit.read", everywhere=True))]
Days = Annotated[int, Query(ge=1, le=90)]


class ApiKey(BaseModel):
    name: Annotated[str, StringConstraints(strip_whitespace=True, min_length=2, max_length=60)]
    roles: Annotated[list[RoleAssignment], Field(min_length=1, max_length=50)]
    expires_at: AwareDatetime


class CreatedKey(BaseModel):
    id: UUID
    key: str = Field(description="Shown only once")


class KeyExchange(BaseModel):
    api_key: Annotated[SecretStr, Field(max_length=100)]


class Token(BaseModel):
    access_token: str
    token_type: str
    expires_in: int = Field(description="Seconds")


@router.post("/token")
def exchange_key(payload: KeyExchange, request: Request, response: Response, sb: Supabase, auth: Annotated[Client, Depends(get_supabase, use_cache=False)]) -> Token:
    """Exchanges an API key for an access token, sent as a Bearer token to every other endpoint."""
    key = payload.api_key.get_secret_value()
    limits.visitor(request)
    limits.check(f"key:{key[:36]}", 30)
    response.headers["Cache-Control"] = "no-store"
    return Token(**keys.exchange(sb, auth, key))


@router.get("/tenants/{tenant_id}/api-keys")
def list_keys(tenant_id: UUID, admin: Admin, sb: Supabase):
    return call(sb, "iam", "list_api_keys", tenant_id, admin.user)


@router.post("/tenants/{tenant_id}/api-keys", status_code=201)
def create_key(tenant_id: UUID, payload: ApiKey, response: Response, admin: Admin, sb: Supabase) -> CreatedKey:
    response.headers["Cache-Control"] = "no-store"
    return CreatedKey(**keys.create(sb, tenant_id, admin.user, name=payload.name, roles=dump(payload.roles), expires_at=payload.expires_at.isoformat()))


@router.delete("/tenants/{tenant_id}/api-keys/{key_id}", status_code=204)
def revoke_key(tenant_id: UUID, key_id: UUID, admin: Admin, sb: Supabase):
    call(sb, "iam", "revoke_api_key", tenant_id, admin.user, id=str(key_id))


@router.get("/tenants/{tenant_id}/api-usage")
def company_usage(tenant_id: UUID, admin: Auditor, sb: Supabase, days: Days = 30):
    return call(sb, "platform", "tenant_usage", tenant_id, admin.user, days=days)


@router.get("/api-usage")
def platform_usage(admin: Operator, sb: Supabase, days: Days = 30):
    """Use of the API by every company. Figures only."""
    return sb.schema("platform").rpc("usage_overview", {"p_actor": admin.id, "p_days": days}).execute().data
