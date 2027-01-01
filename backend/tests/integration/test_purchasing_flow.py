"""Supplier credit notes, payments by parts, orders sent by e-mail, stock alerts, reordering, and stock that leaves with the sale."""
from contextlib import suppress
from types import SimpleNamespace
from uuid import uuid4

import pytest

from app import worker
from app.modules.procurement.pdf import render_order

from .conftest import COMPANY, CUSTOMER, execute
from .test_accounting import Ledger
from .test_invoice_mails import mails_on  # noqa: F401  (fixture)
from .test_notifications import smtp  # noqa: F401  (fixture)
from .test_purchasing import move, order, receive, shop, stock  # noqa: F401  (fixture)


def bill(shop, number, total, ht=None, **values):
    id = shop.buyer("POST", "/supplier-invoices", {"entity_id": shop.entity, "supplier_id": shop.supplier, "number": number, "invoice_date": "2026-03-01", "total_ht": ht or total, "total": total, **values})["id"]
    shop.manager("POST", f"/supplier-invoices/{id}/decision", {"approved": True}, status=204)
    return id


def pay(shop, id, status=204, **values):
    shop.accountant("POST", f"/supplier-invoices/{id}/payment", {"paid_on": "2026-03-10", **values}, status=status)


def bills(shop):
    return {i["number"]: i for i in shop.accountant("GET", "/supplier-invoices")["items"]}


def test_payments_by_parts(shop):
    id = bill(shop, "F1", 120, 100)
    pay(shop, id, amount="50", method="check", reference="CHQ 12")
    found = bills(shop)["F1"]
    assert (found["status"], found["rest"], found["is_overdue"]) == ("approved", 70, True)
    assert [(p["amount"], p["method"], p["reference"]) for p in found["payments"]] == [(50, "check", "CHQ 12")]
    pay(shop, id, amount="70.01", status=422)
    pay(shop, id)
    found = bills(shop)["F1"]
    assert (found["status"], found["rest"], found["paid_on"]) == ("paid", 0, "2026-03-10")
    pay(shop, id, status=422)
    path = f"/supplier-payments/{found['payments'][0]['id']}"
    shop.buyer("DELETE", path, status=403)
    shop.accountant("DELETE", path, status=204)
    shop.accountant("DELETE", path, status=404)
    assert (bills(shop)["F1"]["status"], bills(shop)["F1"]["rest"]) == ("approved", 50)


def test_credit_notes(shop):
    small, credit = bill(shop, "F1", 60, 50), bill(shop, "A1", 100, kind="credit_note")
    found = bills(shop)["A1"]
    assert (found["kind"], found["is_overdue"], found["rest"]) == ("credit_note", False, 100)
    shop.accountant("POST", f"/supplier-invoices/{small}/credit", {"invoice_id": credit}, status=422)
    shop.buyer("POST", f"/supplier-invoices/{credit}/credit", {"invoice_id": small}, status=403)
    assert shop.accountant("POST", f"/supplier-invoices/{credit}/credit", {"invoice_id": small}, status=200) == {"amount": 60}
    now = bills(shop)
    assert (now["F1"]["status"], now["A1"]["status"], now["A1"]["rest"]) == ("paid", "approved", 40)
    pay(shop, credit, amount="40")  # the supplier gives back the rest
    assert bills(shop)["A1"]["status"] == "paid"
    shop.accountant("DELETE", f"/supplier-payments/{bills(shop)['F1']['payments'][0]['id']}", status=204)
    now = bills(shop)
    assert (now["F1"]["status"], now["A1"]["status"], now["A1"]["rest"]) == ("approved", "approved", 60)
    other = shop.buyer("POST", "/suppliers", {"code": "autre", "name": "Autre"})["id"]
    shop.accountant("POST", f"/supplier-invoices/{credit}/credit", {"invoice_id": bill(shop, "F9", 10, supplier_id=other)}, status=422)
    draft = shop.buyer("POST", "/supplier-invoices", {"entity_id": shop.entity, "supplier_id": shop.supplier, "number": "F5", "invoice_date": "2026-03-01", "total_ht": 5, "total": 5})["id"]
    shop.buyer("PUT", f"/supplier-invoices/{draft}", {"entity_id": shop.entity, "supplier_id": shop.supplier, "number": "F5", "invoice_date": "2026-03-01", "total_ht": 5, "total": 5, "kind": "credit_note"}, status=422)


def ledger(shop):
    books = Ledger(SimpleNamespace(http=shop.accountant.http, base=shop.accountant.base + "/billing"), shop.entity)
    books._year = books.year(2026)
    books._next = books.year(2027)
    return books


def book(books):
    made = books("POST", "/import", {"entity_id": books.entity}, status=200)
    with suppress(AssertionError):
        books.post(books._year)
    return made["created"]


def test_their_entries(shop):
    """VAT of services follows each payment; a credit note reverses the accounts; using it only moves the debt."""
    service = shop.buyer("POST", "/suppliers", {"code": "serv", "name": "Conseil", "vat_on_payment": True})["id"]
    books = ledger(shop)
    first = bill(shop, "F1", 120, 100, supplier_id=service)
    pay(shop, first, amount="40")
    assert book(books) == 2
    assert {k: v for k, v in books.balance(books._year).items() if v} == {"401000": -80, "445660": 6.67, "445800": 13.33, "512000": -40, "606000": 100}
    credit = bill(shop, "A1", 60, 50, supplier_id=service, kind="credit_note")
    shop.accountant("POST", f"/supplier-invoices/{credit}/credit", {"invoice_id": first}, status=200)
    pay(shop, first, method="cash")
    books("POST", "/import", {"entity_id": books.entity}, status=200)
    for year in (books._year, books._next):
        with suppress(AssertionError):
            books.post(year)
    total = execute("select jsonb_object_agg(code, sum) from (select a.code, sum(l.debit - l.credit)::float as sum from finance.journal_lines l join finance.accounts a on a.id = l.account_id where l.tenant_id = %s group by 1) x", shop.tenant)
    assert {k: round(v, 2) for k, v in total.items() if round(v, 2)} == {"606000": 50, "445660": 10, "512000": -40, "530000": -20}
    assert all(r["letter"] for year in (books._year, books._next) for r in books.account(year, "401000"))  # everything is matched without anyone


def test_a_cancelled_payment_is_reversed(shop):
    books = ledger(shop)
    id = bill(shop, "F1", 120, 100)
    pay(shop, id)
    assert book(books) == 2
    shop.accountant("DELETE", f"/supplier-payments/{bills(shop)['F1']['payments'][0]['id']}", status=204)
    pay(shop, id, amount="20")
    shop.accountant("DELETE", f"/supplier-payments/{bills(shop)['F1']['payments'][0]['id']}", status=204)  # never booked: no entry at all
    assert book(books) == 1
    assert execute("select count(*) from finance.journal_entries where tenant_id = %s and source_type = 'supplier_payment_voided'", shop.tenant) == 1


def test_order_sent_to_the_supplier(shop, admin, mails_on, smtp):  # noqa: F811
    message = {"recipient": f"{uuid4().hex}@example.fr", "subject": "Commande", "body": "Bonjour"}
    draft = order(shop, "draft")
    shop.buyer("POST", f"/purchase-orders/{draft}/mails", message, status=422)
    shop.buyer("GET", f"/purchase-orders/{draft}/pdf", status=422)
    id = order(shop, "approved")
    shop.buyer("GET", f"/purchase-orders/{id}/pdf", status=422)  # no identity of the company yet
    shop.admin("PUT", f"/billing/profile?entity_id={shop.entity}", COMPANY, status=200)
    assert shop.buyer("GET", f"/purchase-orders/{id}/pdf").startswith(b"%PDF")
    shop.manager("POST", f"/purchase-orders/{id}/mails", message, status=403)
    shop.buyer("POST", f"/purchase-orders/{id}/mails", message, status=202)
    shop.buyer("POST", f"/purchase-orders/{id}/mails", message, status=422)  # one at a time
    found = shop.buyer("GET", f"/purchase-orders/{id}")
    assert found["status"] == "ordered" and [(m["recipient"], m["status"]) for m in found["mails"]] == [(message["recipient"], "queued")]
    settings, inbox = smtp
    assert worker.send_next_document(admin, settings) and not worker.send_next_document(admin, settings)
    assert shop.buyer("GET", f"/purchase-orders/{id}")["mails"][0]["status"] == "sent" and inbox(message["recipient"])


def test_order_pdf():
    line = {"sku": "VIS-4", "description": "Vis <b> & écrous", "quantity": 10.5, "unit": "kg", "unit_price": 2.5, "vat_rate": 20, "total_ht": 26.25}
    buyer = {k: "" for k in ("legal_form", "share_capital", "rcs", "email", "phone", "vat_number")} | {"legal_name": "Atelier", "siren": "732829320", "address": "1 rue", "postal_code": "75002", "city": "Paris", "country_code": "FR"}
    supplier = {"name": "Bois", "address": "", "postal_code": "", "city": "", "country_code": "FR", "siren": None, "vat_number": ""}
    pdf = render_order({"number": "BC-1", "order_date": "2026-01-05", "expected_date": None, "notes": "Fragile", "total_ht": 26.25, "total": 31.5, "buyer": buyer, "supplier": supplier, "lines": [line] * 60})
    assert pdf.startswith(b"%PDF")


def alerts(shop):
    return [n["title"] for n in shop.buyer("GET", "/notifications")["items"] if n["title"].startswith("Stock bas")]


def test_low_stock_is_told_once(shop):
    move(shop, "entry", 10, unit_cost=1)
    move(shop, "issue", 5)
    assert alerts(shop) == []
    move(shop, "issue", 1)
    move(shop, "issue", 1)
    assert alerts(shop) == ["Stock bas : Vis"]
    move(shop, "entry", 10, unit_cost=1)
    move(shop, "issue", 10)
    assert len(alerts(shop)) == 2


def test_reordering(shop):
    shop.buyer("POST", "/purchase-orders/restock", {"entity_id": shop.entity}, status=422)  # no usual supplier
    shop.buyer("PUT", f"/stock/items/{shop.item}", {"sku": "VIS-4", "name": "Vis", "min_quantity": 5, "supplier_id": shop.supplier, "order_quantity": 20}, status=204)
    shop.buyer("PUT", f"/stock/items/{shop.item}", {"sku": "VIS-4", "name": "Vis", "min_quantity": 5, "supplier_id": shop.item}, status=404)
    assert shop.buyer("POST", "/purchase-orders/restock", {"entity_id": shop.entity}) == {"orders": 1}
    draft = shop.buyer("GET", "/purchase-orders")["items"][0]
    line = shop.buyer("GET", f"/purchase-orders/{draft['id']}")["lines"][0]
    assert (draft["status"], line["product_id"], line["quantity"]) == ("draft", shop.item, 20)
    assert next(p for p in shop.buyer("GET", "/stock")["products"] if p["id"] == shop.item)["on_order"] == 20
    shop.buyer("POST", "/purchase-orders/restock", {"entity_id": shop.entity}, status=422)  # already on order
    shop.manager("POST", "/purchase-orders/restock", {"entity_id": shop.entity}, status=403)


def sale(shop, quantity):
    """An issued invoice, and the status of the answer."""
    lines = [{"description": "Vis", "item_kind": "goods", "quantity": quantity, "unit_price": "9", "vat_rate": 20, "product_id": shop.sold}]
    id = shop.accountant("POST", "/billing/documents", {"kind": "invoice", "entity_id": shop.entity, "customer_id": shop.customer, "lines": lines})["id"]
    return id, shop.accountant.http.post(f"{shop.accountant.base}/billing/documents/{id}/issue", json={})


def test_stock_leaves_with_the_invoice(shop):
    shop.admin("PUT", f"/billing/profile?entity_id={shop.entity}", COMPANY, status=200)
    shop.customer = shop.accountant("POST", "/billing/customers", CUSTOMER)["id"]
    body = {"name": "Vis", "item_kind": "goods", "unit_price": "9"}
    shop.accountant("POST", "/billing/products", body | {"item_kind": "service", "stock_item_id": shop.item}, status=422)
    shop.accountant("POST", "/billing/products", body | {"stock_item_id": shop.supplier}, status=404)
    shop.sold = shop.accountant("POST", "/billing/products", body | {"stock_item_id": shop.item})["id"]
    move(shop, "entry", 10, unit_cost=2)
    id, answer = sale(shop, 4)
    assert answer.status_code == 200, answer.text
    assert stock(shop) == (6, 12)
    movement = shop.buyer("GET", "/stock/movements")["items"][0]
    assert (movement["type"], movement["quantity"]) == ("issue", 4) and movement["reason"].startswith("Facture FA-")
    id, answer = sale(shop, 7)
    assert answer.status_code == 422 and "Stock insuffisant pour « Vis » : il en manque 1" in answer.text
    assert shop.accountant("GET", f"/billing/documents/{id}")["status"] == "draft" and stock(shop) == (6, 12)
    shop.admin("PUT", "/settings/stock.leave_on_sale", {"value": False}, status=204)
    assert sale(shop, 7)[1].status_code == 200 and stock(shop) == (6, 12)


def test_a_part_paid_at_the_bank(shop):
    from .test_bank import Bank
    books = Bank(SimpleNamespace(http=shop.accountant.http, base=shop.accountant.base + "/billing"), shop.entity)
    books.year(2026)
    books.bank = books.open("512000", starts_on="2026-01-01")
    id = bill(shop, "F-2026-88", 120, 100)
    books.load(("2026-03-10", "PRLV BOIS F-2026-88", "-50"), ("2026-03-11", "PRLV BOIS", "-50"))
    named, other = sorted(books.lines(), key=lambda x: -len(x["label"]))
    assert [i["id"] for i in named["invoices"]] == [id] and other["invoices"] == []
    books("POST", f"/bank-lines/{named['id']}/payment", {"invoice_id": id}, status=204)
    assert bills(shop)["F-2026-88"]["rest"] == 70
    books("POST", f"/bank-lines/{other['id']}/payment", {"invoice_id": shop.item}, status=404)


def test_reports_count_credit_notes_as_less(shop):
    bill(shop, "F1", 120, 100), bill(shop, "A1", 60, 50, kind="credit_note")
    rows = shop.admin("GET", "/reports/purchases_by_supplier?start=2026-01-01&end=2026-12-31")
    assert "50" in str(rows) and "150" not in str(rows)
