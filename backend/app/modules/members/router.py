from typing import Annotated, Literal
from uuid import UUID

from fastapi import APIRouter, Depends, Query
from pydantic import BaseModel, EmailStr, Field, StringConstraints

from ...auth import Supabase
from ...tenants import Access, call, require
from .service import invite_member

router = APIRouter(prefix="/api/v1/tenants/{tenant_id}", tags=["members"])
Reader = Annotated[Access, Depends(require("users.read", everywhere=True))]
Admin = Annotated[Access, Depends(require("users.manage", everywhere=True))]
RoleAdmin = Annotated[Access, Depends(require("roles.manage", everywhere=True))]
Auditor = Annotated[Access, Depends(require("audit.read", everywhere=True))]


class RoleAssignment(BaseModel):
    role: str
    entity_id: UUID | None = None  # None: every entity of the company


Roles = Annotated[list[RoleAssignment], Field(min_length=1, max_length=50)]


class CustomRole(BaseModel):
    name: Annotated[str, StringConstraints(strip_whitespace=True, min_length=2, max_length=60)]
    permissions: Annotated[list[str], Field(min_length=1, max_length=200)]


class MemberInvite(BaseModel):
    email: EmailStr
    roles: Roles


class MemberUpdate(BaseModel):
    roles: Roles
    status: Literal["active", "suspended", "revoked"]


def dump(roles: list[RoleAssignment]) -> list[dict]:
    return [r.model_dump(mode="json") for r in roles]


@router.get("/members")
def list_members(tenant_id: UUID, admin: Reader, sb: Supabase):
    return call(sb, "iam", "list_members", tenant_id, admin.user)


@router.post("/members", status_code=202)
def invite(tenant_id: UUID, payload: MemberInvite, admin: Admin, sb: Supabase):
    return invite_member(sb, tenant_id, admin.user, payload.email, dump(payload.roles))


@router.put("/members/{member_id}", status_code=204)
def update_member(tenant_id: UUID, member_id: UUID, payload: MemberUpdate, admin: Admin, sb: Supabase):
    call(sb, "iam", "update_member", tenant_id, admin.user, id=str(member_id), roles=dump(payload.roles), status=payload.status)


@router.get("/roles")
def list_roles(tenant_id: UUID, admin: Reader, sb: Supabase):
    return call(sb, "iam", "list_roles", tenant_id, admin.user)


@router.post("/roles", status_code=201)
def create_role(tenant_id: UUID, payload: CustomRole, admin: RoleAdmin, sb: Supabase):
    return {"id": call(sb, "iam", "save_role", tenant_id, admin.user, id=None, **payload.model_dump())}


@router.put("/roles/{role_id}")
def update_role(tenant_id: UUID, role_id: UUID, payload: CustomRole, admin: RoleAdmin, sb: Supabase):
    return {"id": call(sb, "iam", "save_role", tenant_id, admin.user, id=str(role_id), **payload.model_dump())}


@router.delete("/roles/{role_id}", status_code=204)
def delete_role(tenant_id: UUID, role_id: UUID, admin: RoleAdmin, sb: Supabase):
    call(sb, "iam", "delete_role", tenant_id, admin.user, id=str(role_id))


@router.get("/audit")
def list_audit_events(
    tenant_id: UUID, admin: Auditor, sb: Supabase,
    offset: Annotated[int, Query(ge=0)] = 0, limit: Annotated[int, Query(ge=1, le=100)] = 50,
):
    rows = call(sb, "audit", "list_events", tenant_id, admin.user, offset=offset, limit=limit + 1)
    return {"items": rows[:limit], "has_more": len(rows) > limit}
