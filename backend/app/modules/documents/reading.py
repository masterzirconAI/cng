"""Reads the text of a file on this server, and the main fields of an invoice. Nothing is sent to an outside service.

PDF files that already hold their text are read directly. Scans and photos go through Tesseract.
"""
import csv
import io
import re
import subprocess
import unicodedata
import zipfile
from collections import defaultdict
from dataclasses import dataclass, field
from datetime import date
from decimal import Decimal

import pypdfium2
from lxml import etree
from PIL import Image, ImageOps, UnidentifiedImageError
from pypdf import PdfReader

from ..billing.schemas import _siren
from ..procurement.schemas import _iban
from .passages import PAGE
from .viewing import PDFIUM

MAX_TEXT = 200_000  # what the search index can hold
MAX_PIXELS = 40_000_000
MAX_UNZIPPED = 100 * 1024 * 1024
OFFICE = {
    "application/vnd.openxmlformats-officedocument.wordprocessingml.document": r"word/(document|header\d*|footer\d*)\.xml",
    "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": r"xl/(sharedStrings|worksheets/sheet\d+)\.xml",
    "application/vnd.openxmlformats-officedocument.presentationml.presentation": r"ppt/slides/slide\d+\.xml",
}


class Unreadable(Exception):
    """This file cannot be read: trying again would not help. The message is for the user."""


@dataclass
class Reading:
    text: str
    confidence: float  # of the text, 1 when it was in the file
    pages: int
    engine: str
    document_type: str = "other"
    fields: dict[str, tuple[str, float]] = field(default_factory=dict)


def read(content: bytes, mime_type: str, languages: str = "fra+eng", max_pages: int = 20, timeout: int = 60) -> Reading:
    """`timeout` is per page, in seconds."""
    if mime_type == "application/pdf":
        reading = read_pdf(content, languages, max_pages, timeout)
    elif mime_type.startswith("image/"):
        text, confidence = recognize(open_image(content), languages, timeout)
        reading = Reading(text, confidence, 1, "tesseract")
    elif mime_type in OFFICE:
        reading = Reading(read_office(content, OFFICE[mime_type]), 1, 1, "text")
    else:
        reading = Reading(decode(content), 1, 1, "text")
    text = reading.text.replace("\x00", "")
    reading.text = text.strip(" \t\r\n")[:MAX_TEXT] if text.strip() else ""  # the pages keep their number, even after an empty one
    if found := electronic_invoice(content, mime_type):
        reading.document_type, reading.fields, reading.engine = *found, "xml"
        return reading
    reading.document_type = classify(reading.text)
    if reading.document_type in ("invoice", "credit_note"):
        reading.fields = {k: (v, round(c * reading.confidence, 2)) for k, (v, c) in invoice_fields(reading.text).items()}
    return reading


# Electronic invoices -----------------------------------------------------------------------------

EMBEDDED = ("factur-x.xml", "zugferd-invoice.xml", "xrechnung.xml")
SYNTAXES = {  # root element: (path of the type, then of each field). The names are those of EN 16931
    "CrossIndustryInvoice": ("ExchangedDocument/TypeCode", {
        "number": "ExchangedDocument/ID", "invoice_date": "ExchangedDocument/IssueDateTime/DateTimeString",
        "due_date": "ApplicableHeaderTradeSettlement/SpecifiedTradePaymentTerms/DueDateDateTime/DateTimeString",
        "total_ht": "SpecifiedTradeSettlementHeaderMonetarySummation/TaxBasisTotalAmount", "total_vat": "SpecifiedTradeSettlementHeaderMonetarySummation/TaxTotalAmount",
        "total_ttc": "SpecifiedTradeSettlementHeaderMonetarySummation/GrandTotalAmount", "siren": "SellerTradeParty/SpecifiedLegalOrganization/ID",
        "iban": "PayeePartyCreditorFinancialAccount/IBANID"}),
    "Invoice": ("InvoiceTypeCode", {
        "number": "Invoice/ID", "invoice_date": "Invoice/IssueDate", "due_date": "Invoice/DueDate", "total_ht": "LegalMonetaryTotal/TaxExclusiveAmount", "total_vat": "Invoice/TaxTotal/TaxAmount",
        "total_ttc": "LegalMonetaryTotal/TaxInclusiveAmount", "siren": "AccountingSupplierParty/Party/PartyLegalEntity/CompanyID", "iban": "PayeeFinancialAccount/ID"}),
}
SYNTAXES["CreditNote"] = ("CreditNoteTypeCode", {k: v.replace("Invoice/", "CreditNote/") for k, v in SYNTAXES["Invoice"][1].items()})
CREDIT_NOTES = {"261", "262", "381", "396", "502", "503"}


def electronic_invoice(content: bytes, mime_type: str) -> tuple[str, dict[str, tuple[str, float]]] | None:
    """Type and exact fields of an invoice in Factur-X, CII or UBL. Nothing for any other file."""
    if mime_type == "application/pdf":
        try:
            attached = PdfReader(io.BytesIO(content)).attachments
            content = next((attached[name][0] for name in EMBEDDED if name in attached), b"")
        except Exception:  # a PDF that pypdf refuses can still be read as text
            return None
    elif mime_type != "application/xml":
        return None
    if not content or len(content) > MAX_UNZIPPED // 10:
        return None
    try:
        root = etree.fromstring(content, etree.XMLParser(resolve_entities=False, no_network=True, load_dtd=False, huge_tree=False))
    except (etree.XMLSyntaxError, ValueError):
        return None
    name = etree.QName(root).localname
    if name not in SYNTAXES:
        return None

    def value(path: str) -> str:
        steps = "/".join(f"*[local-name()='{step}']" for step in path.split("/"))
        found = root.xpath(f"(//{steps})[1]")
        return (found[0].text or "").strip() if found else ""

    type_path, paths = SYNTAXES[name]
    fields = {}
    for key, path in paths.items():
        try:
            fields[key] = CLEAN[key](value(path)) if key in CLEAN else value(path)[:100]
        except (ValueError, ArithmeticError):
            pass  # one wrong field does not hide the others
    return "credit_note" if value(type_path) in CREDIT_NOTES else "invoice", {k: (v, 1.0) for k, v in fields.items() if v}


def _exact_date(text: str) -> str:
    return date.fromisoformat(text).isoformat() if text else ""  # 2026-12-30 or 20261230


def _exact_amount(text: str) -> str:
    return f"{Decimal(text):.2f}" if text else ""


# Text ------------------------------------------------------------------------------------------

def decode(content: bytes) -> str:
    try:
        return content.decode("utf-8-sig")
    except UnicodeDecodeError:
        return content.decode("cp1252", "replace")


def read_office(content: bytes, parts: str) -> str:
    try:
        with zipfile.ZipFile(io.BytesIO(content)) as archive:
            found = [i for i in archive.infolist() if re.fullmatch(parts, i.filename)]
            if sum(i.file_size for i in found) > MAX_UNZIPPED:
                raise Unreadable("Le contenu de ce fichier est trop volumineux pour être lu.")
            # "slide10" comes after "slide2"
            pages = {i.filename: archive.read(i).decode("utf-8", "replace") for i in sorted(found, key=lambda i: [int(n) for n in re.findall(r"\d+", i.filename)])}
    except (zipfile.BadZipFile, RuntimeError, NotImplementedError) as exc:  # damaged, encrypted or unknown compression
        raise Unreadable("Ce fichier est endommagé ou protégé.") from exc
    # Tags are removed rather than parsed: a hostile XML has nothing to exploit.
    if parts.startswith("xl/"):
        return read_sheets(pages)
    pages = [re.sub(r"<w:tr[ >].*?</w:tr>", _row, page, flags=re.S) for page in pages.values()]
    texts = [plain_text(re.sub(r"</(?:w:p|a:p)>", "\n", re.sub(r"<w:tab/>", " ", page))) for page in pages]
    return (PAGE if parts.startswith("ppt/") else "\n").join(re.sub(r"\n\s*\n+", "\n", text) for text in texts)


def _row(found: re.Match) -> str:
    """One row of a table on one line, so that a figure stays next to its label."""
    cells = [" ".join(re.sub(r"<[^>]*>", "", re.sub(r"</w:p>", " ", cell)).split()) for cell in found[0].split("</w:tc>")[:-1]]
    return " | ".join(c for c in cells if c) + "\n"


def plain_text(xml: str) -> str:
    text = re.sub(r"<[^>]*>", "", xml)
    for code, character in (("&lt;", "<"), ("&gt;", ">"), ("&quot;", '"'), ("&apos;", "'"), ("&amp;", "&")):
        text = text.replace(code, character)
    return text


def read_sheets(parts: dict[str, str]) -> str:
    """One line for each row. Most words of a spreadsheet are in a list apart, and its cells only give their rank."""
    strings = [plain_text("".join(re.findall(r"<t(?: [^>]*)?>(.*?)</t>", item, re.S))) for item in re.findall(r"<si(?: [^>]*)?>(.*?)</si>", parts.pop("xl/sharedStrings.xml", ""), re.S)]
    lines = []
    for sheet in parts.values():
        for row in re.findall(r"<row(?: [^>]*)?>(.*?)</row>", sheet, re.S):
            cells = []
            for attributes, content in re.findall(r"<c((?: [^>]*?)?)(?:/>|>(.*?)</c>)", row, re.S):
                value = plain_text("".join(re.findall(r"<(?:v|t)(?: [^>]*)?>(.*?)</(?:v|t)>", content, re.S))).strip()
                if ' t="s"' in attributes:
                    value = strings[int(value)] if value.isdigit() and int(value) < len(strings) else ""
                cells.append(" ".join(value.split()))
            if any(cells):
                lines.append(" | ".join(c for c in cells if c))
        lines.append("")
    return "\n".join(lines)


def read_pdf(content: bytes, languages: str, max_pages: int, timeout: int) -> Reading:
    try:
        with PDFIUM:
            pdf = pypdfium2.PdfDocument(content)
    except pypdfium2.PdfiumError as exc:
        raise Unreadable("Ce PDF est endommagé ou protégé par un mot de passe.") from exc
    texts, scores, scanned = [], [], False
    try:
        for number in range(min(len(pdf), max_pages)):
            picture = None
            with PDFIUM:
                page = pdf[number]
                text = page.get_textpage().get_text_range()
                if len(re.sub(r"\W", "", text)) < 20:  # a scan, or an empty page
                    width, height = page.get_size()
                    scale = min(300 / 72, (MAX_PIXELS / max(width * height, 1)) ** 0.5)
                    picture = page.render(scale=scale, grayscale=True).to_pil()
            score = 1.0
            if picture:
                text, score = recognize(picture, languages, timeout)
                scanned = True
            texts.append(text)
            if text.strip():
                scores.append((score, len(text)))
        total = sum(size for _, size in scores)
        confidence = sum(score * size for score, size in scores) / total if total else 0
        return Reading(PAGE.join(t.replace("\f", " ") for t in texts).replace("\r\n", "\n"), round(confidence, 2), len(pdf), "tesseract" if scanned else "text")
    except pypdfium2.PdfiumError as exc:
        raise Unreadable("Une page de ce PDF est endommagée.") from exc
    finally:
        pdf.close()


def open_image(content: bytes) -> Image.Image:
    try:
        image = Image.open(io.BytesIO(content), formats=("PNG", "JPEG"))
        if image.width * image.height > MAX_PIXELS:
            raise Unreadable("Cette image est trop grande pour être lue.")
        return ImageOps.exif_transpose(image).convert("L")
    except (UnidentifiedImageError, OSError, SyntaxError, ValueError, Image.DecompressionBombError) as exc:
        raise Unreadable("Cette image est endommagée.") from exc


def recognize(image: Image.Image, languages: str, timeout: int) -> tuple[str, float]:
    """The text of an image, line by line, and the average confidence of its words."""
    png = io.BytesIO()
    image.save(png, "PNG")
    done = subprocess.run(["tesseract", "stdin", "stdout", "-l", languages, "--psm", "4", "tsv"], input=png.getvalue(), capture_output=True, timeout=timeout)
    if done.returncode:
        raise RuntimeError(done.stderr.decode("utf-8", "replace")[-500:])
    lines, scores = defaultdict(list), []
    for row in csv.DictReader(io.StringIO(done.stdout.decode("utf-8", "replace")), delimiter="\t", quoting=csv.QUOTE_NONE):
        if row["level"] == "5" and row["text"].strip():
            lines[row["block_num"], row["par_num"], row["line_num"]].append(row["text"])
            scores.append((float(row["conf"]), len(row["text"])))
    total = sum(size for _, size in scores)
    return "\n".join(" ".join(words) for words in lines.values()), round(sum(c * n for c, n in scores) / total / 100, 2) if total else 0.0


# Meaning ---------------------------------------------------------------------------------------

def plain(text: str) -> str:
    """Lower case without accents, same length: positions stay valid."""
    return "".join(unicodedata.normalize("NFD", c)[0] for c in text).lower()


TYPES = [  # the first title found near the top wins, then any mention
    ("credit_note", r"\b(facture d.avoir|avoir n|credit note)"), ("payslip", r"\b(bulletin de (paie|salaire)|net a payer avant impot)"),
    ("purchase_order", r"\b(bon de commande|purchase order)"), ("quote", r"\b(devis|quotation|proposition commerciale)\b"),
    ("bank_details", r"\b(releve d.identite bancaire|rib)\b"), ("contract", r"\b(contrat|convention|avenant)\b"),
    ("invoice", r"\b(facture|invoice)\b"), ("receipt", r"\b(ticket|recu|carte bancaire|cb sans contact)\b"),
]


def classify(text: str) -> str:
    words = plain(text)
    top = [(m.start(), kind) for kind, pattern in TYPES if (m := re.search(pattern, words[:1500]))]
    # At the same place, the order of the list decides: "facture d'avoir" is a credit note.
    return min(top, key=lambda found: found[0])[1] if top else "other"


AMOUNT = re.compile(r"(?<![\d,.])(\d{1,3}(?:[ .\u00a0\u202f]\d{3})+|\d+)[,.](\d{2})(?!\d|[,.]\d| ?%)")
MONTHS = {m: n for n, m in enumerate(("janvier", "fevrier", "mars", "avril", "mai", "juin", "juillet", "aout", "septembre", "octobre", "novembre", "decembre"), 1)}
DATE = re.compile(rf"\b(\d{{1,2}})(?:[/.-](\d{{1,2}})[/.-]|(?:er)? ({'|'.join(MONTHS)}) )(\d{{4}}|\d{{2}})\b")
LABELS = {
    "total_ttc": r"(total|montant|net)( general)?( a payer)?( (en )?(ttc|toutes taxes comprises))|net a payer|total a payer|montant du",
    "total_ht": r"(total|montant|sous.total)( general)?( net)? (ht|hors taxes?|h\.t\.?)",
    "total_vat": r"(total|montant)( de la)? (tva|t\.v\.a\.?)|\btva\b",
}
CENT = Decimal("0.01")


def amounts(line: str) -> list[Decimal]:
    return [Decimal(re.sub(r"\D", "", whole) + "." + cents) for whole, cents in AMOUNT.findall(line)]


def dates(line: str) -> list[date]:
    found = []
    for day, month, name, year in DATE.findall(line):
        try:
            found.append(date(int(year) + (2000 if len(year) == 2 else 0), int(month or MONTHS[name]), int(day)))
        except ValueError:
            pass
    return found


def invoice_fields(text: str) -> dict[str, tuple[str, float]]:
    """Field: (value, confidence). Amounts are trusted when they add up."""
    lines = [line for line in text.splitlines() if line.strip()]
    low = [plain(line) for line in lines]
    fields: dict[str, tuple[str, float]] = {}

    totals: dict[str, list[Decimal]] = {key: [] for key in LABELS}
    for i, line in enumerate(low):
        for key, label in LABELS.items():
            match = re.search(label, line)
            if not match:
                continue
            values = amounts(line[match.end():])
            # Label alone on its line: the amount is on the next one.
            if not values and not re.search(r"\d", line[match.end():]) and i + 1 < len(low) and not re.search(r"[a-z]{4}", low[i + 1]):
                values = amounts(low[i + 1])
            if values:
                totals[key].append(values[-1] if key != "total_ht" else values[0])
            break  # "total TVA" is not a total before tax
    exact = next(((ht, vat, ttc) for ttc in reversed(totals["total_ttc"]) for ht in reversed(totals["total_ht"]) for vat in reversed([*totals["total_vat"], ttc - ht])
                  if ht <= ttc and abs(ht + vat - ttc) <= CENT and vat in totals["total_vat"]), None)
    if exact:
        fields |= {key: (f"{value:.2f}", 1.0) for key, value in zip(("total_ht", "total_vat", "total_ttc"), exact)}
    else:
        fields |= {key: (f"{values[-1]:.2f}", 0.6) for key, values in totals.items() if values}

    for line, original in zip(low, lines):
        match = re.search(r"(?:facture|invoice|avoir)(?: de vente)?\s*(?:n\s*[°ºo.]\s*:?|numero\s*:?|#|:)?\s*([a-z0-9][a-z0-9/_.-]*\d[a-z0-9/_-]*)", line)
        match = match or re.search(r"\bn\s*[°ºo.]\s*(?:de )?facture\s*:?\s*([a-z0-9][a-z0-9/_.-]*\d[a-z0-9/_-]*)", line)
        if match and not DATE.fullmatch(match[1]):
            fields["number"] = (original[match.start(1):match.end(1)], 0.9)
            break
    due = next((found[-1] for line in low if re.search(r"echeance|a regler (avant|le)|payable (avant|le)|date limite", line) and (found := dates(line))), None)
    issued = next((found[0] for line in low if re.search(r"\bdate\b|\ble\b|emi(s|ssion)|facture", line) and not re.search(r"echeance|livraison|prestation|commande", line)
                   and (found := dates(line))), None)
    guess = issued or next((d for line in low for d in dates(line)), None)
    if guess:
        fields["invoice_date"] = (guess.isoformat(), 0.9 if issued else 0.5)
    if due and (not guess or due >= guess):
        fields["due_date"] = (due.isoformat(), 0.9)

    for siren in sirens(text)[:1]:
        fields["siren"] = (siren, 0.9)
    for iban in ibans(text)[:1]:
        fields["iban"] = (iban, 1.0)  # its key was checked
    return fields


def sirens(text: str) -> list[str]:
    """SIREN numbers, also from SIRET and French VAT numbers, near a word that announces them. Their key is checked."""
    found = []
    for match in re.finditer(r"(?:siren|siret|r\.?c\.?s\.?|tva)[^\d\n]{0,40}((?:\d[ .\u00a0]?){9,14})", plain(text)):
        digits = re.sub(r"\D", "", match[1])
        for candidate in (digits[:9], digits[2:11] if len(digits) == 11 else ""):
            try:
                if candidate and _siren(candidate) and candidate not in found:
                    found.append(candidate)
                    break
            except ValueError:
                pass
    return found


def ibans(text: str) -> list[str]:
    found = []
    for match in re.finditer(r"\b[A-Z]{2}\d{2}(?:[ \u00a0]?[A-Z0-9]{4}){2,7}(?:[ \u00a0]?[A-Z0-9]{1,3})?\b", text):
        try:
            iban = _iban(match[0])
        except ValueError:
            continue
        if iban not in found:
            found.append(iban)
    return found


CLEAN = {"invoice_date": _exact_date, "due_date": _exact_date, "total_ht": _exact_amount, "total_vat": _exact_amount, "total_ttc": _exact_amount,
         "siren": lambda text: _siren(text[:9]) if text else "", "iban": lambda text: _iban(text) if text else ""}
