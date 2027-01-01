from uuid import UUID

from fastapi import APIRouter, HTTPException
from supabase import PostgrestAPIError

from ...auth import Operator, Supabase
from ...config import get_settings
from ...tenants import every
from ..members.service import invite_member
from .schemas import AdminInvite, ReadingSettings, TenantCreate, TenantUpdate

router = APIRouter(prefix="/api/v1", tags=["platform"])


@router.get("/packages")
def list_packages(_: Operator, sb: Supabase):
    return {"items": sb.schema("licensing").table("packages")
            .select("id,code,name,max_users,feature_flags,is_active")
            .eq("is_active", True).order("code").execute().data}


@router.get("/tenants")
def list_tenants(_: Operator, sb: Supabase):
    tenants = every(sb.schema("platform").table("tenants").select("id,legal_name,slug,status,country_code,created_at").order("created_at", desc=True).order("id"))
    subscriptions = every(sb.schema("licensing").table("subscriptions").select("tenant_id,packages(code)").order("tenant_id"))
    packages = {s["tenant_id"]: s["packages"]["code"] for s in subscriptions}
    return {"items": [t | {"package_code": packages.get(t["id"])} for t in tenants]}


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


@router.put("/tenants/{tenant_id}", status_code=204)
def update_tenant(tenant_id: UUID, payload: TenantUpdate, admin: Operator, sb: Supabase):
    sb.schema("platform").rpc("update_tenant", {
        "p_actor": admin.id, "p_tenant": str(tenant_id), "p_status": payload.status, "p_package_code": payload.package_code,
    }).execute()


@router.post("/tenants/{tenant_id}/invite-admin", status_code=202)
def invite_tenant_admin(tenant_id: UUID, payload: AdminInvite, admin: Operator, sb: Supabase):
    return invite_member(sb, tenant_id, admin, payload.email, [{"role": "tenant_admin", "entity_id": None}])


@router.get("/document-reading")
def monitor_reading(admin: Operator, sb: Supabase):
    """Automatic reading of documents across the platform: settings, queue and quality. Figures only."""
    return sb.schema("documents").rpc("reading_monitor", {"p_actor": admin.id}).execute().data


@router.put("/document-reading", status_code=204)
def configure_reading(payload: ReadingSettings, admin: Operator, sb: Supabase):
    sb.schema("documents").rpc("save_reading_settings", {"p_actor": admin.id, "p_data": payload.model_dump()}).execute()


@router.get("/backups")
def list_backups(admin: Operator, sb: Supabase):
    """The last twenty. `configured` is false while the server has no folder or no database address for them."""
    settings = get_settings()
    return {"configured": bool(settings.backup_root and settings.backup_database_url.get_secret_value()), "items": sb.schema("core").rpc("list_backups", {"p_actor": admin.id}).execute().data}


@router.post("/backups", status_code=202)
def request_backup(admin: Operator, sb: Supabase):
    """The worker makes it within a minute."""
    settings = get_settings()
    if not (settings.backup_root and settings.backup_database_url.get_secret_value()):
        raise HTTPException(422, "Le serveur n'a pas encore de dossier ou d'adresse de base pour les sauvegardes.")
    sb.schema("core").rpc("request_backup", {"p_actor": admin.id}).execute()
