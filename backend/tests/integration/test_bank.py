"""Bank reconciliation, and the balance sheet made from the same books."""
import pytest

from .conftest import COMPANY, CUSTOMER, TTC, execute
from .test_accounting import TODAY, Ledger

START = f"{TODAY.year}-01-01"


class Bank(Ledger):
    bank = None

    def open(self, account="512000", status=201, **extra):
        return self("POST", "/bank-accounts", {"entity_id": self.entity, "account": account, "name": f"Banque {account}", "starts_on": START, **extra}, status=status).get("id")

    def load(self, *rows, status=201, bank=None, name="releve.csv", **form):
        text = "Date;Libelle;Montant\n" + "".join(f"{day};{label};{amount}\n" for day, label, amount in rows)
        response = self.http.post(f"{self.base}/bank-accounts/{bank or self.bank}/statements", files={"file": (name, text.encode(), "text/csv")}, data=form)
        assert response.status_code == status, response.text
        return response.json()

    def lines(self, matched=False):
        return self("GET", f"/bank-accounts/{self.bank}/lines?matched={matched}")["items"]

    def report(self, until=max(TODAY, TODAY.replace(month=1, day=31))):
        return self("GET", f"/bank-accounts/{self.bank}/report?until={until}")


@pytest.fixture
def books(company):
    return Bank(company("accountant"), company.entity)


def test_statement_matches_the_ledger(books):
    year, day = books.year(), f"{TODAY.year}-01-15"
    books.open("411000", status=422)
    books.bank = books.open()
    books.open(status=422)  # one bank for each account
    books.entry()  # 100 received
    books.entry([("606000", 30, 0), ("512000", 0, 30)])
    books.entry([("606000", 30, 0), ("512000", 0, 30)])
    rows = [(day, "VIR DUPONT", "100"), (day, "CB LIBRAIRIE", "-30"), (day, "PRLV BANQUE frais", "-4,50")]
    assert books.load(*rows, ("2020-01-01", "ancien", "9"), balance="65.50", balance_on=day) == {"created": 3, "ignored": 1, "matched": 1}
    assert books.load(*rows) == {"created": 0, "ignored": 3, "matched": 0}
    books.load(*rows, status=422, balance="1")
    assert [x["label"] for x in books.lines(matched=True)] == ["VIR DUPONT"]

    shop, fees = (next(x for x in books.lines() if x["label"].startswith(w)) for w in ("CB", "PRLV"))
    assert len(shop["candidates"]) == 2 and fees["candidates"] == [] and fees["suggested_account"] is None  # two equal entries: a person chooses
    books("POST", f"/bank-lines/{fees['id']}/match", {"line_ids": [shop["candidates"][0]["id"]]}, status=422)
    books("POST", f"/bank-lines/{shop['id']}/match", {"line_ids": [shop["candidates"][0]["id"]]}, status=204)
    books("POST", f"/bank-lines/{shop['id']}/match", {"line_ids": [shop["candidates"][1]["id"]]}, status=422)
    books("POST", f"/bank-lines/{fees['id']}/entry", {"account": "627000", "description": "Frais", "remember": "autre"}, status=422)
    entry = books("POST", f"/bank-lines/{fees['id']}/entry", {"account": "627000", "description": "Frais", "remember": "PRLV BANQUE"})["id"]
    assert books.lines() == []
    books("DELETE", f"/entries/{entry}", status=422)  # matched

    report = books.report()
    assert (report["bank_balance"], report["ledger_balance"], report["gap"]) == (65.5, 35.5, 0)
    assert [x["amount"] for x in report["entries"]] == [-30] and report["lines"] == [] and report["drafts"] == 4
    books("DELETE", f"/bank-lines/{fees['id']}/match", status=204)
    books("DELETE", f"/entries/{entry}", status=204)
    assert books.lines()[0]["suggested_account"] == "627000"
    assert books.report()["gap"] == 0 and [x["amount"] for x in books.report()["lines"]] == [-4.5]
    rule = books("GET", "/bank-rules")["items"][0]
    books("DELETE", f"/bank-rules/{rule['id']}", status=204)
    assert books("GET", "/bank-rules")["items"] == []
    assert books("GET", f"/bank-accounts?entity_id={books.entity}")["items"][0]["to_match"] == 1
    books.post(year)


def test_several_entries_for_one_line(books):
    books.year()
    books.bank = books.open()
    for _ in range(2):
        books.entry()
    books.load((f"{TODAY.year}-01-20", "REMISE CHEQUES", "200"))
    line = books.lines()[0]
    ids = [x["id"] for x in books.report()["entries"]]
    books("POST", f"/bank-lines/{line['id']}/match", {"line_ids": ids[:1]}, status=422)
    books("POST", f"/bank-lines/{line['id']}/match", {"line_ids": ids}, status=204)
    # In the books on the 15th, at the bank on the 20th.
    assert [x["amount"] for x in books.report(f"{TODAY.year}-01-17")["entries"]] == [100, 100] and books.report()["entries"] == []


def test_payments_recorded_from_the_bank(books, company, staff):
    seller = company("tenant_admin")
    seller.save_profile(COMPANY)
    invoice = seller.issued(seller("POST", "/customers", CUSTOMER)["id"])
    number = seller("GET", f"/documents/{invoice}")["number"]
    buyer, boss = staff("procurement_manager"), staff("tenant_admin")
    supplier = buyer("POST", "/suppliers", {"code": "S1", "name": "Bois & Cie"})["id"]
    bill = buyer("POST", "/supplier-invoices", {"entity_id": books.entity, "supplier_id": supplier, "number": "F1", "invoice_date": str(TODAY), "total_ht": 100, "total": 120})["id"]
    boss("POST", f"/supplier-invoices/{bill}/decision", {"approved": True}, status=204)
    year = books.year()
    books("POST", "/accounts", {"code": "512100", "name": "Autre banque"})
    books.bank = books.open("512100")
    books.load((TODAY, f"VIR {number}", "468.45"), (TODAY, "VIR CLIENT", str(TTC - 468.45)), (TODAY, "VIR BOIS", "-120"))
    lines = {x["label"]: x for x in books.lines()}
    assert lines[f"VIR {number}"]["invoices"][0]["id"] == invoice and lines["VIR CLIENT"]["invoices"] == [] and lines["VIR BOIS"]["invoices"][0]["id"] == bill
    for label, target in ((f"VIR {number}", invoice), ("VIR BOIS", bill)):
        books("POST", f"/bank-lines/{lines[label]['id']}/payment", {"invoice_id": target}, status=204)
    rest = books.lines()[0]
    assert rest["invoices"][0]["balance"] == round(TTC - 468.45, 2)  # now the exact balance
    books("POST", f"/bank-lines/{rest['id']}/payment", {"invoice_id": bill}, status=404)
    books("POST", f"/bank-lines/{rest['id']}/payment", {"invoice_id": invoice}, status=204)
    assert seller("GET", f"/documents/{invoice}")["payment_status"] == "settled"
    assert books("POST", "/import", {"entity_id": books.entity}, status=200)["created"] == 2  # the invoices: the payments are there
    books.post(year)
    balance = books.balance(year)
    assert balance["512100"] == round(TTC - 120, 2) and balance["411000"] == balance["401000"] == balance["445800"] == 0 and "512000" not in balance

    made = books("GET", f"/fiscal-years/{year}/statements")
    totals = [next(r["amount"] for r in made[k] if r["kind"] == "total") for k in ("assets", "liabilities")]
    assert made["balanced"] and totals[0] == totals[1] and made["income"][-1]["amount"] == 1126.97 and not made["has_previous"]
    assert books("GET", f"/fiscal-years/{year}/statements/pdf").startswith(b"%PDF")


def test_rights(books, company):
    books.year()
    books.bank = books.open(iban="FR76 3000 6000 0112 3456 7890 189")
    books.load((TODAY, "Frais", "-1"))
    line = books.lines()[0]["id"]
    ofx = "<OFX><ACCTID>999<BANKTRANLIST><STMTTRN><DTPOSTED>20260101<TRNAMT>1<FITID>1<NAME>x</STMTTRN></BANKTRANLIST></OFX>"
    response = books.http.post(f"{books.base}/bank-accounts/{books.bank}/statements", files={"file": ("a.ofx", ofx.encode())})
    assert response.status_code == 422 and "autre compte" in response.json()["detail"]
    reader = Bank(company("manager"), books.entity)
    reader.bank = books.bank
    assert len(reader.lines()) == 1
    reader("DELETE", f"/bank-lines/{line}/match", status=403)
    reader.load((TODAY, "x", "1"), status=403)
    lyon = str(execute("insert into core.entities (tenant_id, code, name) values (%s, 'LYON', 'Lyon') returning id", company.tenant))
    local = Bank(company("accountant", lyon), books.entity)
    local.load((TODAY, "x", "1"), status=404, bank=books.bank)
    local("GET", f"/bank-accounts/{books.bank}/report?until={TODAY}", status=404)
    local("GET", f"/bank-accounts?entity_id={books.entity}", status=404)
    local("POST", f"/bank-lines/{line}/entry", {"account": "627000", "description": "x"}, status=404)
