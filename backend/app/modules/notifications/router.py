from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends
from pydantic import BaseModel, Field

from ...auth import Supabase
from ...tenants import Access, call, tenant_access

router = APIRouter(prefix="/api/v1/tenants/{tenant_id}/notifications", tags=["notifications"])
Member = Annotated[Access, Depends(tenant_access)]


class Read(BaseModel):
    ids: Annotated[list[int], Field(max_length=100)] | None = Field(None, description="Nothing: all of them")


class NotificationSettings(BaseModel):
    email: bool


@router.get("")
def list_notifications(tenant_id: UUID, member: Member, sb: Supabase):
    """The caller's own notifications, the last 100."""
    return call(sb, "core", "list_notifications", tenant_id, member.user)


@router.post("/read", status_code=204)
def mark_read(tenant_id: UUID, payload: Read, member: Member, sb: Supabase):
    call(sb, "core", "read_notifications", tenant_id, member.user, ids=payload.ids)


@router.put("/settings", status_code=204)
def save_settings(tenant_id: UUID, payload: NotificationSettings, member: Member, sb: Supabase):
    """E-mail for what stays unread. The choice applies to every company of the caller."""
    call(sb, "core", "save_notification_settings", tenant_id, member.user, email=payload.email)
