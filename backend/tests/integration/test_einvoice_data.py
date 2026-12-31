"""Electronic invoices built from what the database really stores."""
from tests.test_einvoice import broken_rules

from .conftest import CUSTOMER

FREE = {"description": "Conseil", "quantity": 1, "unit_price": 100, "vat_rate": 0}


def test_an_issued_invoice_and_its_credit_note_respect_the_rules(api, customer):
    invoice = api.issued(customer)
    assert api("GET", f"/documents/{invoice}")["einvoice_obstacle"] is None
    credit = api("POST", f"/documents/{invoice}/credit-note")["id"]
    api("POST", f"/documents/{credit}/issue", status=200)
    for document in (invoice, credit):
        assert broken_rules(api("GET", f"/documents/{document}/xml")) == []


def test_the_reason_without_vat_follows_the_document(api):
    belgian = CUSTOMER | {"country_code": "BE", "siren": "", "email": "a@example.be"}
    customer = api("POST", "/customers", belgian)["id"]
    extra = {"lines": [FREE], "vat_category": "AE", "vat_note": "Autoliquidation"}
    refused = api.document(customer, **extra)
    assert "numéro de TVA" in api("POST", f"/documents/{refused}/issue", status=422)["detail"]
    api("PUT", f"/customers/{customer}", belgian | {"vat_number": "BE0123456749", "einvoice_address": "0123456749"})
    quote = api.issued(customer, kind="quote", **extra)
    invoice = api("POST", f"/documents/{quote}/invoice")["id"]
    api("POST", f"/documents/{invoice}/issue", status=200)
    xml = api("GET", f"/documents/{invoice}/xml")
    assert b"VATEX-EU-AE" in xml and broken_rules(xml) == []


def test_an_export_is_not_for_a_french_customer(api, customer):
    document = api.document(customer, lines=[FREE], vat_category="G", vat_note="Export")
    assert "en France" in api("POST", f"/documents/{document}/issue", status=422)["detail"]


def test_a_person_gets_a_simple_pdf(api):
    customer = api("POST", "/customers", CUSTOMER | {"kind": "individual", "siren": ""})["id"]
    invoice = api.issued(customer)
    assert "particulier" in api("GET", f"/documents/{invoice}")["einvoice_obstacle"]
    api("GET", f"/documents/{invoice}/xml", status=409)
    assert api("GET", f"/documents/{invoice}/pdf").startswith(b"%PDF")
