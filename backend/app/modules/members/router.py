from typing import Annotated, Literal
from uuid import UUID

from fastapi import APIRouter, Depends, Query
from pydantic import BaseModel, EmailStr

from ...auth import Supabase
from ...tenants import Access, call, require
from .service import invite_member

router = APIRouter(prefix="/v1/tenants/{tenant_id}", tags=["members"])
Admin = Annotated[Access, Depends(require("tenant_admin"))]


class MemberInvite(BaseModel):
    email: EmailStr
    role: str


class MemberUpdate(BaseModel):
    role: str
    status: Literal["active", "suspended", "revoked"]


@router.get("/members")
def list_members(tenant_id: UUID, admin: Admin, sb: Supabase):
    return call(sb, "iam", "list_members", tenant_id, admin.user)


@router.post("/members", status_code=202)
def invite(tenant_id: UUID, payload: MemberInvite, admin: Admin, sb: Supabase):
    return invite_member(sb, tenant_id, admin.user, payload.email, payload.role)


@router.put("/members/{member_id}", status_code=204)
def update_member(tenant_id: UUID, member_id: UUID, payload: MemberUpdate, admin: Admin, sb: Supabase):
    call(sb, "iam", "update_member", tenant_id, admin.user, id=str(member_id), role=payload.role, status=payload.status)


@router.get("/audit")
def list_audit_events(
    tenant_id: UUID, admin: Admin, sb: Supabase,
    offset: Annotated[int, Query(ge=0)] = 0, limit: Annotated[int, Query(ge=1, le=100)] = 50,
):
    rows = call(sb, "audit", "list_events", tenant_id, admin.user, offset=offset, limit=limit + 1)
    return {"items": rows[:limit], "has_more": len(rows) > limit}
