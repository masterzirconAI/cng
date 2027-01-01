from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends, Query
from pydantic import BaseModel, ConfigDict, EmailStr, StringConstraints

from ...auth import Operator, Supabase, User, is_operator, needs_two_factor
from ...tenants import Access, call, load_access, tenant_access, tenant_license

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
    profile = sb.schema("iam").table("profiles").select("full_name,phone").eq("user_id", user.id).execute().data
    return {
        "user": {"id": user.id, "email": user.email} | (profile[0] if profile else {"full_name": None, "phone": None}),
        "is_operator": operator,
        "operator_needs_two_factor": operator and needs_two_factor(sb, user),
        "memberships": companies,
    }


class Profile(BaseModel):
    model_config = ConfigDict(extra="forbid")
    full_name: Annotated[str, StringConstraints(strip_whitespace=True, max_length=120)] = ""
    phone: Annotated[str, StringConstraints(strip_whitespace=True, pattern=r"^[0-9+(). -]{0,30}$")] = ""


@router.put("/me/profile", status_code=204)
def save_profile(payload: Profile, user: User, sb: Supabase):
    """One's own name, shown to the members of one's companies, and telephone."""
    sb.schema("iam").rpc("save_profile", {"p_actor": user.id, "p_full_name": payload.full_name, "p_phone": payload.phone}).execute()


@router.get("/tenants/{tenant_id}/search")
def search(tenant_id: UUID, member: Annotated[Access, Depends(tenant_access)], sb: Supabase, q: Annotated[str, Query(min_length=2, max_length=100)]):
    """Customers, documents, suppliers, orders, leads, projects, employees and files whose name contains the text, among those the caller can read."""
    return {"items": call(sb, "core", "search", tenant_id, member.user, text=q)}


class AccountToUnlock(BaseModel):
    email: EmailStr


@router.post("/accounts/two-factor-reset", status_code=204)
def reset_two_factor(payload: AccountToUnlock, admin: Operator, sb: Supabase):
    """For a lost telephone, after checking who is asking. The person signs in with their password and sets it up again."""
    user = sb.schema("iam").rpc("account_to_unlock", {"p_actor": admin.id, "p_email": payload.email}).execute().data
    for factor in sb.auth.admin.mfa.list_factors({"user_id": user}):
        sb.auth.admin.mfa.delete_factor({"user_id": user, "id": factor.id})
