from fastapi import APIRouter

from ...auth import Supabase, User, is_operator
from ...tenants import load_access, tenant_license

router = APIRouter(prefix="/api/v1", tags=["accounts"])


@router.get("/me")
def me(user: User, sb: Supabase):
    memberships = (
        sb.schema("iam").table("tenant_memberships").select("tenant_id,status")
        .eq("user_id", user.id).order("created_at").execute().data
    )
    tenants = {}
    if memberships:
        rows = (
            sb.schema("platform").table("tenants").select("id,legal_name,slug,status,country_code")
            .in_("id", [m["tenant_id"] for m in memberships]).execute().data
        )
        tenants = {row["id"]: row for row in rows}
    return {
        "user": {"id": user.id, "email": user.email},
        "is_operator": is_operator(sb, user.id),
        "memberships": [
            {"tenant": tenants[m["tenant_id"]], "membership_status": m["status"],
             # null when the membership or the company is not active
             "access": load_access(sb, m["tenant_id"], user),
             "features": (tenant_license(sb, m["tenant_id"]) or {"features": []})["features"]}
            for m in memberships if m["tenant_id"] in tenants
        ],
    }
