"""Authentication (Supabase Auth) and authorization dependencies.

The service-role key bypasses Row Level Security, so every route using it must
check the caller through one of the dependencies below.
"""
import base64
import json
from dataclasses import dataclass
from typing import Annotated

from fastapi import Depends, HTTPException, Request
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from supabase import AuthApiError, AuthError, Client, ClientOptions, create_client

from . import limits, platform_settings
from .config import get_settings


@dataclass(frozen=True)
class CurrentUser:
    id: str
    email: str | None
    two_factor: bool = False  # this session used a second factor


def get_supabase(request: Request) -> Client:
    settings = get_settings()
    if not settings.configured:
        raise HTTPException(503, "Supabase server configuration is missing")
    # One client per request: the client holds mutable auth state.
    # The request id reaches the database, which records it in the audit log.
    options = ClientOptions(headers={"X-Request-ID": request.state.request_id})
    return create_client(settings.supabase_url, settings.supabase_service_role_key, options)


Supabase = Annotated[Client, Depends(get_supabase)]


TWO_FACTOR = "Entrez le code de votre application d'authentification pour continuer."
TWO_FACTOR_SETUP = "La double authentification est obligatoire ici. Activez-la dans Mon compte."


def assurance(token: str) -> str | None:
    """The level written in a token that Supabase Auth has already accepted."""
    payload = token.split(".")[1]
    return json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4))).get("aal")


session_token = HTTPBearer(auto_error=False, bearerFormat="JWT", description="Access token of a Supabase Auth session")


def bearer_token(credentials: Annotated[HTTPAuthorizationCredentials | None, Depends(session_token)]) -> str:
    if not credentials or not credentials.credentials.strip():
        raise HTTPException(401, "Bearer token required")
    return credentials.credentials.strip()


# The token is checked before the Supabase client is built.
def current_user(request: Request, token: Annotated[str, Depends(bearer_token)], sb: Supabase) -> CurrentUser:
    refused = f"refused:{limits.address(request)}"
    limits.reached(refused, get_settings().requests_per_address)  # someone trying tokens no longer reaches Supabase Auth
    try:
        response = sb.auth.get_user(token)
    except AuthApiError as exc:
        # Only a refusal of the token is a 401; an outage must not look like one.
        if exc.status in (400, 401, 403, 404):
            limits.check(refused, get_settings().requests_per_address)
            raise HTTPException(401, "Invalid session") from exc
        raise HTTPException(503, "Authentication service unavailable") from exc
    except AuthError as exc:  # no answer at all
        raise HTTPException(503, "Authentication service unavailable") from exc
    if not response or not response.user:
        raise HTTPException(401, "Invalid session")
    two_factor = assurance(token) == "aal2"
    if not two_factor and any(f.status == "verified" for f in response.user.factors or []):
        raise HTTPException(403, TWO_FACTOR)
    request.state.user_id = response.user.id  # for the usage figures
    limits.check(response.user.id, platform_settings.load(sb).get("api.requests_per_minute", 600))
    return CurrentUser(id=response.user.id, email=response.user.email, two_factor=two_factor)


User = Annotated[CurrentUser, Depends(current_user)]


def is_operator(sb: Client, user_id: str) -> bool:
    return bool(
        sb.schema("platform").table("pilot_operators").select("user_id")
        .eq("user_id", user_id).eq("is_active", True).limit(1).execute().data
    )


def needs_two_factor(sb: Client, user: CurrentUser) -> bool:
    """For the operators of CNG. Companies have their own setting."""
    return not user.two_factor and bool(platform_settings.load(sb).get("security.mfa_operators"))


def require_operator(user: User, sb: Supabase) -> CurrentUser:
    if not is_operator(sb, user.id):
        raise HTTPException(403, "Pilot operator access required")
    if needs_two_factor(sb, user):
        raise HTTPException(403, TWO_FACTOR_SETUP)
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
