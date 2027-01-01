"""What the caller can do in one company: permissions, legal entities and licensed features."""
from dataclasses import dataclass, field
from typing import Annotated
from uuid import UUID

from fastapi import Depends, HTTPException
from supabase import Client

from .auth import TWO_FACTOR_SETUP, CurrentUser, Supabase, User


@dataclass(frozen=True)
class Access:
    tenant_id: UUID
    user: CurrentUser
    permissions: frozenset[str]  # for the whole company
    entities: dict[str, frozenset[str]] = field(default_factory=dict)  # for each entity the caller has access to

    def can(self, permission: str, entity_id: UUID | str) -> bool:
        return permission in self.entities.get(str(entity_id), ())

    def can_somewhere(self, permission: str) -> bool:
        return permission in self.permissions or any(permission in p for p in self.entities.values())


def tenant_access(tenant_id: UUID, user: User, sb: Supabase) -> Access:
    data = load_access(sb, tenant_id, user)
    if data is None:
        raise HTTPException(403, "Accès refusé.")
    if data["mfa_required"] and not user.two_factor:
        raise HTTPException(403, TWO_FACTOR_SETUP)
    return Access(tenant_id, user, frozenset(data["permissions"]), {e["id"]: frozenset(e["permissions"]) for e in data["entities"]})


def load_access(sb: Client, tenant_id: UUID | str, user: CurrentUser) -> dict | None:
    return call(sb, "iam", "access", tenant_id, user)


def tenant_license(sb: Client, tenant_id: UUID | str) -> dict | None:
    return sb.schema("licensing").rpc("tenant_license", {"p_tenant": str(tenant_id)}).execute().data


def require(permission: str, feature: str | None = None, everywhere: bool = False):
    """Dependency: a permission and, if given, a feature included in the company's package.

    By default the permission may cover a single entity: the operation must then check which one.
    With everywhere=True it must cover the whole company.
    """
    def check(access: Annotated[Access, Depends(tenant_access)], sb: Supabase) -> Access:
        if not (permission in access.permissions if everywhere else access.can_somewhere(permission)):
            raise HTTPException(403, "Accès refusé.")
        if feature:
            check_feature(sb, access, feature)
        return access
    check.permission, check.feature = permission, feature  # published in the OpenAPI contract
    return check


def require_feature(feature: str):
    """Dependency for operations whose permission depends on the data: the database checks it."""
    def check(access: Annotated[Access, Depends(tenant_access)], sb: Supabase) -> Access:
        check_feature(sb, access, feature)
        return access
    check.feature = feature
    return check


def check_feature(sb: Client, access: Access, feature: str) -> None:
    if feature not in (tenant_license(sb, access.tenant_id) or {"features": []})["features"]:
        raise HTTPException(403, "L'offre de votre entreprise ne comprend pas ce module, ou son abonnement n'est plus actif.")


PAGE = 1000  # Supabase cuts every answer there, without an error


def every(query) -> list[dict]:
    """All the rows of an ordered query. Its order must be complete, down to the id, or rows could be missed between two pages."""
    rows = []
    while True:
        page = query.range(len(rows), len(rows) + PAGE - 1).execute().data
        rows += page
        if len(page) < PAGE:
            return rows


def call(sb: Client, schema: str, function: str, tenant_id: UUID | str, actor: CurrentUser, **params):
    """Runs a database operation, which checks the actor's rights again."""
    args = {"p_tenant": str(tenant_id), "p_actor": actor.id} | {f"p_{k}": v for k, v in params.items()}
    return sb.schema(schema).rpc(function, args).execute().data
