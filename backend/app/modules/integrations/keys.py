"""API keys: technical accounts of Supabase Auth, exchanged for a one hour access token."""
import re
import secrets
from uuid import UUID, uuid4

from fastapi import HTTPException
from supabase import AuthApiError, Client

from ...auth import CurrentUser
from ...tenants import call

KEY = re.compile(r"cng_([0-9a-f]{32})_([A-Za-z0-9_-]{43})")


def account(public: str) -> str:
    return f"{public}@api-keys.cng.invalid"  # .invalid can never receive an e-mail


def create(sb: Client, tenant_id: UUID, actor: CurrentUser, **data) -> dict:
    call(sb, "iam", "check_new_api_key", tenant_id, actor, **data)
    public, secret = uuid4().hex, secrets.token_urlsafe(32)
    user = sb.auth.admin.create_user({"email": account(public), "password": secret, "email_confirm": True}).user
    try:
        call(sb, "iam", "add_api_key", tenant_id, actor, user=user.id, **data)
    except Exception:
        sb.auth.admin.delete_user(user.id)
        raise
    return {"id": user.id, "key": f"cng_{public}_{secret}"}


def exchange(sb: Client, auth: Client, key: str) -> dict:
    """`auth` is a separate client: signing in switches its rights to those of the key."""
    refused = HTTPException(401, "Clé d'API refusée.")
    match = KEY.fullmatch(key)
    if not match:
        raise refused
    try:
        session = auth.auth.sign_in_with_password({"email": account(match[1]), "password": match[2]}).session
    except AuthApiError as exc:
        if exc.status in (400, 401, 403, 404):
            raise refused from exc
        raise HTTPException(503, "Authentication service unavailable") from exc
    if not sb.schema("iam").rpc("use_api_key", {"p_user": session.user.id}).execute().data:
        raise refused
    return {"access_token": session.access_token, "token_type": "bearer", "expires_in": session.expires_in}
