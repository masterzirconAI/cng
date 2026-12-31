"""Electronic signature: requests made by those who manage a document, and the page of each signer, without an account."""
import hashlib
import logging
import secrets
from datetime import date
from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from pydantic import BaseModel, EmailStr, Field, SecretStr, StringConstraints

from ... import limits, mail, platform_settings
from ...auth import Supabase
from ...config import get_settings
from ...tenants import call
from .evidence import CONSENT, check_signable, signed_file, signed_name
from .router import Member, Writer
from .service import fetch, send
from .sharing import Text, digest
from .storage import open_storage
from .viewing import count_pages, page_picture

log = logging.getLogger("cng.signing")
router = APIRouter(prefix="/api/v1/tenants/{tenant_id}/documents/{document_id}/signatures", tags=["electronic signature"])
signers = APIRouter(prefix="/api/v1/signing", tags=["signers"], dependencies=[Depends(limits.visitor)])
Name = Annotated[str, StringConstraints(strip_whitespace=True, min_length=2, max_length=120, pattern=r"^[^\r\n]+$")]


class Signer(BaseModel):
    name: Name
    email: EmailStr


class SignatureRequest(BaseModel):
    signers: Annotated[list[Signer], Field(min_length=1, max_length=20)]
    message: Text = ""
    ordered: bool = Field(False, description="Each person is only invited once the one before has signed")
    days: Annotated[int | None, Field(ge=1, le=365)] = Field(None, description="The company's setting when absent")


@router.get("")
def list_signatures(tenant_id: UUID, document_id: UUID, member: Member, sb: Supabase):
    return call(sb, "documents", "list_signatures", tenant_id, member.user, id=str(document_id)) | {"mail": bool(platform_settings.load(sb).get("mail.enabled"))}


@router.post("", status_code=201)
def request_signature(tenant_id: UUID, document_id: UUID, payload: SignatureRequest, member: Writer, sb: Supabase):
    """Asks people, inside or outside the company, to sign the current version. Each one receives a personal link by e-mail."""
    if not platform_settings.load(sb).get("mail.enabled"):
        raise HTTPException(422, "La signature passe par l'e-mail, dont l'envoi n'est pas activé sur la plateforme.")
    found = call(sb, "documents", "open_version", tenant_id, member.user, id=str(document_id), version=None)
    if found["mime_type"] != "application/pdf":
        raise HTTPException(422, "Seul un PDF peut être signé.")
    check_signable(fetch(sb, found))
    data = payload.model_dump(mode="json")
    return {"id": call(sb, "documents", "request_signature", tenant_id, member.user, id=str(document_id), **data)}


@router.post("/{request_id}/cancel", status_code=204)
def cancel_signature(tenant_id: UUID, document_id: UUID, request_id: UUID, member: Writer, sb: Supabase):
    call(sb, "documents", "cancel_signature", tenant_id, member.user, id=str(document_id), request=str(request_id))


@router.post("/{request_id}/signers/{signer_id}/reminder", status_code=202)
def remind_signer(tenant_id: UUID, document_id: UUID, request_id: UUID, signer_id: UUID, member: Writer, sb: Supabase):
    """Sends the link again, at most once an hour."""
    call(sb, "documents", "remind_signer", tenant_id, member.user, id=str(document_id), request=str(request_id), signer=str(signer_id))


# The signer: no account. As for guests, the secret travels in the body.

class SignerKey(BaseModel):
    token: Annotated[SecretStr, Field(min_length=20, max_length=100)]


class SignerPage(SignerKey):
    page: Annotated[int, Field(ge=1, le=1000)]


class Signing(SignerKey):
    code: Annotated[SecretStr, Field(min_length=6, max_length=10)]
    name: Name
    consent: bool


class Declining(SignerKey):
    reason: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=2000)]


PROBLEMS = {
    "closed": (404, "Ce lien n'est plus valable."), "cancelled": (410, "Cette demande de signature a été annulée."), "expired": (410, "Le délai pour signer est passé."),
    "declined": (410, "La signature de ce document a été refusée."), "signed": (409, "Vous avez déjà signé ce document."), "completed": (409, "Ce document est déjà signé par tous."),
    "too_soon": (429, "Un code vient de partir. Attendez une minute avant d'en demander un autre."), "too_many": (429, "Trop de codes demandés. Réessayez demain."),
    "code_wrong": (401, "Ce code n'est pas le bon."), "code_expired": (401, "Ce code n'est plus valable. Demandez-en un nouveau."),
}


def ask(sb, function: str, key: SignerKey, expected: tuple[str, ...], **params) -> dict:
    limits.check("signers", 3000)
    token = digest(key.token.get_secret_value())
    limits.check(f"signer:{token}", 120)
    found = sb.schema("documents").rpc(function, {"p_token_hash": token, **params}).execute().data
    if found["status"] not in expected:
        raise HTTPException(*PROBLEMS[found["status"]])
    return found


def trace(request: Request) -> dict:
    return {"p_ip": request.client.host if request.client else "", "p_user_agent": request.headers.get("user-agent", "")[:300]}


@signers.post("/open")
def open_as_signer(payload: SignerKey, response: Response, sb: Supabase):
    """What the signer must know. `status` is `ready`, `signed` (others still have to) or `completed`."""
    found = ask(sb, "open_signature", payload, ("ready", "signed", "completed"), p_purpose="open")
    response.headers["Cache-Control"] = "no-store"
    return {k: found[k] for k in ("status", "title", "company", "name", "email", "message", "requested_by", "expires_at", "signed_at", "file_name")} | {
        "pages": count_pages(fetch(sb, found), found["mime_type"]), "consent": CONSENT}


@signers.post("/page", response_class=Response)
def read_page_to_sign(payload: SignerPage, sb: Supabase):
    found = ask(sb, "open_signature", payload, ("ready", "signed", "completed"), p_purpose="page")
    return Response(page_picture(fetch(sb, found), found["mime_type"], payload.page, ""), media_type="image/jpeg", headers={"Cache-Control": "private, no-store"})


@signers.post("/download", response_class=Response)
def download_as_signer(payload: SignerKey, sb: Supabase):
    """The document to sign, then the signed one."""
    return send(sb, ask(sb, "open_signature", payload, ("ready", "signed", "completed"), p_purpose="download"))


@signers.post("/code", status_code=204)
def send_code(payload: SignerKey, sb: Supabase):
    """Sends a code, valid for ten minutes, to the address of the signer."""
    code = f"{secrets.randbelow(10**6):06d}"
    found = ask(sb, "start_signature_code", payload, ("ready",), p_code_hash=digest(f"{payload.token.get_secret_value()}:{code}"))
    try:
        mail.send(platform_settings.load(sb), found["email"], f"Votre code de signature : {code}",
                  f"Bonjour,\n\nVotre code pour signer « {found['title']} » est {code}. Il est valable dix minutes.\n\nSi vous n'avez rien demandé, ne le donnez à personne.")
    except Exception as exc:
        log.exception("A signature code was not sent")
        raise HTTPException(502, "Le code n'a pas pu être envoyé. Réessayez dans une minute.") from exc


@signers.post("/sign", status_code=204)
def sign(payload: Signing, request: Request, sb: Supabase):
    if not payload.consent:
        raise HTTPException(422, "Cochez votre accord pour signer.")
    code = digest(f"{payload.token.get_secret_value()}:{payload.code.get_secret_value().strip()}")
    ask(sb, "sign", payload, ("done",), p_code_hash=code, p_name=payload.name, p_consent=CONSENT, **trace(request))


@signers.post("/decline", status_code=204)
def decline(payload: Declining, request: Request, sb: Supabase):
    """The refusal ends the request for everyone."""
    ask(sb, "decline_signature", payload, ("done",), p_reason=payload.reason, **trace(request))


# The worker

def message(job: dict, link: str) -> tuple[str, str]:
    title, end = " ".join(job["title"].split()), date.fromisoformat(job["expires_at"][:10]).strftime("%d/%m/%Y")
    note = f"{job['message']}\n\n" if job["message"] else ""
    if job["kind"] == "copy":
        return f"Document signé : {title}"[:150], f"Bonjour {job['name']},\n\n« {title} » est signé par tous. Téléchargez votre exemplaire dans les {job['days']} jours :\n\n{link}\n\nCe lien est personnel : ne le transférez pas."
    start = f"{job['company']} attend toujours votre signature sur" if job["kind"] == "reminder" else f"{job['company']} vous demande de signer"
    return f"{'Rappel : d' if job['kind'] == 'reminder' else 'D'}ocument à signer : {title}"[:150], (
        f"Bonjour {job['name']},\n\n{start} « {title} ».\n\n{note}Lisez-le et signez-le avant le {end} :\n\n{link}\n\n"
        f"Demande envoyée par {job['requested_by']}. Ce lien est personnel : ne le transférez pas.")


def send_next_link(sb, settings: dict) -> bool:
    """Sends one link to a signer. False when there is nothing to send."""
    db, token = sb.schema("documents"), secrets.token_urlsafe(32)
    job = db.rpc("claim_signature_mail", {"p_token_hash": digest(token)}).execute().data
    if not job:
        return False
    try:
        subject, text = message(job, f"{get_settings().app_url}/sign#{token}")
        mail.send(settings, job["email"], subject, text, sender=job["company"])
    except Exception:  # tried again later, five times
        log.exception("The link of signer %s was not sent", job["signer_id"])
    else:
        db.rpc("finish_signature_mail", {"p_signer": job["signer_id"], "p_attempt": job["attempt"]}).execute()
    return True


def seal_next(sb) -> bool:
    """Builds and stores one document that everyone has signed. False when there is none."""
    db, settings = sb.schema("documents"), get_settings()
    job = db.rpc("claim_seal", {}).execute().data
    if not job:
        return False
    try:
        content = signed_file(fetch(sb, job), job, settings)
        upload = db.rpc("begin_seal", {"p_request": job["request_id"], "p_file_name": signed_name(job["file_name"]), "p_file_size": len(content),
                                       "p_checksum": hashlib.sha256(content).hexdigest(), "p_provider": settings.storage_provider}).execute().data
        stored = False
        try:
            open_storage(settings.storage_provider, sb).put(upload["storage_key"], content, "application/pdf")
            stored = True
        finally:
            db.rpc("finish_seal", {"p_request": job["request_id"], "p_version_id": upload["version_id"], "p_stored": stored}).execute()
    except Exception:  # tried again later
        log.exception("Request %s was not sealed", job["request_id"])
    return True
