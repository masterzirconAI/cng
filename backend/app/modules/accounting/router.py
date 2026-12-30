"""General ledger of each legal entity."""
from datetime import date
from decimal import Decimal
from typing import Annotated, Literal
from uuid import UUID

from fastapi import APIRouter, Depends, Query, Response
from pydantic import Field, StringConstraints

from ...auth import Supabase
from ...tenants import Access, call, require
from ..billing.schemas import Input, Money, Required
from .fec import render

router = APIRouter(prefix="/api/v1/tenants/{tenant_id}/accounting", tags=["accounting"])

Reader = Annotated[Access, Depends(require("finance.read"))]
Accountant = Annotated[Access, Depends(require("finance.manage", "finance"))]
Poster = Annotated[Access, Depends(require("finance.post", "finance"))]
AccountCode = Annotated[str, StringConstraints(pattern=r"^[1-7][0-9]{2,9}$")]
Short = Annotated[str, StringConstraints(strip_whitespace=True, max_length=100)]


class Account(Input):
    code: AccountCode
    name: Required
    is_active: bool = True


class FiscalYear(Input):
    entity_id: UUID
    code: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=40)]
    starts_on: date
    ends_on: date


class EntryLine(Input):
    account: AccountCode
    debit: Money = Decimal(0)
    credit: Money = Decimal(0)
    label: Short = ""
    aux_code: Short = ""  # the third party: customer, supplier or employee
    aux_name: Short = ""


class Entry(Input):
    entity_id: UUID
    journal_id: UUID
    entry_date: date
    piece_ref: Short = ""
    description: Required
    lines: Annotated[list[EntryLine], Field(min_length=2, max_length=500)]


class Import(Input):
    entity_id: UUID


class Posting(Input):
    entry_ids: Annotated[list[UUID], Field(min_length=1, max_length=500)] | None = None
    until: date | None = None  # without entry_ids: every draft up to this date


class DateOnly(Input):
    date: date


class Matching(Input):
    line_ids: Annotated[list[UUID], Field(min_length=1, max_length=200)]
    matched: bool = True


@router.get("")
def ledger_setup(tenant_id: UUID, reader: Reader, sb: Supabase):
    """Chart of accounts, journals, and the fiscal years of the entities the caller can read."""
    return call(sb, "finance", "ledger_setup", tenant_id, reader.user)


@router.post("/accounts", status_code=201)
def create_account(tenant_id: UUID, payload: Account, accountant: Accountant, sb: Supabase):
    return {"id": call(sb, "finance", "save_account", tenant_id, accountant.user, id=None, **payload.model_dump())}


@router.put("/accounts/{account_id}", status_code=204)
def update_account(tenant_id: UUID, account_id: UUID, payload: Account, accountant: Accountant, sb: Supabase):
    call(sb, "finance", "save_account", tenant_id, accountant.user, id=str(account_id), **payload.model_dump())


@router.post("/fiscal-years", status_code=201)
def create_year(tenant_id: UUID, payload: FiscalYear, poster: Poster, sb: Supabase):
    data = payload.model_dump(mode="json")
    return {"id": call(sb, "finance", "create_year", tenant_id, poster.user, entity=data.pop("entity_id"), **data)}


@router.post("/import")
def import_entries(tenant_id: UUID, payload: Import, accountant: Accountant, sb: Supabase):
    """Drafts an entry for each invoice, credit note, payment, supplier invoice and expense that has none yet."""
    return call(sb, "finance", "import_entries", tenant_id, accountant.user, entity=str(payload.entity_id))


def entry_params(payload: Entry) -> dict:
    data = payload.model_dump(mode="json")
    return {"entity": data["entity_id"], "journal": data["journal_id"], "date": data["entry_date"], "piece_ref": data["piece_ref"], "description": data["description"], "lines": data["lines"]}


@router.get("/fiscal-years/{year_id}/entries")
def list_entries(
    tenant_id: UUID, year_id: UUID, reader: Reader, sb: Supabase, status: Literal["draft", "posted"] | None = None, journal_id: UUID | None = None,
    search: Annotated[str, Query(max_length=100)] = "", offset: Annotated[int, Query(ge=0)] = 0, limit: Annotated[int, Query(ge=1, le=100)] = 50,
):
    rows = call(sb, "finance", "list_entries", tenant_id, reader.user, year=str(year_id), status=status, journal=str(journal_id) if journal_id else None,
                search=search.strip(), offset=offset, limit=limit + 1)
    return {"items": rows[:limit], "has_more": len(rows) > limit}


@router.post("/entries", status_code=201)
def create_entry(tenant_id: UUID, payload: Entry, accountant: Accountant, sb: Supabase):
    """A draft. Debit and credit must be equal."""
    return {"id": call(sb, "finance", "save_entry", tenant_id, accountant.user, id=None, **entry_params(payload))}


@router.put("/entries/{entry_id}", status_code=204)
def update_entry(tenant_id: UUID, entry_id: UUID, payload: Entry, accountant: Accountant, sb: Supabase):
    call(sb, "finance", "save_entry", tenant_id, accountant.user, id=str(entry_id), **entry_params(payload))


@router.delete("/entries/{entry_id}", status_code=204)
def delete_entry(tenant_id: UUID, entry_id: UUID, accountant: Accountant, sb: Supabase):
    """Drafts only."""
    call(sb, "finance", "delete_entry", tenant_id, accountant.user, id=str(entry_id))


@router.post("/entries/{entry_id}/reverse", status_code=201)
def reverse_entry(tenant_id: UUID, entry_id: UUID, payload: DateOnly, accountant: Accountant, sb: Supabase):
    """Drafts the opposite of a posted entry."""
    return {"id": call(sb, "finance", "reverse_entry", tenant_id, accountant.user, id=str(entry_id), date=payload.date.isoformat())}


@router.post("/fiscal-years/{year_id}/post")
def post_entries(tenant_id: UUID, year_id: UUID, payload: Posting, poster: Poster, sb: Supabase):
    """Gives drafts their final number. A posted entry can no longer change."""
    data = payload.model_dump(mode="json")
    return {"posted": call(sb, "finance", "post_entries", tenant_id, poster.user, year=str(year_id), ids=data["entry_ids"], until=data["until"])}


@router.get("/fiscal-years/{year_id}/trial-balance")
def trial_balance(tenant_id: UUID, year_id: UUID, reader: Reader, sb: Supabase, until: date | None = None, with_drafts: bool = False):
    return {"items": call(sb, "finance", "trial_balance", tenant_id, reader.user, year=str(year_id), until=until.isoformat() if until else None, with_drafts=with_drafts)}


@router.get("/fiscal-years/{year_id}/accounts/{account_id}")
def account_ledger(tenant_id: UUID, year_id: UUID, account_id: UUID, reader: Reader, sb: Supabase):
    """The posted lines of an account, with its running balance."""
    return {"items": call(sb, "finance", "account_ledger", tenant_id, reader.user, year=str(year_id), account=str(account_id))}


@router.post("/matching", status_code=204)
def match_lines(tenant_id: UUID, payload: Matching, accountant: Accountant, sb: Supabase):
    """Matches lines of one third party that balance (lettrage), or undoes it."""
    call(sb, "finance", "match_lines", tenant_id, accountant.user, lines=[str(i) for i in payload.line_ids], matched=payload.matched)


@router.post("/fiscal-years/{year_id}/lock", status_code=204)
def lock_period(tenant_id: UUID, year_id: UUID, payload: DateOnly, poster: Poster, sb: Supabase):
    """No entry can be added up to this date any more."""
    call(sb, "finance", "lock_period", tenant_id, poster.user, year=str(year_id), until=payload.date.isoformat())


@router.post("/fiscal-years/{year_id}/close")
def close_year(tenant_id: UUID, year_id: UUID, poster: Poster, sb: Supabase):
    """Closes the year for good and carries its balances into the next one."""
    return {"next_year_id": call(sb, "finance", "close_year", tenant_id, poster.user, year=str(year_id))}


@router.get("/fiscal-years/{year_id}/fec", response_class=Response)
def export_fec(tenant_id: UUID, year_id: UUID, accountant: Accountant, sb: Supabase):
    """The posted entries in the format required by the French tax administration."""
    data = call(sb, "finance", "fec", tenant_id, accountant.user, year=str(year_id))
    return Response(render(data["lines"]), media_type="text/plain; charset=utf-8", headers={
        "Content-Disposition": f"attachment; filename={data['siren']}FEC{data['ends_on'].replace('-', '')}.txt", "Cache-Control": "private, no-store"})
