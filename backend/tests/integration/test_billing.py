from concurrent.futures import ThreadPoolExecutor
from datetime import date, timedelta
from uuid import uuid4

import pytest
from supabase import create_client

from .conftest import ANON, COMPANY, CUSTOMER, HT, LINES, TTC, URL, Api, add_membership, first_entity


def test_invoice_lifecycle(api, customer):
    doc = api.document(customer)
    draft = api("GET", f"/documents/{doc}")
    assert (draft["number"], draft["total_ht"], draft["total_ttc"]) == (None, HT, TTC)
    api("GET", f"/documents/{doc}/pdf", status=409)
    year = date.today().year
    assert api("POST", f"/documents/{doc}/issue", status=200)["number"] == f"FA-{year}-0001"

    api("PUT", f"/documents/{doc}", {"customer_id": customer, "lines": []}, status=422)
    api("DELETE", f"/documents/{doc}", status=422)
    api("POST", f"/documents/{doc}/issue", status=422)
    issued = api("GET", f"/documents/{doc}")
    assert date.fromisoformat(issued["due_date"]) - date.fromisoformat(issued["issue_date"]) == timedelta(days=30)
    assert (issued["balance"], issued["payment_status"]) == (TTC, "unpaid")

    pay = lambda amount, status=201, **kw: api("POST", f"/documents/{doc}/payments", {"amount": amount, "paid_on": issued["issue_date"], **kw}, status)  # noqa: E731
    payment = pay("468.45")["id"]
    assert api("GET", f"/documents/{doc}")["payment_status"] == "partial"
    assert "reste à payer" in pay("1000.01", 422)["detail"]
    pay("10", 422, paid_on="2999-01-01")
    pay("1000")
    assert api("GET", f"/documents/{doc}")["payment_status"] == "settled"
    api("DELETE", f"/payments/{payment}", status=204)
    api("DELETE", f"/payments/{payment}", status=404)
    assert api("GET", f"/documents/{doc}")["balance"] == 468.45


def test_issued_invoice_keeps_its_customer_data(api, customer):
    doc = api.issued(customer)
    api("PUT", f"/customers/{customer}", CUSTOMER | {"name": "Nouveau nom"})
    assert api("GET", f"/documents/{doc}")["customer_name"] == CUSTOMER["name"]


def test_quote_becomes_one_invoice(api, customer):
    quote = api.issued(customer, kind="quote")
    api("POST", f"/documents/{quote}/answer", {"accepted": True}, status=204)
    invoice = api("POST", f"/documents/{quote}/invoice")["id"]
    assert api("GET", f"/documents/{invoice}")["total_ttc"] == TTC
    api("POST", f"/documents/{quote}/invoice", status=422)
    api("POST", f"/documents/{quote}/answer", {"accepted": False}, status=422)
    api("DELETE", f"/documents/{invoice}", status=204)
    api("POST", f"/documents/{quote}/invoice")


def test_credit_notes_cannot_exceed_the_invoice(api, customer):
    invoice = api.issued(customer)
    credit = api("POST", f"/documents/{invoice}/credit-note")["id"]
    api("POST", f"/documents/{invoice}/credit-note", status=422)
    one_day = [LINES[0] | {"quantity": 1}]
    api("PUT", f"/documents/{credit}", {"customer_id": customer, "lines": one_day})
    assert api("POST", f"/documents/{credit}/issue", status=200)["number"].startswith("AV-")
    after = api("GET", f"/documents/{invoice}")
    assert (after["credited"], after["balance"]) == (576, 892.45)
    assert api("GET", f"/documents/{credit}/pdf").startswith(b"%PDF")

    second = api("POST", f"/documents/{invoice}/credit-note")["id"]
    assert "dépasse" in api("POST", f"/documents/{second}/issue", status=422)["detail"]
    # Within the total, but at a VAT rate that was not invoiced for that amount.
    api("PUT", f"/documents/{second}", {"customer_id": customer, "lines": [LINES[1] | {"quantity": 50}]})
    api("POST", f"/documents/{second}/issue", status=422)


def test_vat_exempt_company(api, customer):
    draft = api.document(customer)
    api.save_profile(COMPANY | {"vat_exempt": True, "vat_number": ""})
    api("POST", f"/documents/{draft}/issue", status=422)
    exempt = api.issued(customer)
    assert api("GET", f"/documents/{exempt}")["total_ttc"] == HT


def test_missing_information_blocks_issuing(company):
    api = company("tenant_admin")
    foreign = api("POST", "/customers", {"name": "X", "country_code": "BE", "address": "a", "postal_code": "1", "city": "b"})["id"]
    doc = api.document(foreign)
    assert "paramètres" in api("POST", f"/documents/{doc}/issue", status=422)["detail"]
    api.save_profile(COMPANY)
    api("POST", f"/documents/{doc}/issue", status=200)
    for customer, lines, reason in (
        ({"name": "X"}, LINES, "adresse"),
        (CUSTOMER | {"siren": ""}, LINES, "SIREN"),
        (CUSTOMER, [], "ligne"),
        (CUSTOMER, [LINES[0] | {"vat_rate": 0}], "exonération"),
    ):
        doc = api.document(api("POST", "/customers", customer)["id"], lines=lines)
        assert reason in api("POST", f"/documents/{doc}/issue", status=422)["detail"]


@pytest.mark.parametrize("path,body", [
    ("/customers", CUSTOMER | {"siren": "123456789"}), ("/customers", CUSTOMER | {"tenant_id": str(uuid4())}),
    ("/products", {"name": "P", "unit_price": -1}), ("/products", {"name": "P", "unit_price": 1, "vat_rate": 19.6}),
])
def test_invalid_input_is_rejected(api, path, body):
    api("POST", path, body, status=422)


def test_numbers_have_no_gap_under_concurrency(api, customer):
    documents = [api.document(customer) for _ in range(8)]
    with ThreadPoolExecutor(8) as pool:
        numbers = list(pool.map(lambda d: api("POST", f"/documents/{d}/issue", status=200)["number"], documents))
    assert sorted(int(n.rsplit("-", 1)[1]) for n in numbers) == list(range(1, 9))


def test_concurrent_payments_cannot_exceed_the_balance(api, customer):
    doc = api.issued(customer)
    body = {"amount": "1000", "paid_on": "2026-01-01"}
    with ThreadPoolExecutor(4) as pool:
        codes = list(pool.map(lambda _: api.http.post(f"{api.base}/documents/{doc}/payments", json=body).status_code, range(4)))
    assert sorted(codes) == [201, 422, 422, 422]


def test_roles(company, api, customer):
    doc = api.document(customer)
    for role, read, write in (("accountant", 200, 201), ("finance_manager", 200, 201), ("manager", 200, 403), ("employee", 403, 403), ("hr_manager", 403, 403)):
        member = company(role)
        for path in (f"/profile?entity_id={company.entity}", "/customers", "/products", "/dashboard", f"/documents/{doc}", "/documents?kind=invoice"):
            member("GET", path, status=read)
        member("POST", "/customers", CUSTOMER, status=write)
        member("POST", "/documents", {"entity_id": company.entity, "kind": "quote", "customer_id": customer}, status=write)
        member.save_profile(COMPANY, status=200 if write == 201 else 403)


def test_companies_are_isolated(api, customer, sign_up, platform):
    doc = api.issued(customer)
    user, token = sign_up()
    other = platform("POST", "/tenants", {"legal_name": "Autre", "slug": f"t-{uuid4().hex}", "package_code": "MEDIUM"})["id"]
    add_membership(other, user, "tenant_admin")
    stranger = Api(token, other, first_entity(other))
    stranger("GET", f"/documents/{doc}", status=404)
    stranger("POST", f"/documents/{doc}/payments", {"amount": 1, "paid_on": "2026-01-01"}, status=404)
    stranger("PUT", f"/customers/{customer}", CUSTOMER, status=404)
    stranger("POST", "/documents", {"entity_id": stranger.entity, "kind": "invoice", "customer_id": customer}, status=404)
    intruder = Api(token, api.base.split("/")[3])
    intruder("GET", f"/documents/{doc}", status=403)
    intruder("POST", f"/documents/{doc}/credit-note", status=403)

    # Straight to Supabase with the stranger's session, without our API.
    direct = create_client(URL, ANON)
    direct.postgrest.auth(token)
    for table in ("customers", "documents", "document_lines", "document_overview", "company_profiles"):
        assert direct.schema("billing").table(table).select("*").execute().data == []
    with pytest.raises(Exception, match="permission denied"):
        direct.schema("billing").rpc("issue_document", {"p_tenant": other, "p_actor": user, "p_id": doc}).execute()


def test_dashboard_and_pdf(api, customer):
    invoice = api.issued(customer, notes="Merci <b>beaucoup</b>")
    api.document(customer)
    api("POST", f"/documents/{invoice}/payments", {"amount": 100, "paid_on": date.today().replace(day=1).isoformat()})
    board = api("GET", "/dashboard")
    assert (board["invoiced_ttc"], board["collected"], board["outstanding"], board["overdue"]) == (TTC, 100, TTC - 100, 0)
    assert len(board["months"]) == 12
    listing = api("GET", "/documents?kind=invoice&kind=credit_note&limit=1")
    assert (len(listing["items"]), listing["has_more"]) == (1, True)
    assert api("GET", f"/documents/{invoice}/pdf").startswith(b"%PDF")
