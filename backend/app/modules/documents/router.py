import hashlib
from datetime import date
from typing import Annotated, Literal
from uuid import UUID

from fastapi import APIRouter, Depends, File, Form, HTTPException, Query, Response, UploadFile
from pydantic import BaseModel, Field, StringConstraints

from ...auth import Supabase
from ...tenants import Access, call, require_feature, tenant_access
from ..ai import embeddings
from ..ai.providers import ProviderError
from .service import send, store
from .storage import MissingFile, open_storage

router = APIRouter(prefix="/api/v1/tenants/{tenant_id}/documents", tags=["documents"])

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
    search: Annotated[str, Query(max_length=100)] = "", archived: bool = False, to_review: bool = False,
    offset: Annotated[int, Query(ge=0)] = 0, limit: Annotated[int, Query(ge=1, le=100)] = 50,
):
    """`search` looks in the title, the file name and the text that was read. `to_review` keeps the readings that need a check."""
    rows = call(sb, "documents", "list", tenant_id, member.user, entity=str(entity_id) if entity_id else None, module=module,
                search=search.strip(), archived=archived, to_review=to_review, offset=offset, limit=limit + 1)
    return {"items": rows[:limit], "has_more": len(rows) > limit}


@router.get("/modules")
def list_modules(tenant_id: UUID, member: Member, sb: Supabase):
    """The entities and modules whose documents the caller can read, and those they can add to. `meaning`: they can also search by meaning."""
    return {"items": call(sb, "documents", "list_modules", tenant_id, member.user), "meaning": embeddings.available(sb, tenant_id, member.user) is not None}


class MeaningSearch(BaseModel):
    query: Annotated[str, StringConstraints(strip_whitespace=True, min_length=2, max_length=500)]


@router.post("/meaning")
def search_by_meaning(tenant_id: UUID, body: MeaningSearch, member: Member, sb: Supabase):
    """The documents whose text is closest to the query, even with other words. The query is sent to the provider of the search model."""
    model = embeddings.available(sb, tenant_id, member.user)
    if not model:
        raise HTTPException(422, "La recherche par le sens n'est pas disponible.")
    try:
        return {"items": embeddings.search(sb, tenant_id, member.user, model, body.query, True, 10)}
    except ProviderError as exc:
        raise HTTPException(502, str(exc)) from exc


@router.post("", status_code=201)
def upload_document(
    tenant_id: UUID, member: Writer, sb: Supabase, file: Annotated[UploadFile, File()], entity_id: Annotated[UUID, Form()],
    module: Annotated[Module, Form()] = "GED", title: Annotated[Title | None, Form()] = None,
    classification: Annotated[Classification, Form()] = "internal",
):
    return store(sb, tenant_id, member.user, file, "documents", "begin_upload", id=None, entity=str(entity_id), module=module,
                 title=title or (file.filename or "Document")[:200], classification=classification)


class RetentionRule(BaseModel):
    module: Module
    years: Annotated[int | None, Field(ge=1, le=100)]  # None: kept for ever


class Destruction(BaseModel):
    ids: Annotated[list[UUID], Field(min_length=1, max_length=200)]


class Keeping(BaseModel):
    keep_until: date | None  # None: the rule of the module
    hold_reason: Annotated[str, StringConstraints(strip_whitespace=True, max_length=300)] = ""  # not empty: nobody can delete it


@router.get("/retention")
def get_retention(tenant_id: UUID, member: Member, sb: Supabase):
    """The years each module's documents are kept, and those that have passed them."""
    return call(sb, "documents", "get_retention", tenant_id, member.user)


@router.put("/retention", status_code=204)
def save_retention(tenant_id: UUID, payload: list[RetentionRule], member: Writer, sb: Supabase):
    """Replaces every rule. Nothing is deleted by a rule alone."""
    if len({r.module for r in payload}) != len(payload):
        raise HTTPException(422, "Un module ne peut avoir qu'une règle.")
    call(sb, "documents", "save_retention", tenant_id, member.user, rules=[r.model_dump() for r in payload])


@router.post("/destroy", status_code=204)
def destroy_documents(tenant_id: UUID, payload: Destruction, member: Writer, sb: Supabase):
    """Deletes documents and their files for good. They must have passed their date, or be archived with no date to keep. All or nothing."""
    call(sb, "documents", "destroy", tenant_id, member.user, ids=[str(i) for i in payload.ids])


@router.put("/{document_id}/retention", status_code=204)
def keep_document(tenant_id: UUID, document_id: UUID, payload: Keeping, member: Writer, sb: Supabase):
    call(sb, "documents", "keep_document", tenant_id, member.user, id=str(document_id), **payload.model_dump(mode="json"))


@router.post("/{document_id}/versions", status_code=201)
def upload_version(tenant_id: UUID, document_id: UUID, member: Writer, sb: Supabase, file: Annotated[UploadFile, File()]):
    return store(sb, tenant_id, member.user, file, "documents", "begin_upload", id=str(document_id), entity=None, module=None, title=None, classification=None)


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
    return send(sb, found)


class ReadingReview(BaseModel):
    validated: bool  # False: the reading is wrong and must not be used
    fields: dict[Annotated[str, StringConstraints(pattern=r"^[a-z_]{1,40}$")], Annotated[str, StringConstraints(strip_whitespace=True, max_length=500)]] = {}


@router.get("/{document_id}/reading")
def get_reading(tenant_id: UUID, document_id: UUID, member: Member, sb: Supabase):
    """The text and fields read from the current version, with their confidence between 0 and 1. Null when it was never read."""
    return call(sb, "documents", "get_reading", tenant_id, member.user, id=str(document_id))


@router.post("/{document_id}/reading/review", status_code=204)
def review_reading(tenant_id: UUID, document_id: UUID, payload: ReadingReview, member: Writer, sb: Supabase):
    """Validates the fields, corrected if needed, or rejects the reading. Corrections are kept next to what was read."""
    call(sb, "documents", "review_reading", tenant_id, member.user, id=str(document_id), **payload.model_dump())


@router.post("/{document_id}/reading/restart", status_code=202)
def restart_reading(tenant_id: UUID, document_id: UUID, member: Writer, sb: Supabase):
    call(sb, "documents", "restart_reading", tenant_id, member.user, id=str(document_id))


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
