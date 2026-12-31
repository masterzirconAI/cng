"""Ledger: entries, posting, imports from the other modules, matching, closing and FEC."""
from concurrent.futures import ThreadPoolExecutor
from datetime import date

import pytest

from .conftest import COMPANY, CUSTOMER, HT, TTC, Api, add_membership, execute

TODAY = date.today()
SALE = [("512000", 100, 0), ("706000", 0, 100)]


class Ledger(Api):
    def __init__(self, api, entity):
        self.http, self.entity, self.root = api.http, entity, api.base.removesuffix("/billing")
        self.base = f"{self.root}/accounting"

    def setup(self):
        data = self("GET", "")
        return {j["code"]: j["id"] for j in data["journals"]}, {a["code"]: a["id"] for a in data["accounts"]}

    def year(self, year=TODAY.year, status=201):
        return self("POST", "/fiscal-years", {"entity_id": self.entity, "code": str(year), "starts_on": f"{year}-01-01", "ends_on": f"{year}-12-31"}, status=status).get("id")

    def entry(self, lines=SALE, day=f"{TODAY.year}-01-15", journal="OD", status=201, id=None, **aux):
        body = {"entity_id": self.entity, "journal_id": self.setup()[0][journal], "entry_date": day, "description": "Test", "piece_ref": "P1",
                "lines": [{"account": a, "debit": d, "credit": c, **(aux if a[0] == "4" else {})} for a, d, c in lines]}
        return self("PUT" if id else "POST", "/entries" + (f"/{id}" if id else ""), body, status=status)

    def post(self, year, status=200, **body):
        return self("POST", f"/fiscal-years/{year}/post", body or {"until": f"{TODAY.year + 1}-12-31"}, status=status)

    def entries(self, year, query=""):
        return self("GET", f"/fiscal-years/{year}/entries?{query}")["items"]

    def balance(self, year, query=""):
        return {r["code"]: r["balance"] for r in self("GET", f"/fiscal-years/{year}/trial-balance?{query}")["items"]}

    def account(self, year, code):
        return self("GET", f"/fiscal-years/{year}/accounts/{self.setup()[1][code]}")["items"]


@pytest.fixture
def books(company):
    api = company("accountant")
    return Ledger(api, company.entity)


def test_draft_then_posted(books):
    year = books.year()
    books.entry([("512000", 100, 0), ("706000", 0, 99)], status=422)
    books.entry([("512000", 100, 0), ("799999", 0, 100)], status=422)
    books.entry([("512000", 0, 0), ("706000", 0, 0)], status=422)
    books.entry(day="1999-01-01", status=422)
    books.entry(journal="AN", status=404)
    late, early = books.entry(day=f"{TODAY.year}-02-01")["id"], books.entry()["id"]
    assert books.balance(year) == {} and books.balance(year, "with_drafts=true")["512000"] == 200
    books.entry([("530000", 100, 0), ("706000", 0, 100)], id=late, day=f"{TODAY.year}-02-01", status=204)
    assert books.post(year) == {"posted": 2}
    assert [(e["number"], e["id"]) for e in books.entries(year)] == [(2, late), (1, early)]
    assert books.balance(year) == {"512000": 100, "530000": 100, "706000": -200}
    assert books.balance(year, f"until={TODAY.year}-01-31") == {"512000": 100, "706000": -100}
    books.entry(id=early, status=422)
    books("DELETE", f"/entries/{early}", status=422)
    books.post(year, status=422)

    reversal = books("POST", f"/entries/{early}/reverse", {"date": f"{TODAY.year}-03-01"})["id"]
    books("POST", f"/entries/{early}/reverse", {"date": f"{TODAY.year}-03-01"}, status=422)
    books.post(year, entry_ids=[reversal])
    assert books.balance(year)["512000"] == 0
    ledger = books.account(year, "512000")
    assert [(r["debit"], r["credit"], r["balance"]) for r in ledger] == [(100, 0, 100), (0, 100, 0)]


def test_posted_entries_cannot_change_even_in_the_database(books):
    year = books.year()
    id = books.entry()["id"]
    books.post(year)
    for query in ("update finance.journal_lines set debit = 1 where journal_entry_id = %s", "delete from finance.journal_lines where journal_entry_id = %s",
                  "update finance.journal_entries set entry_date = '2020-01-01' where id = %s"):
        with pytest.raises(Exception, match="ne peut plus être modifiée"):
            execute(query, id)


def test_numbers_have_no_gap_or_duplicate(books):
    year = books.year()
    ids = [books.entry()["id"] for _ in range(6)]
    with ThreadPoolExecutor(6) as pool:
        list(pool.map(lambda i: books.post(year, entry_ids=[i]), ids))
    assert sorted(e["number"] for e in books.entries(year)) == [1, 2, 3, 4, 5, 6]


def test_entries_from_billing(books, company):
    seller = company("tenant_admin")
    seller.save_profile(COMPANY)
    customer = seller("POST", "/customers", CUSTOMER)["id"]
    invoice = seller.issued(customer)
    seller("POST", f"/documents/{invoice}/payments", {"amount": 468.45, "paid_on": str(TODAY)})
    seller("POST", f"/documents/{invoice}/payments", {"amount": 1000, "paid_on": str(TODAY)})
    seller.document(customer)  # a draft is not accounted for
    body = {"entity_id": books.entity}
    books("POST", "/import", body, status=422)  # no fiscal year yet
    year = books.year()
    assert books("POST", "/import", body, status=200) == {"created": 3, "outside_open_periods": 0}
    assert books("POST", "/import", body, status=200)["created"] == 0
    books.post(year)
    assert books.balance(year) == {"411000": 0, "445710": -241.48, "445800": 0, "512000": TTC, "706000": -1200, "707000": -26.97}
    assert round(1200 + 26.97, 2) == HT
    lines = books.account(year, "411000")
    assert len({r["letter"] for r in lines}) == 1 and lines[0]["letter"] and {r["aux_name"] for r in lines} == {CUSTOMER["name"]}

    # A payment cancelled after its entry gives the opposite entry.
    payment = seller("GET", f"/documents/{invoice}")["payments"][0]["id"]
    seller("DELETE", f"/payments/{payment}", status=204)
    assert books("POST", "/import", body, status=200)["created"] == 1
    books.post(year)
    assert books.balance(year)["411000"] in (468.45, 1000)


def test_credit_note_settles_its_invoice(books, company):
    seller = company("tenant_admin")
    seller.save_profile(COMPANY)
    invoice = seller.issued(seller("POST", "/customers", CUSTOMER)["id"])
    credit = seller("POST", f"/documents/{invoice}/credit-note")["id"]
    seller("POST", f"/documents/{credit}/issue", status=200)
    year = books.year()
    books("POST", "/import", {"entity_id": books.entity}, status=200)
    books.post(year)
    assert set(books.balance(year).values()) == {0}
    letters = {r["letter"] for r in books.account(year, "411000")}
    assert len(letters) == 1 and letters != {None}


def test_entries_from_purchases_and_expenses(books, company, staff):
    buyer, boss = staff("procurement_manager"), staff("tenant_admin")
    supplier = buyer("POST", "/suppliers", {"code": "S1", "name": "Bois & Cie"})["id"]
    invoice = buyer("POST", "/supplier-invoices", {"entity_id": books.entity, "supplier_id": supplier, "number": "F1", "invoice_date": f"{TODAY.year}-01-05", "total_ht": 100, "total": 120})["id"]
    year = books.year()
    body = {"entity_id": books.entity}
    assert books("POST", "/import", body, status=200)["created"] == 0  # not approved yet
    boss("POST", f"/supplier-invoices/{invoice}/decision", {"approved": True}, status=204)
    worker = staff("employee")
    boss("POST", "/employees", {"entity_id": books.entity, "employee_number": "1", "first_name": "Ana", "last_name": "B", "user_id": worker.user})
    expense = worker("POST", "/expenses", {"expense_date": f"{TODAY.year}-01-06", "category": "meal", "description": "Repas", "amount": 30, "submit": True})["id"]
    boss("POST", f"/expenses/{expense}/decision", {"approved": True}, status=204)
    assert books("POST", "/import", body, status=200)["created"] == 2
    draft = next(e for e in books.entries(year) if e["source_type"] == "supplier_invoice")
    # The accountant picks a better account; the link with the invoice is kept.
    books.entry([("613000", 100, 0), ("445660", 20, 0), ("401000", 0, 120)], id=draft["id"], day=f"{TODAY.year}-01-05", journal="AC", status=204, aux_code="S1", aux_name="Bois & Cie")
    books.post(year)
    boss("POST", f"/supplier-invoices/{invoice}/payment", {"paid_on": f"{TODAY.year}-01-07"}, status=204)
    boss("POST", f"/expenses/{expense}/reimburse", status=204)
    assert books("POST", "/import", body, status=200)["created"] == 2
    books.post(year)
    assert books.balance(year) == {"401000": 0, "428600": 0, "445660": 20, "512000": -150, "613000": 100, "625700": 30}
    assert {r["letter"] for code in ("401000", "428600") for r in books.account(year, code)} == {"AAA", "AAB"}


def test_manual_matching(books):
    year = books.year()
    for lines, who in (([("411000", 60, 0), ("706000", 0, 60)], "A"), ([("512000", 60, 0), ("411000", 0, 60)], "A"), ([("512000", 60, 0), ("411000", 0, 60)], "B")):
        books.entry(lines, aux_code=who)
    ids = [e["lines"] for e in books.entries(year)]
    assert ids and books("POST", "/matching", {"line_ids": [next(x["id"] for x in ids[0] if x["account"] == "411000")]}, status=422)  # drafts
    books.post(year)
    line = {(r["aux_code"], r["debit"] > 0): r["id"] for r in books.account(year, "411000")}
    books("POST", "/matching", {"line_ids": [line["A", True], line["B", False]]}, status=422)
    pair = [line["A", True], line["A", False]]
    books("POST", "/matching", {"line_ids": pair}, status=204)
    books("POST", "/matching", {"line_ids": pair}, status=422)
    books("POST", "/matching", {"line_ids": pair[:1], "matched": False}, status=204)
    assert {r["letter"] for r in books.account(year, "411000")} == {None}


def test_lock_and_close(books):
    last = TODAY.year - 1
    year = books.year(last)
    books.year(last + 2, status=422)  # a gap
    books.entry([("512000", 500, 0), ("101000", 0, 500)], day=f"{last}-01-02")
    books.entry([("411000", 120, 0), ("706000", 0, 100), ("445710", 0, 20)], day=f"{last}-03-02", aux_code="C1", aux_name="Client")
    books.entry([("606000", 30, 0), ("512000", 0, 30)], day=f"{last}-04-02")
    books("POST", f"/fiscal-years/{year}/lock", {"date": f"{last}-03-31"}, status=422)  # drafts
    books("POST", f"/fiscal-years/{year}/close", status=422)
    books.post(year)
    books("POST", f"/fiscal-years/{year}/lock", {"date": f"{last}-03-31"}, status=204)
    books.entry(day=f"{last}-03-31", status=422)
    books.entry(day=f"{last}-04-01")
    books.post(year)

    following = books("POST", f"/fiscal-years/{year}/close", status=200)["next_year_id"]
    books("POST", f"/fiscal-years/{year}/close", status=422)
    books.entry(day=f"{last}-12-31", status=422)
    opening = books.entries(following)[0]
    assert (opening["journal"], opening["status"], opening["entry_date"]) == ("AN", "posted", f"{TODAY.year}-01-01")
    assert books.balance(following) == {"101000": -500, "120000": -170, "411000": 120, "445710": -20, "512000": 570}
    assert books.account(following, "411000")[0]["aux_name"] == "Client"
    books("POST", f"/entries/{opening['id']}/reverse", {"date": f"{TODAY.year}-01-02"}, status=422)
    books("POST", f"/fiscal-years/{following}/close", status=422)  # not over


def test_fec(books, company):
    year = books.year()
    books.entry([("411000", "1234.50", 0), ("706000", 0, "1234.50")], aux_code="C1", aux_name="Client\tUn")
    path = f"/fiscal-years/{year}/fec"
    books("GET", path, status=422)  # no SIREN
    company("tenant_admin").save_profile(COMPANY)
    assert len(books("GET", path).decode().splitlines()) == 1  # drafts are left out
    books.post(year)
    response = books.http.get(books.base + path)
    assert response.headers["content-disposition"] == f"attachment; filename=732829320FEC{TODAY.year}1231.txt"
    header, first, second = (line.split("\t") for line in response.content.decode().split("\r\n")[:-1])
    today = TODAY.strftime("%Y%m%d")
    assert header[0] == "JournalCode" and len(header) == len(first) == len(second) == 18
    assert first == ["OD", "Opérations diverses", "1", f"{TODAY.year}0115", "411000", "Clients", "C1", "Client Un", "P1", f"{TODAY.year}0115", "Test", "1234,50", "0,00", "", "", first[15], "", ""]
    assert abs(int(first[15]) - int(today)) <= 8870  # posted today, in Paris time


def test_rights(books, company, sign_up, platform):
    year = books.year()
    draft = books.entry()["id"]
    lyon = str(execute("insert into core.entities (tenant_id, code, name) values (%s, 'LYON', 'Lyon') returning id", company.tenant))
    local = Ledger(company("accountant", lyon), lyon)
    assert local("GET", "")["years"] == []
    for method, path, body in (("GET", f"/fiscal-years/{year}/entries", None), ("GET", f"/fiscal-years/{year}/fec", None), ("DELETE", f"/entries/{draft}", None),
                               ("POST", f"/fiscal-years/{year}/close", None)):
        local(method, path, body, status=404)
    local("POST", f"/fiscal-years/{year}/post", {"entry_ids": [draft]}, status=403)
    local("POST", "/import", {"entity_id": books.entity}, status=403)
    local("POST", "/accounts", {"code": "613100", "name": "Loyer"}, status=403)  # shared by the entities
    local.year()
    reader = Ledger(company("manager"), books.entity)  # finance.read only
    assert reader.entries(year) and reader("DELETE", f"/entries/{draft}", status=403)
    Ledger(company("employee"), books.entity)("GET", "", status=403)

    tenant = platform("POST", "/tenants", {"legal_name": "Autre", "slug": f"x-{draft}", "package_code": "MEDIUM"})["id"]
    user, token = sign_up()
    add_membership(tenant, user, "tenant_admin")
    other = Ledger(Api(token, tenant), books.entity)
    other("GET", f"/fiscal-years/{year}/entries", status=404)
    other.year(status=404)
    other("DELETE", f"/entries/{draft}", status=404)


def test_accounts(books):
    account = {"code": "613200", "name": "Loyer du local"}
    id = books("POST", "/accounts", account)["id"]
    books("POST", "/accounts", account, status=422)
    books("POST", "/accounts", {"code": "9", "name": "x"}, status=422)
    books("PUT", f"/accounts/{id}", account | {"code": "613300"}, status=422)
    books("PUT", f"/accounts/{id}", account | {"is_active": False}, status=204)
    books.year()
    books.entry([("613200", 1, 0), ("512000", 0, 1)], status=422)
