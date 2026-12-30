"""The caller's position in one company: role and licensed features."""
from dataclasses import dataclass
from typing import Annotated
from uuid import UUID

from fastapi import Depends, HTTPException
from supabase import Client

from .auth import OPEN_TENANT, CurrentUser, Supabase, User


@dataclass(frozen=True)
class Access:
    tenant_id: UUID
    user: CurrentUser
    role: str


def tenant_access(tenant_id: UUID, user: User, sb: Supabase) -> Access:
    rows = (
        sb.schema("iam").table("tenant_memberships").select("role_code")
        .eq("tenant_id", str(tenant_id)).eq("user_id", user.id).eq("status", "active").limit(1).execute().data
    )
    is_open = sb.schema("platform").table("tenants").select("id").eq("id", str(tenant_id)).in_("status", OPEN_TENANT).execute().data
    if not rows or not is_open:
        raise HTTPException(403, "Accès refusé.")
    return Access(tenant_id, user, rows[0]["role_code"])


def tenant_license(sb: Client, tenant_id: UUID | str) -> dict | None:
    return sb.schema("licensing").rpc("tenant_license", {"p_tenant": str(tenant_id)}).execute().data


def require(*roles: str, feature: str | None = None):
    """Dependency: one of the roles and, if given, a feature included in the company's package."""
    def check(access: Annotated[Access, Depends(tenant_access)], sb: Supabase) -> Access:
        if access.role not in roles:
            raise HTTPException(403, "Accès refusé.")
        if feature and feature not in (tenant_license(sb, access.tenant_id) or {"features": []})["features"]:
            raise HTTPException(403, "L'offre de votre entreprise ne comprend pas ce module, ou son abonnement n'est plus actif.")
        return access
    return check


def call(sb: Client, schema: str, function: str, tenant_id: UUID, actor: CurrentUser, **params):
    """Runs a database operation, which checks the actor's rights again."""
    args = {"p_tenant": str(tenant_id), "p_actor": actor.id} | {f"p_{k}": v for k, v in params.items()}
    return sb.schema(schema).rpc(function, args).execute().data
