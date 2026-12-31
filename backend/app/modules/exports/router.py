"""Everything a company put in CNG, in formats that another software can read: to leave, or to keep a copy."""
import hashlib
import json
import re
import tempfile
import zipfile
from datetime import datetime, timezone
from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends, Response
from fastapi.responses import StreamingResponse

from ... import limits
from ...auth import Supabase
from ...tenants import Access, call, require
from ..documents.storage import MissingFile, open_storage

router = APIRouter(prefix="/api/v1/tenants/{tenant_id}/export", tags=["data export"])
Admin = Annotated[Access, Depends(require("tenant.manage", everywhere=True))]
ROWS = 2000  # read at a time
FILES, PART = 200, 100 * 1024 * 1024  # versions looked at, and bytes, in one archive of files
READ_ME = """Export des données de {company}, fait le {day} (heure universelle).

donnees/ contient un fichier par table, au format JSON Lines : une ligne est un enregistrement, en UTF-8.
Les colonnes qui finissent par _id relient les tables entre elles. manifeste.json donne le nombre de lignes et l'empreinte SHA-256 de chaque fichier.
Les fichiers des documents se téléchargent à part. Leur dossier porte la valeur de document_id, puis le numéro de la version.
Les échanges avec les agents IA et les notifications sont privés : ils ne sont pas dans cet export.
"""


def archive() -> tuple:
    out = tempfile.SpooledTemporaryFile(max_size=8 * 1024 * 1024)
    return out, zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED)


def reply(out, name: str, headers: dict | None = None) -> StreamingResponse:
    out.seek(0)

    def content():
        with out:
            while part := out.read(1 << 16):
                yield part
    return StreamingResponse(content(), media_type="application/zip", headers={"Content-Disposition": f"attachment; filename={name}", "Cache-Control": "no-store"} | (headers or {}))


@router.post("", response_class=Response)
def export_data(tenant_id: UUID, admin: Admin, sb: Supabase):
    """Every record of the company, one JSON Lines file for each table. Needs every right on the whole company; the audit log keeps a trace."""
    limits.check(f"export:{tenant_id}", 3)
    found = call(sb, "core", "start_export", tenant_id, admin.user)
    now, tables = datetime.now(timezone.utc), {}
    out, target = archive()
    with target:
        for table in found["tables"]:
            count, digest = 0, hashlib.sha256()
            with target.open(f"donnees/{table}.jsonl", "w", force_zip64=True) as file:
                while rows := call(sb, "core", "export_rows", tenant_id, admin.user, table=table, offset=count, limit=ROWS):
                    text = "".join(json.dumps(row, ensure_ascii=False) + "\n" for row in rows).encode()
                    file.write(text)
                    digest.update(text)
                    count += len(rows)
                    if len(rows) < ROWS:
                        break
            tables[table] = {"rows": count, "sha256": digest.hexdigest()}
        target.writestr("manifeste.json", json.dumps({"company": found["company"], "exported_at": now.isoformat(), "tables": tables}, ensure_ascii=False, indent=2))
        target.writestr("LISEZ-MOI.txt", READ_ME.format(company=found["company"], day=now.strftime("%d/%m/%Y à %H:%M")))
    return reply(out, f"cng-donnees-{now:%Y-%m-%d}.zip")


@router.get("/files", response_class=Response)
def export_files(tenant_id: UUID, admin: Admin, sb: Supabase, after: UUID | None = None):
    """The files of the documents, by parts. Ask again with `after` set to the header `X-Next` until there is none. `problemes.json` lists the files that are missing or altered."""
    rows = call(sb, "core", "export_files", tenant_id, admin.user, after=after and str(after), limit=FILES)
    out, target = archive()
    size, last, problems = 0, None, []
    with target:
        for row in rows:
            if last and size + row["file_size"] > PART:
                break
            last = row["id"]
            size += row["file_size"]
            name = re.sub(r'[\x00-\x1f/\\:*?"<>|]', "_", row["file_name"])
            try:
                content = open_storage(row["provider"], sb).get(row["storage_key"])
            except MissingFile:
                content = None
            if content is None or hashlib.sha256(content).hexdigest() != row["checksum"]:
                problems.append({k: row[k] for k in ("document_id", "version", "file_name")} | {"problem": "missing" if content is None else "altered"})
                continue
            target.writestr(f"fichiers/{row['document_id']}/{row['version']}/{name}", content)
        if problems:
            target.writestr("problemes.json", json.dumps(problems, ensure_ascii=False, indent=2))
    more = rows and (last != rows[-1]["id"] or len(rows) == FILES)
    return reply(out, "cng-fichiers.zip", {"X-Next": last} if more else None)
