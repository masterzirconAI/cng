from fastapi import APIRouter

from ...auth import Supabase, User, platform_role

router = APIRouter(prefix="/v1", tags=["accounts"])


@router.get("/me")
def me(user: User, sb: Supabase):
    memberships = (
        sb.schema("iam").table("tenant_memberships").select("tenant_id,role,status")
        .eq("user_id", user.id).order("created_at").execute().data
    )
    tenants = {}
    if memberships:
        rows = (
            sb.schema("pilot").table("tenants").select("id,legal_name,slug,status,country_code")
            .in_("id", [m["tenant_id"] for m in memberships]).execute().data
        )
        tenants = {row["id"]: row for row in rows}
    return {
        "user": {"id": user.id, "email": user.email},
        "platform_role": platform_role(sb, user.id),
        "memberships": [
            {"tenant": tenants[m["tenant_id"]], "role": m["role"], "membership_status": m["status"]}
            for m in memberships if m["tenant_id"] in tenants
        ],
    }
