"""General ledger of each legal entity."""
from datetime import date
from decimal import Decimal
from typing import Annotated, Literal
from uuid import UUID

from fastapi import APIRouter, Depends, File, Form, HTTPException, Query, Response, UploadFile
from pydantic import Field, StringConstraints

from ...auth import Supabase
from ...spreadsheets import workbook
from ...tenants import Access, call, require
from ..billing.schemas import Input, Money, Required
from ..documents.service import read_upload
from . import bank_files, statements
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
    # A rate on an account of VAT collected, or why a sale has no VAT: exempt, reverse charge, inside the Union, export.
    tax_code: Literal["20", "10", "5.5", "2.1", "E", "AE", "K", "G"] | None = None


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


class VatReturn(Input):
    entity_id: UUID
    start: date | None = None  # for the first return only: the next ones follow it
    until: date
    refund: Annotated[int, Field(ge=0)] = 0  # whole euros of the credit to be paid back


class BankAccount(Input):
    entity_id: UUID
    account: AccountCode  # of the chart of accounts, 51…
    name: Required
    iban: Annotated[str, StringConstraints(strip_whitespace=True, to_upper=True, max_length=42)] = ""
    starts_on: date  # what is older was reconciled elsewhere
    is_active: bool = True


class BankMatch(Input):
    line_ids: Annotated[list[UUID], Field(min_length=1, max_length=100)]


class BankEntry(Input):
    account: AccountCode
    description: Required
    remember: Annotated[str, StringConstraints(strip_whitespace=True, max_length=100, pattern=r"^$|^.{3,}$")] = ""  # a part of the label: the same account is suggested next time


class BankPayment(Input):
    invoice_id: UUID


class Asset(Input):
    entity_id: UUID
    name: Required
    account: Annotated[str, StringConstraints(pattern=r"^2[01][0-9]{1,8}$")]  # of the chart of accounts, 20… or 21…
    amount: Annotated[Decimal, Field(gt=0, max_digits=14, decimal_places=2)]  # without VAT
    in_service_on: date
    years: Annotated[Decimal, Field(ge=1, le=50, max_digits=3, decimal_places=1)]
    reference: Short = ""


class Allocation(Input):
    date: date
    legal_reserve: Money = Decimal(0)
    other_reserves: Money = Decimal(0)
    dividends: Money = Decimal(0)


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


@router.get("/fiscal-years/{year_id}/trial-balance/xlsx", response_class=Response)
def trial_balance_to_excel(tenant_id: UUID, year_id: UUID, reader: Reader, sb: Supabase, until: date | None = None, with_drafts: bool = False):
    rows = call(sb, "finance", "trial_balance", tenant_id, reader.user, year=str(year_id), until=until.isoformat() if until else None, with_drafts=with_drafts)
    return workbook("balance", [("Compte", "text"), ("Intitulé", "text"), ("Débit", "money"), ("Crédit", "money"), ("Solde débiteur", "money"), ("Solde créditeur", "money")],
                    ([r["code"], r["name"], r["debit"], r["credit"], max(r["balance"], 0), max(-r["balance"], 0)] for r in rows))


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


@router.get("/fiscal-years/{year_id}/statements")
def financial_statements(tenant_id: UUID, year_id: UUID, reader: Reader, sb: Supabase):
    """Balance sheet and income statement, from posted entries, next to those of the year before."""
    return statements.build(call(sb, "finance", "statement_balances", tenant_id, reader.user, year=str(year_id)))


@router.get("/fiscal-years/{year_id}/statements/pdf", response_class=Response)
def financial_statements_pdf(tenant_id: UUID, year_id: UUID, reader: Reader, sb: Supabase):
    data = statements.build(call(sb, "finance", "statement_balances", tenant_id, reader.user, year=str(year_id)))
    return Response(statements.render(data), media_type="application/pdf", headers={
        "Content-Disposition": f'attachment; filename="comptes-annuels-{data["ends_on"]}.pdf"', "Cache-Control": "private, no-store"})


@router.get("/fiscal-years/{year_id}/assets")
def list_assets(tenant_id: UUID, year_id: UUID, reader: Reader, sb: Supabase):
    """The fixed assets of a year, with what it charges for each one."""
    return call(sb, "finance", "list_assets", tenant_id, reader.user, year=str(year_id))


@router.post("/fiscal-years/{year_id}/depreciation", status_code=201)
def book_depreciation(tenant_id: UUID, year_id: UUID, accountant: Accountant, sb: Supabase):
    """Writes one draft for the whole year, on its last day."""
    return {"id": call(sb, "finance", "book_depreciation", tenant_id, accountant.user, year=str(year_id))}


def asset_params(payload: Asset) -> dict:
    data = payload.model_dump(mode="json")
    return {"entity": data.pop("entity_id"), **data}


@router.post("/assets", status_code=201)
def create_asset(tenant_id: UUID, payload: Asset, accountant: Accountant, sb: Supabase):
    """Straight-line depreciation, by days of a 360-day year, from the first day in service."""
    return {"id": call(sb, "finance", "save_asset", tenant_id, accountant.user, id=None, **asset_params(payload))}


@router.put("/assets/{asset_id}", status_code=204)
def update_asset(tenant_id: UUID, asset_id: UUID, payload: Asset, accountant: Accountant, sb: Supabase):
    call(sb, "finance", "save_asset", tenant_id, accountant.user, id=str(asset_id), **asset_params(payload))


@router.delete("/assets/{asset_id}", status_code=204)
def delete_asset(tenant_id: UUID, asset_id: UUID, accountant: Accountant, sb: Supabase):
    call(sb, "finance", "delete_asset", tenant_id, accountant.user, id=str(asset_id))


@router.get("/assets/{asset_id}/plan")
def asset_plan(tenant_id: UUID, asset_id: UUID, reader: Reader, sb: Supabase):
    """The charge of each year until nothing is left."""
    return {"items": call(sb, "finance", "asset_plan", tenant_id, reader.user, id=str(asset_id))}


@router.post("/assets/{asset_id}/disposal", status_code=201)
def dispose_asset(tenant_id: UUID, asset_id: UUID, payload: DateOnly, accountant: Accountant, sb: Supabase):
    """Sold or thrown away: writes the draft that takes the asset out of the books. The sale itself is an invoice."""
    return {"id": call(sb, "finance", "dispose_asset", tenant_id, accountant.user, id=str(asset_id), disposed_on=payload.date.isoformat())}


@router.get("/fiscal-years/{year_id}/result")
def result_to_allocate(tenant_id: UUID, year_id: UUID, reader: Reader, sb: Supabase):
    """The result of a closed year and what can be done with it. `legal_minimum` is a suggestion: it does not apply to every legal form."""
    return call(sb, "finance", "result_to_allocate", tenant_id, reader.user, year=str(year_id))


@router.post("/fiscal-years/{year_id}/result", status_code=201)
def allocate_result(tenant_id: UUID, year_id: UUID, payload: Allocation, accountant: Accountant, sb: Supabase):
    """Writes the decision of the shareholders as a draft. What is neither kept nor paid is carried forward."""
    return {"id": call(sb, "finance", "allocate_result", tenant_id, accountant.user, year=str(year_id), **payload.model_dump(mode="json"))}


@router.get("/vat-returns")
def list_vat_returns(tenant_id: UUID, entity_id: UUID, reader: Reader, sb: Supabase):
    return call(sb, "finance", "list_vat_returns", tenant_id, reader.user, entity=str(entity_id))


@router.get("/vat-returns/preview")
def preview_vat_return(tenant_id: UUID, entity_id: UUID, until: date, reader: Reader, sb: Supabase, start: date | None = None):
    """The boxes of form 3310-CA3 up to a date, from the posted entries that no return holds yet."""
    return call(sb, "finance", "preview_vat_return", tenant_id, reader.user, entity=str(entity_id), start=start.isoformat() if start else None, until=until.isoformat())


@router.post("/vat-returns", status_code=201)
def close_vat_return(tenant_id: UUID, payload: VatReturn, poster: Poster, sb: Supabase):
    """Freezes the return and posts its entry. Nothing is sent to the tax administration."""
    data = payload.model_dump(mode="json")
    return {"id": call(sb, "finance", "close_vat_return", tenant_id, poster.user, entity=data.pop("entity_id"), **data)}


@router.delete("/vat-returns/{return_id}", status_code=204)
def cancel_vat_return(tenant_id: UUID, return_id: UUID, poster: Poster, sb: Supabase):
    """The last one only. Its entry is reversed."""
    call(sb, "finance", "cancel_vat_return", tenant_id, poster.user, id=str(return_id))


@router.get("/bank-accounts")
def list_bank_accounts(tenant_id: UUID, entity_id: UUID, reader: Reader, sb: Supabase):
    return {"items": call(sb, "finance", "list_bank_accounts", tenant_id, reader.user, entity=str(entity_id))}


def bank_params(payload: BankAccount) -> dict:
    data = payload.model_dump(mode="json")
    return {"entity": data.pop("entity_id"), **data, "iban": data["iban"].replace(" ", "")}


@router.post("/bank-accounts", status_code=201)
def create_bank_account(tenant_id: UUID, payload: BankAccount, accountant: Accountant, sb: Supabase):
    return {"id": call(sb, "finance", "save_bank_account", tenant_id, accountant.user, id=None, **bank_params(payload))}


@router.put("/bank-accounts/{bank_id}", status_code=204)
def update_bank_account(tenant_id: UUID, bank_id: UUID, payload: BankAccount, accountant: Accountant, sb: Supabase):
    call(sb, "finance", "save_bank_account", tenant_id, accountant.user, id=str(bank_id), **bank_params(payload))


@router.post("/bank-accounts/{bank_id}/statements", status_code=201)
def import_statement(
    tenant_id: UUID, bank_id: UUID, accountant: Accountant, sb: Supabase, file: Annotated[UploadFile, File()],
    balance: Annotated[Annotated[Decimal, Field(max_digits=14, decimal_places=2)] | None, Form()] = None, balance_on: Annotated[date | None, Form()] = None,
):
    """Reads an OFX, CAMT.053 or CSV file. Lines already known are ignored. A CSV has no balance: it can be given beside the file."""
    try:
        found = bank_files.parse(read_upload(sb, file))
    except bank_files.UnreadableStatement as exc:
        raise HTTPException(422, str(exc)) from exc
    if (balance is None) != (balance_on is None):
        raise HTTPException(422, "Indiquez le solde et sa date, ou aucun des deux.")
    if balance is not None:
        found.balance, found.balance_on = balance, balance_on
    lines = [{**line, "date": line["date"].isoformat(), "amount": str(line["amount"])} for line in found.lines]
    return call(sb, "finance", "import_bank_lines", tenant_id, accountant.user, id=str(bank_id), file_name=(file.filename or "relevé")[-200:], iban=found.iban, lines=lines,
                balance=None if found.balance is None else str(found.balance), balance_on=found.balance_on and found.balance_on.isoformat())


@router.get("/bank-accounts/{bank_id}/lines")
def list_bank_lines(tenant_id: UUID, bank_id: UUID, reader: Reader, sb: Supabase, matched: bool = False, search: Annotated[str, Query(max_length=100)] = "",
                    offset: Annotated[int, Query(ge=0)] = 0, limit: Annotated[int, Query(ge=1, le=100)] = 50):
    """Lines to reconcile come with suggestions: entries of the same amount, unpaid invoices, the account of a rule."""
    rows = call(sb, "finance", "list_bank_lines", tenant_id, reader.user, id=str(bank_id), matched=matched, search=search.strip(), offset=offset, limit=limit + 1)
    return {"items": rows[:limit], "has_more": len(rows) > limit}


@router.get("/bank-accounts/{bank_id}/report")
def bank_report(tenant_id: UUID, bank_id: UUID, until: date, reader: Reader, sb: Supabase):
    """The balance of the bank next to the balance of the ledger, and what explains the difference."""
    return call(sb, "finance", "bank_report", tenant_id, reader.user, id=str(bank_id), until=until.isoformat())


@router.post("/bank-accounts/{bank_id}/match")
def match_bank(tenant_id: UUID, bank_id: UUID, accountant: Accountant, sb: Supabase):
    """Matches what has only one possible entry, of the same amount and at a close date."""
    return {"matched": call(sb, "finance", "match_bank", tenant_id, accountant.user, id=str(bank_id))}


@router.post("/bank-lines/{line_id}/match", status_code=204)
def match_bank_line(tenant_id: UUID, line_id: UUID, payload: BankMatch, accountant: Accountant, sb: Supabase):
    call(sb, "finance", "match_bank_line", tenant_id, accountant.user, id=str(line_id), lines=[str(i) for i in payload.line_ids])


@router.delete("/bank-lines/{line_id}/match", status_code=204)
def unmatch_bank_line(tenant_id: UUID, line_id: UUID, accountant: Accountant, sb: Supabase):
    call(sb, "finance", "unmatch_bank_line", tenant_id, accountant.user, id=str(line_id))


@router.post("/bank-lines/{line_id}/entry", status_code=201)
def book_bank_line(tenant_id: UUID, line_id: UUID, payload: BankEntry, accountant: Accountant, sb: Supabase):
    """Drafts the entry of a line that nothing explains, such as bank fees, and matches it."""
    return {"id": call(sb, "finance", "book_bank_line", tenant_id, accountant.user, id=str(line_id), **payload.model_dump())}


@router.post("/bank-lines/{line_id}/payment", status_code=204)
def pay_from_bank_line(tenant_id: UUID, line_id: UUID, payload: BankPayment, accountant: Accountant, sb: Supabase):
    """Records the payment of a customer or supplier invoice, with its draft entry."""
    call(sb, "finance", "pay_from_bank_line", tenant_id, accountant.user, id=str(line_id), invoice=str(payload.invoice_id))


@router.get("/bank-rules")
def list_bank_rules(tenant_id: UUID, reader: Reader, sb: Supabase):
    return {"items": call(sb, "finance", "list_bank_rules", tenant_id, reader.user)}


@router.delete("/bank-rules/{rule_id}", status_code=204)
def delete_bank_rule(tenant_id: UUID, rule_id: UUID, accountant: Accountant, sb: Supabase):
    call(sb, "finance", "delete_bank_rule", tenant_id, accountant.user, id=str(rule_id))
