"""Reading of files, with real PDF and image files made here."""
import io
import shutil
import zipfile
from pathlib import Path

import pytest
import reportlab
from PIL import Image, ImageDraw, ImageFont
from reportlab.pdfgen import canvas

from app.modules.documents.reading import MAX_TEXT, Unreadable, classify, dates, invoice_fields, read, sirens

LINES = ["Scierie du Lac SARL", "SIRET 732 829 320 00074", "FACTURE N° SL-2026-204", "Date : 20/12/2026", "Échéance : 19/01/2027",
         "Planche de chêne 10 18,40 184,00", "Total HT 1 184,00 €", "TVA 20 % 236,80 €", "Total TTC 1 420,80 €", "IBAN FR14 2004 1010 0505 0001 3M02 606"]
FIELDS = {"number": "SL-2026-204", "invoice_date": "2026-12-20", "due_date": "2027-01-19", "total_ht": "1184.00", "total_vat": "236.80",
          "total_ttc": "1420.80", "siren": "732829320", "iban": "FR1420041010050500013M02606"}
scans = pytest.mark.skipif(not shutil.which("tesseract"), reason="Tesseract is not installed")


def pdf(lines, image=None):
    out = io.BytesIO()
    page = canvas.Canvas(out)
    for i, line in enumerate(lines):
        page.drawString(60, 780 - 20 * i, line)
    if image:
        page.drawInlineImage(image, 0, 0, 595, 842)
    page.showPage()
    page.save()
    return out.getvalue()


def scan(lines=LINES):
    image = Image.new("L", (1654, 2339), 255)
    font = ImageFont.truetype(Path(reportlab.__file__).parent / "fonts" / "Vera.ttf", 34)
    for i, line in enumerate(lines):
        ImageDraw.Draw(image).text((150, 150 + 80 * i), line, font=font, fill=0)
    return image


def values(reading):
    return {k: v for k, (v, _) in reading.fields.items()}


def test_pdf_with_its_text():
    found = read(pdf(LINES), "application/pdf")
    assert (found.engine, found.confidence, found.pages, found.document_type) == ("text", 1, 1, "invoice")
    assert values(found) == FIELDS and found.fields["total_ttc"][1] == 1


@scans
def test_scanned_pdf_and_photo():
    png = io.BytesIO()
    scan().save(png, "PNG")
    for content, kind in ((pdf([], scan()), "application/pdf"), (png.getvalue(), "image/png")):
        found = read(content, kind)
        assert found.engine == "tesseract" and 0.7 < found.confidence < 1
        assert values(found) == FIELDS


def test_our_own_invoice_layout():
    text = "Facture\nNuméro : FA-2026-0001\nDate d'émission : 3 mars 2026\nTotal HT\n1\u202f226,97 €\nTotal TVA\n241,48 €\nTotal TTC\n1\u202f468,45 €"
    found = {k: v for k, (v, _) in invoice_fields(text).items()}
    assert (found["total_ht"], found["total_vat"], found["total_ttc"], found["invoice_date"]) == ("1226.97", "241.48", "1468.45", "2026-03-03")


def test_amounts_that_do_not_add_up_are_doubted():
    found = invoice_fields("Facture 12\nTotal HT 100,00\nTVA 20,00\nTotal TTC 130,00")
    assert found["total_ttc"] == ("130.00", 0.6) and found["number"][0] == "12"


def test_types_dates_and_company_numbers():
    assert [classify(t) for t in ("FACTURE D'AVOIR N° 3", "Devis n° 4", "Bulletin de paie", "Contrat de travail", "Bonjour")] == ["credit_note", "quote", "payslip", "contract", "other"]
    assert dates("du 31/02/2026 au 1er mars 26") == dates("01.03.2026")
    assert sirens("SIREN 123456789") == [] and sirens("N° TVA : FR44 732829320") == ["732829320"]


def test_office_and_text_files():
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w") as z:
        z.writestr("word/document.xml", "<w:document><w:p><w:t>Contrat &amp; annexe</w:t></w:p><w:p><w:t>Article 1</w:t></w:p></w:document>")
    found = read(out.getvalue(), "application/vnd.openxmlformats-officedocument.wordprocessingml.document")
    assert (found.text, found.document_type) == ("Contrat & annexe\nArticle 1", "contract")
    assert read("Été".encode("cp1252"), "text/plain").text == "Été"
    assert len(read(b"a" * (MAX_TEXT + 1), "text/plain").text) == MAX_TEXT


def test_damaged_files_are_refused():
    for content, kind in ((b"%PDF-1.7 x", "application/pdf"), (b"\x89PNG\r\n\x1a\nx", "image/png"), (b"PK\x03\x04x", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")):
        with pytest.raises(Unreadable):
            read(content, kind)
