from fastapi import APIRouter
from pydantic import BaseModel, EmailStr

from ...auth import Operator, Supabase, User, is_operator, needs_two_factor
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
    operator, companies = is_operator(sb, user.id), []
    for m in memberships:
        if m["tenant_id"] in tenants:
            access = load_access(sb, m["tenant_id"], user)
            closed = bool(access and access.pop("mfa_required") and not user.two_factor)
            companies.append({
                "tenant": tenants[m["tenant_id"]], "membership_status": m["status"],
                # null when the membership or the company is not active, or until a second factor is used
                "access": None if closed else access, "needs_two_factor": closed,
                "features": (tenant_license(sb, m["tenant_id"]) or {"features": []})["features"],
            })
    return {
        "user": {"id": user.id, "email": user.email},
        "is_operator": operator,
        "operator_needs_two_factor": operator and needs_two_factor(sb, user),
        "memberships": companies,
    }


class AccountToUnlock(BaseModel):
    email: EmailStr


@router.post("/accounts/two-factor-reset", status_code=204)
def reset_two_factor(payload: AccountToUnlock, admin: Operator, sb: Supabase):
    """For a lost telephone, after checking who is asking. The person signs in with their password and sets it up again."""
    user = sb.schema("iam").rpc("account_to_unlock", {"p_actor": admin.id, "p_email": payload.email}).execute().data
    for factor in sb.auth.admin.mfa.list_factors({"user_id": user}):
        sb.auth.admin.mfa.delete_factor({"user_id": user, "id": factor.id})
