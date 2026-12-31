"""Colleagues who read, comment on or approve a document, and guests who read it through a link."""
import hashlib
import logging
import secrets
from datetime import date
from typing import Annotated, Literal
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, Response
from pydantic import BaseModel, EmailStr, Field, SecretStr, StringConstraints

from ... import limits, mail, platform_settings
from ...auth import Supabase
from ...config import get_settings
from ...tenants import call
from .router import Member, Writer
from .service import fetch, send
from .viewing import count_pages, page_picture

log = logging.getLogger("cng.sharing")
router = APIRouter(prefix="/api/v1/tenants/{tenant_id}/documents/{document_id}", tags=["document sharing"])
guests = APIRouter(prefix="/api/v1/shared", tags=["guests"], dependencies=[Depends(limits.visitor)])
Text = Annotated[str, StringConstraints(strip_whitespace=True, max_length=2000)]


class Share(BaseModel):
    access: Literal["read", "edit"] | None = Field(description="`edit` allows new versions. Null takes the document back")


class Comment(BaseModel):
    body: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=2000)]


class ApprovalRequest(BaseModel):
    approver_ids: Annotated[list[UUID], Field(min_length=1, max_length=20)]
    message: Text = ""
    due_on: date | None = None


class ApprovalDecision(BaseModel):
    approved: bool
    comment: Text = ""  # required for a refusal


class GuestLink(BaseModel):
    email: EmailStr
    days: Annotated[int, Field(ge=1, le=365)]
    can_download: bool = False
    with_code: bool = False
    send_email: bool = Field(True, description="Send the link, never the code, when the platform sends e-mails")


class CreatedLink(BaseModel):
    id: UUID
    token: str = Field(description="Shown only once. The page is `/shared#<token>` in the web application")
    code: str | None = Field(description="To give by another way than the link")
    emailed: bool


@router.get("/collaboration")
def get_collaboration(tenant_id: UUID, document_id: UUID, member: Member, sb: Supabase):
    """Comments, approvals, readers and guests of a document, and what the caller may do."""
    return call(sb, "documents", "get_collaboration", tenant_id, member.user, id=str(document_id)) | {"mail": bool(platform_settings.load(sb).get("mail.enabled"))}


@router.put("/readers/{user_id}", status_code=204)
def set_reader(tenant_id: UUID, document_id: UUID, user_id: UUID, payload: Share, member: Writer, sb: Supabase):
    """Lets a colleague read this document or add versions to it, whatever their role. They are told, with a link."""
    call(sb, "documents", "set_reader", tenant_id, member.user, id=str(document_id), user=str(user_id), access=payload.access)


@router.post("/comments", status_code=201)
def add_comment(tenant_id: UUID, document_id: UUID, payload: Comment, member: Writer, sb: Supabase):
    """Needs the `document_collaboration` licence."""
    return {"id": call(sb, "documents", "add_comment", tenant_id, member.user, id=str(document_id), body=payload.body)}


@router.delete("/comments/{comment_id}", status_code=204)
def delete_comment(tenant_id: UUID, document_id: UUID, comment_id: UUID, member: Writer, sb: Supabase):
    call(sb, "documents", "delete_comment", tenant_id, member.user, id=str(document_id), comment=str(comment_id))


@router.post("/approvals", status_code=204)
def request_approval(tenant_id: UUID, document_id: UUID, payload: ApprovalRequest, member: Writer, sb: Supabase):
    """Asks colleagues to approve the current version. Both sides need the `document_collaboration` licence."""
    data = payload.model_dump(mode="json")
    call(sb, "documents", "request_approval", tenant_id, member.user, id=str(document_id), approvers=data["approver_ids"], message=payload.message, due_on=data["due_on"])


@router.post("/approvals/{approval_id}/decision", status_code=204)
def decide_approval(tenant_id: UUID, document_id: UUID, approval_id: UUID, payload: ApprovalDecision, member: Writer, sb: Supabase):
    call(sb, "documents", "decide_approval", tenant_id, member.user, id=str(document_id), approval=str(approval_id), **payload.model_dump())


@router.post("/approvals/{approval_id}/cancel", status_code=204)
def cancel_approval(tenant_id: UUID, document_id: UUID, approval_id: UUID, member: Writer, sb: Supabase):
    call(sb, "documents", "cancel_approval", tenant_id, member.user, id=str(document_id), approval=str(approval_id))


def digest(text: str) -> str:
    return hashlib.sha256(text.encode()).hexdigest()


@router.post("/guests", status_code=201)
def create_link(tenant_id: UUID, document_id: UUID, payload: GuestLink, response: Response, member: Writer, sb: Supabase) -> CreatedLink:
    token, code = secrets.token_urlsafe(32), f"{secrets.randbelow(10**8):08d}" if payload.with_code else None
    link = call(sb, "documents", "create_guest_link", tenant_id, member.user, id=str(document_id), email=payload.email, days=payload.days, can_download=payload.can_download,
                token_hash=digest(token), code_hash=code and digest(f"{token}:{code}"))
    settings, emailed = platform_settings.load(sb), False
    if payload.send_email and settings.get("mail.enabled"):
        text = (f"Bonjour,\n\nUn document est partagé avec vous en lecture, pendant {payload.days} jour(s).\n\n{get_settings().app_url}/shared#{token}\n\n"
                + ("La personne qui vous l'envoie vous donnera un code pour l'ouvrir.\n\n" if code else "") + "Ce lien est personnel : ne le transférez pas.")
        try:
            mail.send(settings, payload.email, "Un document est partagé avec vous", text)
            emailed = True
        except Exception:  # the link exists: the caller can still pass it on
            log.exception("The e-mail of link %s was not sent", link)
    response.headers["Cache-Control"] = "no-store"
    return CreatedLink(id=link, token=token, code=code, emailed=emailed)


@router.delete("/guests/{link_id}", status_code=204)
def revoke_link(tenant_id: UUID, document_id: UUID, link_id: UUID, member: Writer, sb: Supabase):
    call(sb, "documents", "revoke_guest_link", tenant_id, member.user, id=str(document_id), link=str(link_id))


# Guests: no account. The secret travels in the body, so that it stays out of the logs of every server on the way.

class GuestKey(BaseModel):
    token: Annotated[SecretStr, Field(min_length=20, max_length=100)]
    code: Annotated[SecretStr | None, Field(max_length=20)] = None


class GuestPage(GuestKey):
    page: Annotated[int, Field(ge=1, le=1000)]


def open_link(sb, key: GuestKey, purpose: str) -> dict:
    token = key.token.get_secret_value()
    limits.check("guests", 3000)  # all of them together: a link is only counted alone once it is known to exist
    code = key.code.get_secret_value().strip() if key.code else None
    found = sb.schema("documents").rpc("open_guest_link", {"p_token_hash": digest(token), "p_code_hash": code and digest(f"{token}:{code}"), "p_purpose": purpose}).execute().data
    problems = {"closed": (404, "Ce lien n'est plus valable. Demandez-en un nouveau à la personne qui vous l'a envoyé."), "code_needed": (401, "Entrez le code que l'on vous a donné."),
                "code_wrong": (401, "Ce code n'est pas le bon."), "forbidden": (403, "Le téléchargement n'est pas autorisé.")}
    if found["status"] != "open":
        raise HTTPException(*problems[found["status"]])
    limits.check(f"guest:{found['link_id']}", 120)
    return found


def viewable(found: dict) -> bool:
    return found["mime_type"] in ("application/pdf", "image/png", "image/jpeg")


@guests.post("/open")
def open_as_guest(payload: GuestKey, response: Response, sb: Supabase):
    """What a guest needs to read the document. `pages` is 0 when it can only be downloaded."""
    found = open_link(sb, payload, "open")
    response.headers["Cache-Control"] = "no-store"
    return {k: found[k] for k in ("title", "company", "guest", "expires_at", "can_download", "file_name")} | {
        "pages": count_pages(fetch(sb, found), found["mime_type"]) if viewable(found) else 0}


@guests.post("/page", response_class=Response)
def read_page(payload: GuestPage, sb: Supabase):
    """One page as a picture marked with the address of the guest."""
    found = open_link(sb, payload, "page")
    if not viewable(found):
        raise HTTPException(404, "Page introuvable.")
    return Response(page_picture(fetch(sb, found), found["mime_type"], payload.page, found["guest"]), media_type="image/jpeg", headers={"Cache-Control": "private, no-store"})


@guests.post("/download", response_class=Response)
def download_as_guest(payload: GuestKey, sb: Supabase):
    return send(sb, open_link(sb, payload, "download"))
