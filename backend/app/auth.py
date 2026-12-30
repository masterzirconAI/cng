"""Authentication (Supabase Auth) and authorization dependencies.

The service-role key bypasses Row Level Security, so every route using it must
check the caller through one of the dependencies below.
"""
from dataclasses import dataclass
from typing import Annotated

from fastapi import Depends, Header, HTTPException
from supabase import AuthApiError, Client, create_client

from .config import get_settings


@dataclass(frozen=True)
class CurrentUser:
    id: str
    email: str | None


def get_supabase() -> Client:
    settings = get_settings()
    if not settings.configured:
        raise HTTPException(503, "Supabase server configuration is missing")
    # One client per request: the client holds mutable auth state.
    return create_client(settings.supabase_url, settings.supabase_service_role_key)


Supabase = Annotated[Client, Depends(get_supabase)]


def bearer_token(authorization: Annotated[str | None, Header()] = None) -> str:
    scheme, _, token = (authorization or "").partition(" ")
    if scheme.lower() != "bearer" or not token.strip():
        raise HTTPException(401, "Bearer token required")
    return token.strip()


# The token is checked before the Supabase client is built.
def current_user(token: Annotated[str, Depends(bearer_token)], sb: Supabase) -> CurrentUser:
    try:
        response = sb.auth.get_user(token)
    except AuthApiError as exc:
        # Only a refusal of the token is a 401; an outage must not look like one.
        if exc.status in (400, 401, 403, 404):
            raise HTTPException(401, "Invalid session") from exc
        raise HTTPException(503, "Authentication service unavailable") from exc
    if not response or not response.user:
        raise HTTPException(401, "Invalid session")
    return CurrentUser(id=response.user.id, email=response.user.email)


User = Annotated[CurrentUser, Depends(current_user)]


def platform_role(sb: Client, user_id: str) -> str | None:
    rows = (
        sb.schema("pilot").table("platform_operators").select("role")
        .eq("user_id", user_id).eq("is_active", True).limit(1).execute().data
    )
    return rows[0]["role"] if rows else None


def require_operator(user: User, sb: Supabase) -> CurrentUser:
    if platform_role(sb, user.id) is None:
        raise HTTPException(403, "Pilot operator access required")
    return user


def require_platform_admin(user: User, sb: Supabase) -> CurrentUser:
    if platform_role(sb, user.id) != "pilot_admin":
        raise HTTPException(403, "Pilot administrator access required")
    return user


Operator = Annotated[CurrentUser, Depends(require_operator)]
PlatformAdmin = Annotated[CurrentUser, Depends(require_platform_admin)]


def get_user_db(
    token: Annotated[str, Depends(bearer_token)],
    _: User,
    # A separate client: the service-role one must not be switched to the user's token.
    client: Annotated[Client, Depends(get_supabase, use_cache=False)],
) -> Client:
    """Database access with the caller's own rights: Row Level Security applies."""
    client.postgrest.auth(token)
    return client


UserDb = Annotated[Client, Depends(get_user_db)]
