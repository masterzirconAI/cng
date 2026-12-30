"""Authentication (Supabase Auth) and authorization dependencies.

The service-role key bypasses Row Level Security, so every route using it must
check the caller through one of the dependencies below.
"""
from dataclasses import dataclass
from typing import Annotated

from fastapi import Depends, HTTPException, Request
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from supabase import AuthApiError, Client, ClientOptions, create_client

from . import limits, platform_settings
from .config import get_settings


@dataclass(frozen=True)
class CurrentUser:
    id: str
    email: str | None


def get_supabase(request: Request) -> Client:
    settings = get_settings()
    if not settings.configured:
        raise HTTPException(503, "Supabase server configuration is missing")
    # One client per request: the client holds mutable auth state.
    # The request id reaches the database, which records it in the audit log.
    options = ClientOptions(headers={"X-Request-ID": request.state.request_id})
    return create_client(settings.supabase_url, settings.supabase_service_role_key, options)


Supabase = Annotated[Client, Depends(get_supabase)]


session_token = HTTPBearer(auto_error=False, bearerFormat="JWT", description="Access token of a Supabase Auth session")


def bearer_token(credentials: Annotated[HTTPAuthorizationCredentials | None, Depends(session_token)]) -> str:
    if not credentials or not credentials.credentials.strip():
        raise HTTPException(401, "Bearer token required")
    return credentials.credentials.strip()


# The token is checked before the Supabase client is built.
def current_user(request: Request, token: Annotated[str, Depends(bearer_token)], sb: Supabase) -> CurrentUser:
    try:
        response = sb.auth.get_user(token)
    except AuthApiError as exc:
        # Only a refusal of the token is a 401; an outage must not look like one.
        if exc.status in (400, 401, 403, 404):
            raise HTTPException(401, "Invalid session") from exc
        raise HTTPException(503, "Authentication service unavailable") from exc
    if not response or not response.user:
        raise HTTPException(401, "Invalid session")
    request.state.user_id = response.user.id  # for the usage figures
    limits.check(response.user.id, platform_settings.load(sb).get("api.requests_per_minute", 600))
    return CurrentUser(id=response.user.id, email=response.user.email)


User = Annotated[CurrentUser, Depends(current_user)]


def is_operator(sb: Client, user_id: str) -> bool:
    return bool(
        sb.schema("platform").table("pilot_operators").select("user_id")
        .eq("user_id", user_id).eq("is_active", True).limit(1).execute().data
    )


def require_operator(user: User, sb: Supabase) -> CurrentUser:
    if not is_operator(sb, user.id):
        raise HTTPException(403, "Pilot operator access required")
    return user


Operator = Annotated[CurrentUser, Depends(require_operator)]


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
