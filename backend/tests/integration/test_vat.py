"""VAT due on payment, and the VAT return."""
import pytest

from .conftest import COMPANY, CUSTOMER, execute
from .test_accounting import TODAY, Ledger

FIRST = f"{TODAY.year}-{TODAY.month:02}-01"
SERVICE = {"description": "Conseil", "quantity": 1, "unit_price": 1000, "vat_rate": 20}


class Vat(Ledger):
    def imported(self, year):
        self("POST", "/import", {"entity_id": self.entity}, status=200)
        if any(e["status"] == "draft" for e in self.entries(year, "status=draft")):
            self.post(year)

    def preview(self, start=FIRST):
        return self("GET", f"/vat-returns/preview?entity_id={self.entity}&until={TODAY}&start={start}")

    def boxes(self):
        return {k: v for k, v in self.preview()["amounts"].items() if v}

    def close(self, status=201, until=TODAY, **body):
        return self("POST", "/vat-returns", {"entity_id": self.entity, "start": FIRST, "until": str(until), **body}, status=status)


@pytest.fixture
def books(company):
    return Vat(company("accountant"), company.entity)


@pytest.fixture
def seller(company):
    api = company("tenant_admin")
    api.save_profile(COMPANY)
    return api


def pay(seller, invoice, amount):
    return seller("POST", f"/documents/{invoice}/payments", {"amount": amount, "paid_on": str(TODAY)})


def test_vat_on_services_waits_for_the_payment(books, seller):
    customer, year = seller("POST", "/customers", CUSTOMER)["id"], books.year()
    invoice = seller.issued(customer)  # services: 1200 + 240 of VAT; goods: 26.97 + 1.48
    books.imported(year)
    assert (books.balance(year)["445710"], books.balance(year)["445800"]) == (-1.48, -240)
    assert books.boxes() == {"A1": 27, "09": 1, "09_base": 27, "16": 1, "28": 1}

    pay(seller, invoice, 468.45)
    books.imported(year)
    assert books.balance(year)["445710"] == round(-1.48 - 240 * 468.45 / 1468.45, 2)
    pay(seller, invoice, 1000)
    books.imported(year)
    assert (books.balance(year)["445710"], books.balance(year)["445800"]) == (-241.48, 0)
    assert books.boxes() == {"A1": 1227, "08": 240, "08_base": 1200, "09": 1, "09_base": 27, "16": 241, "28": 241}
    assert {r["letter"] for r in books.account(year, "445800")} != {None}

    payment = next(p["id"] for p in seller("GET", f"/documents/{invoice}")["payments"] if p["amount"] == 1000)
    seller("DELETE", f"/payments/{payment}", status=204)
    books.imported(year)
    assert books.balance(year)["445800"] == round(-240 + 240 * 468.45 / 1468.45, 2)


def test_credit_notes_go_to_the_corrections(books, seller):
    customer, year = seller("POST", "/customers", CUSTOMER)["id"], books.year()
    unpaid, paid = (seller.issued(customer, lines=[SERVICE]) for _ in range(2))
    pay(seller, paid, 1200)
    books.imported(year)
    for invoice in (unpaid, paid):
        credit = seller("POST", f"/documents/{invoice}/credit-note")["id"]
        seller("POST", f"/documents/{credit}/issue", status=200)
    books.imported(year)
    # Nothing was due on the unpaid invoice. Never a negative amount on the form.
    assert books.boxes() == {"A1": 1000, "08": 200, "08_base": 1000, "16": 200, "B5": 1000, "21": 200, "23": 200}
    assert (books.balance(year)["445710"], books.balance(year)["445800"]) == (0, 0)


def test_debits_and_sales_without_vat(books, seller):
    seller.save_profile(COMPANY | {"vat_on_debits": True})
    customer, year = seller("POST", "/customers", CUSTOMER)["id"], books.year()
    seller.issued(customer, lines=[SERVICE])
    abroad = seller("POST", "/customers", CUSTOMER | {"country_code": "CH", "siren": ""})["id"]
    seller.issued(abroad, lines=[SERVICE | {"vat_rate": 0, "item_kind": "goods"}], vat_category="G", vat_note="Exonération, art. 262 du CGI")
    books.imported(year)
    assert books.boxes() == {"A1": 1000, "08": 200, "08_base": 1000, "16": 200, "28": 200, "E1": 1000}


def test_purchases(books, company, staff):
    buyer, boss, year = staff("procurement_manager"), staff("tenant_admin"), books.year()
    invoices = []
    for code, later in (("GOODS", False), ("SERVICE", True)):
        supplier = buyer("POST", "/suppliers", {"code": code, "name": code, "vat_on_payment": later})["id"]
        assert next(s for s in buyer("GET", "/suppliers")["items"] if s["id"] == supplier)["vat_on_payment"] is later
        invoices.append(buyer("POST", "/supplier-invoices", {"entity_id": books.entity, "supplier_id": supplier, "number": code, "invoice_date": str(TODAY), "total_ht": 100, "total": 120})["id"])
        boss("POST", f"/supplier-invoices/{invoices[-1]}/decision", {"approved": True}, status=204)
    books.imported(year)
    assert books.boxes() == {"20": 20, "23": 20, "25": 20, "27": 20}
    boss("POST", f"/supplier-invoices/{invoices[1]}/payment", {"paid_on": str(TODAY)}, status=204)
    books.imported(year)
    assert books.boxes()["20"] == 40 and books.balance(year)["445800"] == 0


def entry(books, *lines, day=str(TODAY), status=201):
    """(account, debit, credit, tax code)"""
    return books("POST", "/entries", {"entity_id": books.entity, "journal_id": books.setup()[0]["OD"], "entry_date": day, "description": "Test",
        "lines": [{"account": a, "debit": d, "credit": c, "tax_code": (tax or [None])[0]} for a, d, c, *tax in lines]}, status=status)


def test_return_empties_the_accounts_and_carries_the_credit(books):
    year = books.year()
    entry(books, ("411000", 120.60, 0), ("706000", 0, 100.5), ("445710", 0, 20.1, "20"))
    entry(books, ("606000", 1000, 0), ("445660", 199.8, 0), ("401000", 0, 1199.8))
    books.close(status=422)  # drafts
    books.post(year)
    books.close(status=422, refund=181)
    first = books.close(refund=100)["id"]
    amounts = books("GET", f"/vat-returns?entity_id={books.entity}")["items"][0]["amounts"]
    assert {k: v for k, v in amounts.items() if v} == {"A1": 101, "08": 20, "08_base": 101, "16": 20, "20": 200, "23": 200, "25": 180, "26": 100, "27": 80}
    balance = books.balance(year)
    assert (balance["445710"], balance["445660"], balance["445670"], balance["445830"]) == (0, 0, 80, 100)
    assert balance["758000"] == -0.3  # 199.8 - 20.1 = 179.7, declared as 180
    closing = next(e for e in books.entries(year) if e["source_type"] == "vat_return")
    books("POST", f"/entries/{closing['id']}/reverse", {"date": str(TODAY)}, status=422)
    books.close(status=422)  # already declared up to today

    books("DELETE", f"/vat-returns/{first}", status=204)
    books("DELETE", f"/vat-returns/{first}", status=422)
    assert books.balance(year)["445710"] == -20.1 and books.balance(year)["445670"] == 0 and books.boxes()["25"] == 180
    books.close()
    assert books.balance(year)["445670"] == 180


def test_purchases_from_abroad_and_missing_rates(books):
    year = books.year()
    entry(books, ("607000", 500, 0), ("445660", 100, 0), ("445200", 0, 100, "20"), ("401000", 0, 500))
    entry(books, ("611000", 50, 0), ("445660", 10, 0), ("445280", 0, 10, "20"), ("401000", 0, 50))
    books.post(year)
    assert books.boxes() == {"A3": 50, "B2": 500, "08": 110, "08_base": 550, "16": 110, "17": 100, "20": 110, "23": 110}
    entry(books, ("706000", 10, 0, "20"), ("512000", 0, 10), status=422)
    entry(books, ("512000", 12, 0), ("706000", 0, 10), ("445710", 0, 2))
    books.post(year)
    assert books.preview()["without_rate"] == 1
    books.close(status=422)


def test_older_vat_was_declared_elsewhere(books):
    if TODAY.month == 1:
        pytest.skip("no earlier month in this year")
    year = books.year()
    entry(books, ("512000", 12, 0), ("706000", 0, 10), ("445710", 0, 2, "20"), day=f"{TODAY.year}-01-05")
    books.post(year)
    assert books.boxes() == {}
    assert books.preview(f"{TODAY.year}-01-01")["amounts"]["08"] == 2
    books.close(status=422, start=f"{TODAY.year - 1}-01-01")  # more than three months


def test_rights_and_exempt_companies(books, company, seller):
    year = books.year()
    seller.save_profile(COMPANY | {"vat_exempt": True, "vat_number": ""})
    books.close(status=422)
    reader = Vat(company("manager"), books.entity)
    assert reader.preview()["amounts"]["28"] == 0
    reader.close(status=403)
    Vat(company("employee"), books.entity)("GET", f"/vat-returns?entity_id={books.entity}", status=403)
    lyon = str(execute("insert into core.entities (tenant_id, code, name) values (%s, 'LYON', 'Lyon') returning id", company.tenant))
    local = Vat(company("accountant", lyon), books.entity)
    local("GET", f"/vat-returns?entity_id={books.entity}", status=404)
    local.close(status=403)
    assert year
