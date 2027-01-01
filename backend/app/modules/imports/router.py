"""Customers, products, suppliers, stock items, employees and leads from a file, and back to a file."""
import json
from typing import Annotated, Literal
from uuid import UUID

from fastapi import APIRouter, Depends, File, Form, HTTPException, Response, UploadFile

from ...auth import Supabase
from ...spreadsheets import read_table, workbook
from ...tenants import Access, call, check_feature, tenant_access, tenant_license
from ..documents.service import read_upload
from .fields import KINDS, guess, read_line

router = APIRouter(prefix="/api/v1/tenants/{tenant_id}/imports", tags=["imports"])
Member = Annotated[Access, Depends(tenant_access)]
KindCode = Literal["customers", "products", "suppliers", "stock_items", "employees", "leads"]
SHOWN = 100  # problems


def describe(code: str) -> dict:
    kind = KINDS[code]
    return {"code": code, "label": kind.label, "matched_by": kind.matched_by,
            "columns": [{"key": c.key, "label": c.label, "required": c.required, "help": c.help} for c in kind.columns]}


def allowed(sb, member: Access, code: str):
    kind = KINDS[code]
    if not member.can_somewhere(kind.permission):
        raise HTTPException(403, "Accès refusé.")
    check_feature(sb, member, kind.feature)
    return kind


@router.get("")
def list_kinds(tenant_id: UUID, member: Member, sb: Supabase):
    """The kinds of files the caller can load, with their columns."""
    features = (tenant_license(sb, tenant_id) or {"features": []})["features"]
    return {"items": [describe(code) for code, k in KINDS.items() if member.can_somewhere(k.permission) and k.feature in features]}


@router.get("/{kind}/template", response_class=Response)
def download_template(tenant_id: UUID, kind: KindCode, member: Member, sb: Supabase):
    """An Excel file with the expected columns, one example line and a help sheet."""
    k = allowed(sb, member, kind)
    notes = [["Colonne", "Obligatoire", "Aide"]] + [[c.label, "Oui" if c.required else "", c.help] for c in k.columns]
    return workbook(f"modele-{kind.replace('_', '-')}", [(c.label, c.kind) for c in k.columns], [[c.example for c in k.columns]], notes)


@router.get("/{kind}/xlsx", response_class=Response)
def download_records(tenant_id: UUID, kind: KindCode, member: Member, sb: Supabase, entity_id: UUID | None = None):
    """The records of the company in the columns of the template: correct them in Excel, then load the file with `update`."""
    k = allowed(sb, member, kind)
    rows = call(sb, "core", "list_file", tenant_id, member.user, kind=kind, entity=str(entity_id) if entity_id else None)

    def shown(column, value):
        if column.kind == "choice":
            return column.choices.get(value, value)
        return ("Oui" if value else "Non") if column.kind == "boolean" else value
    return workbook(kind.replace("_", "-"), [(c.label, c.kind) for c in k.columns], ([shown(c, r.get(c.key)) for c in k.columns] for r in rows))


@router.post("/{kind}")
def load_file(
    tenant_id: UUID, kind: KindCode, member: Member, sb: Supabase,
    file: Annotated[UploadFile, File(description="CSV or .xlsx, 2,000 lines at most, titles on the first line")],
    columns: Annotated[str, Form(description="JSON: the position of the column of each field, from 0. Empty: guessed from the titles")] = "",
    entity_id: Annotated[UUID | None, Form(description="Employees: the legal entity of the new ones")] = None,
    update: Annotated[bool, Form(description="Also change the records the company already has. An empty cell changes nothing")] = False,
    confirm: Annotated[bool, Form(description="False: everything is checked and nothing is kept")] = False,
):
    """Checks or loads a file. Wrong lines are listed and left out; the others are saved together."""
    k = allowed(sb, member, kind)
    if kind == "employees" and not (entity_id and member.can(k.permission, entity_id)):
        raise HTTPException(422, "Choisissez la société des salariés.")
    table = read_table(read_upload(sb, file))
    titles = [str(t) if t is not None else "" for t in table[0][1]]
    mapping = chosen_columns(columns, k, len(titles)) if columns else guess(k, titles)
    missing = [c.label for c in k.columns if c.required and c.key not in mapping]
    answer = {"titles": titles, "columns": mapping, "missing": missing, "lines": len(table) - 1,
              "sample": [[str(v) if v is not None else "" for v in row] for _, row in table[1:4]]}
    if missing:
        if confirm:
            raise HTTPException(422, f"Indiquez la colonne de : {', '.join(missing)}.")
        return answer | {"created": 0, "updated": 0, "known": 0, "wrong": 0, "errors": []}
    rows, errors = [], []
    for line, cells in table[1:]:
        record, given, problems = read_line(k, cells, mapping, str(entity_id) if entity_id else None)
        if problems:
            errors.append({"line": line, "message": ". ".join(problems)})
        else:
            rows.append({"line": line, "data": record, "given": given})
    done = call(sb, "core", "import_file", tenant_id, member.user, kind=kind, entity=str(entity_id) if entity_id else None, rows=rows, update=update, confirm=confirm)
    errors = sorted(errors + done.pop("errors"), key=lambda e: e["line"])
    return answer | done | {"wrong": len(errors), "errors": errors[:SHOWN]}


def chosen_columns(text: str, kind, count: int) -> dict[str, int]:
    try:
        chosen = json.loads(text)
        known = {c.key for c in kind.columns}
        if not all(k in known and type(v) is int and 0 <= v < count for k, v in chosen.items()):
            raise ValueError
    except (ValueError, AttributeError) as exc:
        raise HTTPException(422, "Correspondance des colonnes illisible.") from exc
    return chosen
