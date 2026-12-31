"""Factur-X files, checked with the published rules: EN 16931 and those of the French reform."""
from io import BytesIO
from pathlib import Path

import facturx
import pytest
from pypdf import PdfReader
from saxonche import PySaxonProcessor

from app.modules.billing.einvoice import build_xml, embed, obstacle
from app.modules.billing.pdf import render_document
from app.modules.documents.reading import read

RULES = Path(facturx.__file__).parent / "xsd_and_schematron"
SELLER = {"legal_name": "Atelier Démo", "legal_form": "SAS", "share_capital": "10 000 €", "siren": "732829320", "rcs": "RCS Paris", "vat_number": "FR44 732829320", "address": "1 rue de la Paix\nBâtiment B",
          "postal_code": "75002", "city": "Paris", "country_code": "FR", "email": "a@example.fr", "phone": "", "iban": "FR76 3000 6000 0112 3456 7890 189", "vat_exempt": False,
          "vat_exempt_note": "TVA non applicable, art. 293 B du CGI", "vat_on_debits": False, "late_penalty": "Taux BCE majoré de 10 points"}
BUYER = {"kind": "company", "name": "Client & Fils <SARL>", "siren": "552100554", "vat_number": "", "address": "2 avenue Foch", "postal_code": "69006", "city": "Lyon", "country_code": "FR",
         "delivery_address": "", "email": "", "phone": ""}


def line(position, quantity, price, vat, discount=0, kind="service", unit="jour"):
    total = round(quantity * price * (100 - discount) / 100 + 1e-9, 2)
    return {"position": position, "description": "Conseil\nDétail", "item_kind": kind, "quantity": quantity, "unit": unit, "unit_price": price, "discount_percent": discount, "vat_rate": vat, "total_ht": total}


def invoice(lines, seller=None, customer=None, **extra):
    rates = {}
    for x in lines:
        rates[x["vat_rate"]] = rates.get(x["vat_rate"], 0) + x["total_ht"]
    vat = [{"rate": r, "base": round(b, 2), "vat": round(b * r / 100 + 1e-9, 2)} for r, b in rates.items()]
    ht, tax = round(sum(v["base"] for v in vat), 2), round(sum(v["vat"] for v in vat), 2)
    return {"kind": "invoice", "status": "issued", "number": "FA-2026-0001", "issue_date": "2026-12-30", "due_date": "2027-01-29", "service_date": "2026-12-30", "purchase_order": "BC 12",
            "vat_category": "E", "vat_note": "", "notes": "", "lines": lines, "vat_breakdown": vat, "total_ht": ht, "total_vat": tax, "total_ttc": round(ht + tax, 2),
            "seller": SELLER | (seller or {}), "customer": BUYER | (customer or {})} | extra


USUAL = [line(1, 2.5, 480, 20), line(2, 3, 9.99, 5.5, 10, "goods", "unité")]
BELGIAN = {"country_code": "BE", "siren": "", "vat_number": "BE0123456749", "email": "compta@example.be", "city": "Bruxelles", "postal_code": "1000"}
CASES = {
    "usual": (invoice(USUAL), None),
    "credit note": (invoice(USUAL, kind="credit_note", number="AV-2026-0001", due_date=None, service_date=None), {"number": "FA-2026-0001", "issue_date": "2026-12-01"}),
    "without VAT number": (invoice([line(1, 1, 100, 0)], {"vat_exempt": True, "vat_number": ""}), None),
    "reverse charge": (invoice([line(1, 1, 100, 0)], customer=BELGIAN, vat_category="AE", vat_note="Autoliquidation, art. 283-2 du CGI"), None),
    "inside the Union": (invoice([line(1, 4, 25, 0, kind="goods", unit="kg")], customer=BELGIAN, vat_category="K", service_date=None), None),
    "export": (invoice([line(1, 4, 25, 0, kind="goods")], customer=BELGIAN | {"country_code": "CH", "vat_number": ""}, vat_category="G"), None),
    "exempt and taxed": (invoice([line(1, 1, 100, 0), line(2, 1, 100, 20)], vat_note="Exonération, art. 261 du CGI", notes="Merci"), None),
    "minimal seller": (invoice(USUAL, {"iban": "", "rcs": "", "legal_form": "", "share_capital": "", "vat_on_debits": True}), None),
}


def broken_rules(xml: bytes) -> list[str]:
    found = []
    with PySaxonProcessor(license=False) as saxon:
        document = saxon.parse_xml(xml_text=xml.decode())
        for sheet in ("facturx-en16931/FACTUR-X_EN16931.xslt", "cii-schematron-fr-ctc/BR-FR-Flux2-Schematron-CII.xslt"):
            report = saxon.new_xslt30_processor().compile_stylesheet(stylesheet_file=str(RULES / sheet)).transform_to_value(xdm_node=document)
            query = saxon.new_xpath_processor()
            query.set_context(xdm_item=report.head)
            assert query.evaluate_single("count(//*:fired-rule)").integer_value > 5
            failed = query.evaluate("//*:failed-assert/normalize-space(*:text)")
            found += [failed.item_at(i).string_value for i in range(failed.size)] if failed else []
    return found


@pytest.mark.parametrize("name", CASES)
def test_the_published_rules_are_respected(name):
    document, source = CASES[name]
    assert broken_rules(build_xml(document, source)) == []


def test_the_rules_are_really_applied():
    document = invoice(USUAL)
    assert broken_rules(build_xml(document | {"total_ht": 1.0}))


def test_the_pdf_contains_the_data():
    document, _ = CASES["usual"]
    xml = build_xml(document)
    pdf = embed(render_document(document), xml, document)
    name, found = facturx.get_facturx_xml_from_pdf(pdf, check_xsd=True)
    assert name == "factur-x.xml" and found == xml
    assert "Client & Fils <SARL>" in PdfReader(BytesIO(pdf)).pages[0].extract_text()


def test_documents_that_stay_simple():
    assert obstacle(invoice(USUAL)) is None
    assert "particulier" in obstacle(invoice(USUAL, customer={"kind": "individual"}))
    assert "étranger" in obstacle(invoice(USUAL, customer=BELGIAN | {"email": ""}))
    assert obstacle(invoice(USUAL, kind="quote"))


def test_a_received_invoice_fills_the_form():
    document, _ = CASES["usual"]
    xml = build_xml(document)
    pdf = embed(render_document(document), xml, document)
    for content, mime_type in ((pdf, "application/pdf"), (xml, "application/xml")):
        found = read(content, mime_type)
        assert (found.engine, found.document_type) == ("xml", "invoice")
        assert {k: v for k, (v, _) in found.fields.items()} == {"number": "FA-2026-0001", "invoice_date": "2026-12-30", "due_date": "2027-01-29", "total_ht": "1226.97", "total_vat": "241.48", "total_ttc": "1468.45",
                                                               "siren": "732829320", "iban": "FR7630006000011234567890189"}
    assert read(build_xml(*CASES["credit note"]), "application/xml").document_type == "credit_note"


def test_the_other_syntax_is_read_too():
    ubl = b"""<Invoice xmlns="urn:oasis:names:specification:ubl:schema:xsd:Invoice-2" xmlns:a="urn:a" xmlns:b="urn:b"><b:ID>F-9</b:ID><b:IssueDate>2026-12-01</b:IssueDate><b:InvoiceTypeCode>380</b:InvoiceTypeCode>
      <a:AccountingSupplierParty><a:Party><a:PartyLegalEntity><b:CompanyID>732829320</b:CompanyID></a:PartyLegalEntity></a:Party></a:AccountingSupplierParty>
      <a:TaxTotal><b:TaxAmount currencyID="EUR">20</b:TaxAmount></a:TaxTotal><a:LegalMonetaryTotal><b:TaxExclusiveAmount>100</b:TaxExclusiveAmount><b:TaxInclusiveAmount>120</b:TaxInclusiveAmount></a:LegalMonetaryTotal></Invoice>"""
    fields = read(ubl, "application/xml").fields
    assert [fields[k][0] for k in ("number", "invoice_date", "total_ht", "total_vat", "total_ttc", "siren")] == ["F-9", "2026-12-01", "100.00", "20.00", "120.00", "732829320"]


def test_a_hostile_file_gives_nothing():
    attack = b'<!DOCTYPE x [<!ENTITY e SYSTEM "file:///etc/passwd">]><Invoice><ID>&e;</ID></Invoice>'
    assert "root" not in str(read(attack, "application/xml").fields)
    assert read(b"<autre/>", "application/xml").engine == "text"
