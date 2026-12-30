from uuid import UUID

from fastapi import HTTPException
from supabase import AuthApiError, Client

from ...auth import CurrentUser
from ...tenants import call


def invite_member(sb: Client, tenant_id: UUID, actor: CurrentUser, email: str, roles: list[dict]) -> dict:
    """Sends the Supabase invitation, or adds the person directly if they already have an account."""
    call(sb, "iam", "check_new_member", tenant_id, actor, roles=roles)  # before any email is sent
    try:
        user_id = sb.auth.admin.invite_user_by_email(email).user.id
    except AuthApiError as exc:
        if exc.code != "email_exists":
            raise HTTPException(502, "L'invitation n'a pas pu être envoyée. Vérifiez l'envoi d'e-mails dans Supabase.") from exc
        user_id = sb.schema("iam").rpc("user_id_by_email", {"p_email": email}).execute().data
        if not user_id:
            raise HTTPException(409, "Ce compte ne peut pas être ajouté.") from exc
    return {"status": call(sb, "iam", "add_member", tenant_id, actor, user=user_id, roles=roles), "email": email}
