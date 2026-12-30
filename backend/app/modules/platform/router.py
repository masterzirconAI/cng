from uuid import UUID

from fastapi import APIRouter, HTTPException
from supabase import AuthApiError, PostgrestAPIError

from ...auth import OPEN_TENANT, Operator, Supabase
from .schemas import AdminInvite, TenantCreate

router = APIRouter(prefix="/v1", tags=["platform"])


@router.get("/packages")
def list_packages(_: Operator, sb: Supabase):
    return {"items": sb.schema("licensing").table("packages")
            .select("id,code,name,max_users,feature_flags,is_active")
            .eq("is_active", True).order("code").execute().data}


@router.get("/tenants")
def list_tenants(_: Operator, sb: Supabase):
    return {"items": sb.schema("platform").table("tenants")
            .select("id,legal_name,slug,status,country_code,created_at")
            .order("created_at", desc=True).execute().data}


@router.post("/tenants", status_code=201)
def create_tenant(payload: TenantCreate, admin: Operator, sb: Supabase):
    try:
        result = sb.schema("platform").rpc("create_tenant", {
            "p_actor_id": admin.id,
            "p_legal_name": payload.legal_name.strip(),
            "p_slug": payload.slug,
            "p_package_code": payload.package_code,
            "p_country_code": payload.country_code.upper(),
        }).execute()
    except PostgrestAPIError as exc:
        if exc.code == "23505":
            raise HTTPException(409, "This tenant slug already exists") from exc
        if exc.code == "42501":
            raise HTTPException(403, "Pilot authorization failed") from exc
        if exc.code == "22023":
            raise HTTPException(422, "Invalid tenant data or unavailable package") from exc
        raise
    return {"id": result.data, "status": "active"}


@router.post("/tenants/{tenant_id}/invite-admin", status_code=202)
def invite_tenant_admin(tenant_id: UUID, payload: AdminInvite, admin: Operator, sb: Supabase):
    tid = str(tenant_id)
    tenants = sb.schema("platform").table("tenants").select("status").eq("id", tid).limit(1).execute().data
    if not tenants:
        raise HTTPException(404, "Tenant not found")
    if tenants[0]["status"] not in OPEN_TENANT:
        raise HTTPException(409, "Tenant is not active")
    try:
        user = sb.auth.admin.invite_user_by_email(payload.email).user
    except AuthApiError as exc:
        if exc.code == "email_exists":
            raise HTTPException(409, "This email already has an account") from exc
        raise HTTPException(502, "Invitation could not be sent. Check the Supabase Auth email settings.") from exc
    sb.schema("iam").table("tenant_memberships").upsert(
        {"tenant_id": tid, "user_id": user.id, "role_code": "tenant_admin", "status": "invited"},
        on_conflict="tenant_id,user_id",
    ).execute()
    sb.schema("audit").table("events").insert({
        "tenant_id": tid, "actor_user_id": admin.id, "action": "tenant.admin_invited",
        "resource_type": "tenant_membership", "resource_id": user.id,
        "metadata": {"email": payload.email},
    }).execute()
    return {"status": "invited", "email": payload.email}
