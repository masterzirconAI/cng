import os
from typing import Annotated
from fastapi import Depends, FastAPI, Header, HTTPException, status
from fastapi.middleware.cors import CORSMiddleware
from supabase import Client, create_client
from .schemas import TenantProvisionRequest, InviteTenantAdminRequest

app = FastAPI(title="CNG Tenant Service", version="0.2.0")
app.add_middleware(CORSMiddleware, allow_origins=os.getenv("CORS_ORIGINS", "http://localhost:5173").split(","), allow_credentials=True, allow_methods=["GET","POST","OPTIONS"], allow_headers=["Authorization","Content-Type"])

def get_supabase() -> Client:
    url, key = os.getenv("SUPABASE_URL"), os.getenv("SUPABASE_SERVICE_ROLE_KEY")
    if not url or not key:
        raise HTTPException(status_code=503, detail="Supabase server configuration is missing")
    return create_client(url, key)

async def require_pilot_operator(authorization: Annotated[str | None, Header()] = None) -> dict:
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="Bearer token required")
    token = authorization.removeprefix("Bearer ").strip()
    if not token:
        raise HTTPException(status_code=401, detail="Invalid bearer token")
    try:
        sb = get_supabase()
        user_response = sb.auth.get_user(token)
        user = user_response.user
        if not user:
            raise HTTPException(status_code=401, detail="Invalid session")
        operator = sb.schema("pilot").table("platform_operators").select("role,is_active").eq("user_id", user.id).maybe_single().execute().data
        if not operator or not operator.get("is_active"):
            raise HTTPException(status_code=403, detail="Pilot operator access required")
        return {"id": user.id, "email": user.email, "role": operator["role"], "supabase": sb}
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(status_code=401, detail="Session validation failed") from exc

Pilot = Annotated[dict, Depends(require_pilot_operator)]

@app.get("/health")
def health(): return {"status":"ok","service":"tenant-service"}

@app.get("/ready")
def ready():
    configured = bool(os.getenv("SUPABASE_URL") and os.getenv("SUPABASE_SERVICE_ROLE_KEY"))
    return {"status":"ready" if configured else "not_configured","service":"tenant-service"}


@app.get("/v1/me")
async def current_user(authorization: Annotated[str | None, Header()] = None):
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="Bearer token required")
    token = authorization.removeprefix("Bearer ").strip()
    try:
        sb = get_supabase()
        response = sb.auth.get_user(token)
        user = response.user
        if not user:
            raise HTTPException(status_code=401, detail="Invalid session")
        memberships = sb.schema("iam").table("tenant_memberships").select("tenant_id,role,status,created_at").eq("user_id", user.id).execute().data or []
        items = []
        for membership in memberships:
            tenant = sb.schema("pilot").table("tenants").select("id,legal_name,slug,status,country_code").eq("id", membership["tenant_id"]).maybe_single().execute().data
            if tenant:
                items.append({"tenant": tenant, "role": membership["role"], "membership_status": membership["status"]})
        return {"user": {"id": user.id, "email": user.email}, "memberships": items}
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(status_code=401, detail="Session validation failed") from exc

@app.get("/v1/packages")
def list_packages(pilot: Pilot):
    result = pilot["supabase"].schema("licensing").table("packages").select("id,code,name,max_users,feature_flags,is_active").eq("is_active", True).order("code").execute()
    return {"items": result.data or []}

@app.get("/v1/tenants")
def list_tenants(pilot: Pilot):
    result = pilot["supabase"].schema("pilot").table("tenants").select("id,legal_name,slug,status,country_code,created_at").order("created_at", desc=True).execute()
    return {"items": result.data or []}

@app.post("/v1/tenants", status_code=status.HTTP_201_CREATED)
def create_tenant(payload: TenantProvisionRequest, pilot: Pilot):
    try:
        result = pilot["supabase"].rpc("pilot_create_tenant", {
            "p_actor_id": pilot["id"], "p_legal_name": payload.legal_name.strip(), "p_slug": payload.slug,
            "p_package_code": payload.package_code, "p_country_code": payload.country_code.upper()
        }).execute()
        return {"id": result.data, "status": "active", "message": "Tenant created and package assigned"}
    except Exception as exc:
        message = str(exc)
        if "duplicate" in message.lower() or "23505" in message:
            raise HTTPException(status_code=409, detail="This tenant slug already exists") from exc
        if "not_authorized" in message or "42501" in message:
            raise HTTPException(status_code=403, detail="Pilot authorization failed") from exc
        if "package_not_found" in message:
            raise HTTPException(status_code=422, detail="Selected package is unavailable") from exc
        raise HTTPException(status_code=400, detail="Tenant provisioning failed") from exc

@app.post("/v1/tenants/{tenant_id}/invite-admin", status_code=status.HTTP_202_ACCEPTED)
def invite_tenant_admin(tenant_id: str, payload: InviteTenantAdminRequest, pilot: Pilot):
    sb = pilot["supabase"]
    tenant = sb.schema("pilot").table("tenants").select("id,legal_name,status").eq("id", tenant_id).maybe_single().execute().data
    if not tenant:
        raise HTTPException(status_code=404, detail="Tenant not found")
    if tenant["status"] != "active":
        raise HTTPException(status_code=409, detail="Tenant is not active")
    try:
        invited = sb.auth.admin.invite_user_by_email(payload.email, options={"data": {"cng_tenant_id": tenant_id, "cng_role": "tenant_admin"}})
        user = invited.user
        if not user:
            raise RuntimeError("Supabase did not return invited user")
        sb.schema("iam").table("tenant_memberships").upsert({"tenant_id": tenant_id, "user_id": user.id, "role": "tenant_admin", "status": "invited"}, on_conflict="tenant_id,user_id").execute()
        sb.schema("audit").table("events").insert({"tenant_id": tenant_id, "actor_user_id": pilot["id"], "action": "tenant.admin_invited", "resource_type": "tenant_membership", "resource_id": user.id, "metadata": {"email": payload.email}}).execute()
        return {"status": "invited", "email": payload.email, "tenant_id": tenant_id, "message": "Invitation submitted to Supabase Auth email delivery"}
    except Exception as exc:
        raise HTTPException(status_code=400, detail="Invitation could not be sent. Check Supabase Auth email configuration and membership constraints.") from exc
