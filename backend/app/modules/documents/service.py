"""Writing and reading stored files. Other modules use it to keep theirs."""
import hashlib
import logging
from urllib.parse import quote
from uuid import UUID

from fastapi import HTTPException, Response, UploadFile
from supabase import Client

from ... import platform_settings
from ...auth import CurrentUser
from ...config import get_settings
from ...tenants import call
from .antivirus import scan
from .files import MAX_SIZE, identify
from .storage import MissingFile, open_storage

log = logging.getLogger("cng.documents")


def read_upload(sb: Client, file: UploadFile) -> bytes:
    """The content of a file, within the size chosen for the platform. `identify` refuses the rest."""
    limit = min(MAX_SIZE, int(platform_settings.load(sb).get("documents.max_mb", 25)) * 1024 * 1024)
    content = file.file.read(limit + 1)
    if len(content) > limit:
        raise HTTPException(413, f"Le fichier dépasse {limit // 1024 // 1024} Mo.")
    scan(content, required=platform_settings.load(sb).get("documents.antivirus_required", True))
    return content


def store(sb: Client, tenant_id: UUID, user: CurrentUser, file: UploadFile, schema: str, function: str, **target) -> dict:
    """Reserve a version with a database function, write the file, then confirm: an interrupted upload never shows as a document."""
    content = read_upload(sb, file)
    name = (file.filename or "").replace("\\", "/").rpartition("/")[2][-200:]
    extension, mime_type = identify(name, content)
    provider = get_settings().storage_provider
    storage = open_storage(provider, sb)
    upload = call(sb, schema, function, tenant_id, user, **target, file_name=name, mime_type=mime_type, extension=extension,
                  file_size=len(content), checksum=hashlib.sha256(content).hexdigest(), provider=provider)
    try:
        storage.put(upload["storage_key"], content, mime_type)
    except Exception as exc:
        log.exception("Upload failed for version %s", upload["version_id"])
        call(sb, "documents", "finish_upload", tenant_id, user, version_id=upload["version_id"], stored=False)
        raise HTTPException(502, "Le fichier n'a pas pu être enregistré. Réessayez.") from exc
    call(sb, "documents", "finish_upload", tenant_id, user, version_id=upload["version_id"], stored=True)
    return {"id": upload["id"], "version": upload["version"]}


def fetch(sb: Client, found: dict) -> bytes:
    """The content of a stored version, compared with its checksum."""
    try:
        content = open_storage(found["provider"], sb).get(found["storage_key"])
    except MissingFile as exc:
        log.error("Missing file %s", found["storage_key"])
        raise HTTPException(502, "Le fichier est absent du stockage. Prévenez votre administrateur.") from exc
    if hashlib.sha256(content).hexdigest() != found["checksum"]:
        log.error("Checksum mismatch for %s", found["storage_key"])
        raise HTTPException(502, "Le fichier a été altéré dans le stockage. Prévenez votre administrateur.")
    return content


def send(sb: Client, found: dict) -> Response:
    """The file of a version whose access was checked by the database."""
    return Response(fetch(sb, found), media_type=found["mime_type"], headers={
        "Content-Disposition": f"attachment; filename*=UTF-8''{quote(found['file_name'], safe='')}",
        "X-Content-Type-Options": "nosniff", "Cache-Control": "private, no-store",
    })
