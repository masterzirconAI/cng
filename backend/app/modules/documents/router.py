import hashlib
import logging
from typing import Annotated, Literal
from urllib.parse import quote
from uuid import UUID

from fastapi import APIRouter, Depends, File, Form, HTTPException, Query, Response, UploadFile
from pydantic import BaseModel, StringConstraints

from ...auth import Supabase
from ...config import get_settings
from ...tenants import Access, call, require_feature, tenant_access
from .files import MAX_SIZE, identify
from .storage import MissingFile, open_storage

router = APIRouter(prefix="/api/v1/tenants/{tenant_id}/documents", tags=["documents"])
log = logging.getLogger("cng.documents")

# Rights depend on the module and entity of each document: the database checks them.
Member = Annotated[Access, Depends(tenant_access)]
Writer = Annotated[Access, Depends(require_feature("documents"))]

Module = Literal["GED", "HR", "PAYROLL", "FINANCE", "PROCUREMENT", "CRM", "INVENTORY", "PROJECTS", "WORKFLOW"]
Title = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=200)]
Classification = Literal["internal", "confidential"]


class DocumentChange(BaseModel):
    title: Title
    classification: Classification
    archived: bool = False


@router.get("")
def list_documents(
    tenant_id: UUID, member: Member, sb: Supabase, entity_id: UUID | None = None, module: Module | None = None,
    search: Annotated[str, Query(max_length=100)] = "", archived: bool = False,
    offset: Annotated[int, Query(ge=0)] = 0, limit: Annotated[int, Query(ge=1, le=100)] = 50,
):
    rows = call(sb, "documents", "list", tenant_id, member.user, entity=str(entity_id) if entity_id else None, module=module,
                search=search.strip(), archived=archived, offset=offset, limit=limit + 1)
    return {"items": rows[:limit], "has_more": len(rows) > limit}


@router.get("/modules")
def list_modules(tenant_id: UUID, member: Member, sb: Supabase):
    """The entities and modules whose documents the caller can read, and those they can add to."""
    return {"items": call(sb, "documents", "list_modules", tenant_id, member.user)}


def store(sb, tenant_id: UUID, member: Access, file: UploadFile, **target) -> dict:
    """Reserve a version, write the file, then confirm: an interrupted upload never shows as a document."""
    content = file.file.read(MAX_SIZE + 1)
    name = (file.filename or "").replace("\\", "/").rpartition("/")[2][-200:]
    extension, mime_type = identify(name, content)
    provider = get_settings().storage_provider
    storage = open_storage(provider, sb)
    upload = call(sb, "documents", "begin_upload", tenant_id, member.user, **target, file_name=name, mime_type=mime_type, extension=extension,
                  file_size=len(content), checksum=hashlib.sha256(content).hexdigest(), provider=provider)
    try:
        storage.put(upload["storage_key"], content, mime_type)
    except Exception as exc:
        log.exception("Upload failed for version %s", upload["version_id"])
        call(sb, "documents", "finish_upload", tenant_id, member.user, version_id=upload["version_id"], stored=False)
        raise HTTPException(502, "Le fichier n'a pas pu être enregistré. Réessayez.") from exc
    call(sb, "documents", "finish_upload", tenant_id, member.user, version_id=upload["version_id"], stored=True)
    return {"id": upload["id"], "version": upload["version"]}


@router.post("", status_code=201)
def upload_document(
    tenant_id: UUID, member: Writer, sb: Supabase, file: Annotated[UploadFile, File()], entity_id: Annotated[UUID, Form()],
    module: Annotated[Module, Form()] = "GED", title: Annotated[Title | None, Form()] = None,
    classification: Annotated[Classification, Form()] = "internal",
):
    return store(sb, tenant_id, member, file, id=None, entity=str(entity_id), module=module,
                 title=title or (file.filename or "Document")[:200], classification=classification)


@router.post("/{document_id}/versions", status_code=201)
def upload_version(tenant_id: UUID, document_id: UUID, member: Writer, sb: Supabase, file: Annotated[UploadFile, File()]):
    return store(sb, tenant_id, member, file, id=str(document_id), entity=None, module=None, title=None, classification=None)


@router.get("/{document_id}")
def get_document(tenant_id: UUID, document_id: UUID, member: Member, sb: Supabase):
    return call(sb, "documents", "get", tenant_id, member.user, id=str(document_id))


@router.put("/{document_id}", status_code=204)
def update_document(tenant_id: UUID, document_id: UUID, payload: DocumentChange, member: Writer, sb: Supabase):
    """Renames, classifies, archives or restores a document. Its files never change."""
    call(sb, "documents", "update_record", tenant_id, member.user, id=str(document_id), **payload.model_dump())


@router.get("/{document_id}/content", response_class=Response)
def download_document(tenant_id: UUID, document_id: UUID, member: Member, sb: Supabase, version: Annotated[int | None, Query(ge=1)] = None):
    found = call(sb, "documents", "open_version", tenant_id, member.user, id=str(document_id), version=version)
    try:
        content = open_storage(found["provider"], sb).get(found["storage_key"])
    except MissingFile as exc:
        log.error("Missing file for document %s", document_id)
        raise HTTPException(502, "Le fichier est absent du stockage. Prévenez votre administrateur.") from exc
    if hashlib.sha256(content).hexdigest() != found["checksum"]:
        log.error("Checksum mismatch for document %s", document_id)
        raise HTTPException(502, "Le fichier a été altéré dans le stockage. Prévenez votre administrateur.")
    return Response(content, media_type=found["mime_type"], headers={
        "Content-Disposition": f"attachment; filename*=UTF-8''{quote(found['file_name'], safe='')}",
        "X-Content-Type-Options": "nosniff", "Cache-Control": "private, no-store",
    })


@router.post("/integrity-check")
def check_integrity(
    tenant_id: UUID, member: Member, sb: Supabase,
    offset: Annotated[int, Query(ge=0)] = 0, limit: Annotated[int, Query(ge=1, le=100)] = 50,
):
    """Reads each stored file again and compares it with its checksum. Also finds the files left by failed uploads."""
    rows = call(sb, "documents", "list_versions", tenant_id, member.user, offset=offset, limit=limit + 1)
    problems = []
    for row in rows[:limit]:
        try:
            content = open_storage(row["provider"], sb).get(row["storage_key"])
            valid = hashlib.sha256(content).hexdigest() == row["checksum"]
            problem = "unfinished_upload" if row["status"] != "stored" else None if valid else "altered"
        except MissingFile:
            problem = "missing" if row["status"] == "stored" else None
        if problem:
            problems.append({k: row[k] for k in ("document_id", "title", "version")} | {"problem": problem})
    return {"checked": len(rows[:limit]), "problems": problems, "has_more": len(rows) > limit}
