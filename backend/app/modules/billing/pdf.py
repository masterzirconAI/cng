"""PDF of an issued document, built only from the frozen data stored with it."""
from datetime import date
from decimal import Decimal
from io import BytesIO
from pathlib import Path
from xml.sax.saxutils import escape

from reportlab.lib import colors
from reportlab.lib.enums import TA_RIGHT
from reportlab.lib.pagesizes import A4
from reportlab.lib.styles import ParagraphStyle
from reportlab.lib.units import mm
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.platypus import KeepTogether, Paragraph, SimpleDocTemplate, Spacer, Table, TableStyle

# Same widths as Helvetica, but included in the file, as the electronic invoice asks (PDF/A-3).
FONT, BOLD = "Liberation", "Liberation-Bold"
for _name, _file in ((FONT, "LiberationSans-Regular.ttf"), (BOLD, "LiberationSans-Bold.ttf")):
    pdfmetrics.registerFont(TTFont(_name, Path(__file__).parents[2] / "fonts" / _file))

TITLES = {"quote": "Devis", "invoice": "Facture", "credit_note": "Avoir"}
INK, GREY, RULE = colors.HexColor("#17233c"), colors.HexColor("#5d6b84"), colors.HexColor("#d9e0ec")
BODY = ParagraphStyle("body", fontName=FONT, fontSize=9, leading=12.5, textColor=INK)
SMALL = ParagraphStyle("small", BODY, fontSize=8, leading=11, textColor=GREY)
RIGHT = ParagraphStyle("right", BODY, alignment=TA_RIGHT)
TITLE = ParagraphStyle("title", BODY, fontName=BOLD, fontSize=18, leading=22)


def number(value, decimals=2) -> str:
    text = f"{Decimal(str(value)):,.{decimals}f}".replace(",", "\u00a0").replace(".", ",")
    return text.rstrip("0").rstrip(",") if decimals == 3 else text


def money(value) -> str:
    return number(value) + "\u00a0€"


def rate(value) -> str:
    return number(value, 3) + "\u00a0%"


def day(value) -> str:
    return date.fromisoformat(value).strftime("%d/%m/%Y") if value else ""


def block(*lines, style=BODY) -> Paragraph:
    """Joins the non-empty lines. Every value is escaped: it may contain markup."""
    return Paragraph("<br/>".join(escape(str(x)).replace("\n", "<br/>") for x in lines if x), style)


def party(p: dict) -> list[str]:
    country = p["country_code"] if p["country_code"] != "FR" else ""
    return [
        p["name"] if "name" in p else p["legal_name"], p["address"], f'{p["postal_code"]} {p["city"]}', country,
        f'SIREN : {p["siren"]}' if p["siren"] else "", f'N° TVA : {p["vat_number"]}' if p["vat_number"] else "",
    ]


def legal_notes(doc: dict, source: dict | None) -> list[str]:
    seller, customer = doc["seller"], doc["customer"]
    kinds = {line["item_kind"] for line in doc["lines"]}
    notes = []
    if seller["vat_exempt"]:
        notes.append(seller["vat_exempt_note"])
    if doc["vat_note"]:
        notes.append(doc["vat_note"])
    if source:
        notes.append(f'Avoir sur la facture {source["number"]} du {day(source["issue_date"])}.')
    if doc["kind"] == "quote":
        notes.append(f'Devis valable jusqu\'au {day(doc["due_date"])}. Date et signature du client, précédées de « Bon pour accord » :')
        return notes
    operation = "Livraison de biens et prestation de services" if len(kinds) > 1 else (
        "Livraison de biens" if kinds == {"goods"} else "Prestation de services")
    notes.append(f"Nature de l'opération : {operation}.")
    if seller["vat_on_debits"] and not seller["vat_exempt"]:
        notes.append("Option pour le paiement de la taxe d'après les débits.")
    if doc["kind"] == "invoice":
        notes.append("Escompte pour paiement anticipé : néant.")
        notes.append(f'Pénalités de retard : {seller["late_penalty"]}, exigibles sans rappel.')
        if customer["kind"] == "company":
            notes.append("Indemnité forfaitaire pour frais de recouvrement en cas de retard : 40 €.")
        if seller["iban"]:
            notes.append(f'Règlement par virement, IBAN : {seller["iban"]}')
    return notes


def build_pdf(title: str, company: dict, story: list) -> bytes:
    """A4 pages with the legal identity of the company at the bottom."""
    identity = " · ".join(x for x in (
        " ".join(x for x in (company["legal_name"], company["legal_form"]) if x),
        f'capital de {company["share_capital"]}' if company["share_capital"] else "",
        f'SIREN {company["siren"]}', company["rcs"], company["email"], company["phone"],
    ) if x)

    def footer(canvas, pdf):
        canvas.saveState()
        p = block(identity, style=SMALL)
        _, height = p.wrap(pdf.width - 25 * mm, 20 * mm)
        p.drawOn(canvas, pdf.leftMargin, 20 * mm - height)
        canvas.setFont(FONT, 8)
        canvas.setFillColor(GREY)
        canvas.drawRightString(A4[0] - pdf.rightMargin, 20 * mm - 9, f"{title} · page {pdf.page}")
        canvas.restoreState()

    out = BytesIO()
    SimpleDocTemplate(
        out, pagesize=A4, title=title, author=company["legal_name"],
        leftMargin=18 * mm, rightMargin=18 * mm, topMargin=18 * mm, bottomMargin=26 * mm,
    ).build(story, onFirstPage=footer, onLaterPages=footer)
    return out.getvalue()


def heading(title: str, dates: list[str], left: list, right: list) -> Table:
    table = Table([[Paragraph(escape(title), TITLE), block(*dates, style=RIGHT)], [left, right]], colWidths=[90 * mm, 84 * mm])
    table.setStyle(TableStyle([("VALIGN", (0, 0), (-1, -1), "TOP"), ("LEFTPADDING", (0, 0), (-1, -1), 0), ("BOTTOMPADDING", (0, 0), (-1, 0), 18)]))
    return table


def lines_table(rows: list, widths: list) -> Table:
    table = Table(rows, colWidths=[w * mm for w in widths], repeatRows=1)
    table.setStyle(TableStyle([
        ("VALIGN", (0, 0), (-1, -1), "TOP"), ("LINEBELOW", (0, 0), (-1, -1), 0.5, RULE),
        ("BACKGROUND", (0, 0), (-1, 0), colors.HexColor("#f1f4fa")),
        ("TOPPADDING", (0, 0), (-1, -1), 5), ("BOTTOMPADDING", (0, 0), (-1, -1), 5),
    ]))
    return table


def totals_table(totals: list) -> Table:
    table = Table(totals, colWidths=[58 * mm, 30 * mm], hAlign="RIGHT")
    table.setStyle(TableStyle([
        ("FONT", (0, 0), (-1, -1), FONT, 9), ("FONT", (0, -1), (-1, -1), BOLD, 11),
        ("TEXTCOLOR", (0, 0), (-1, -1), INK), ("ALIGN", (1, 0), (1, -1), "RIGHT"), ("LINEABOVE", (0, -1), (-1, -1), 0.8, INK),
    ]))
    return table


def render_document(doc: dict, source: dict | None = None) -> bytes:
    seller, customer = doc["seller"], doc["customer"]
    title = f'{TITLES[doc["kind"]]} {doc["number"]}'
    dates = [f'Date d\'émission : {day(doc["issue_date"])}']
    if doc["service_date"]:
        dates.append(f'Date de livraison ou de prestation : {day(doc["service_date"])}')
    if doc["kind"] == "invoice":
        dates.append(f'Échéance : {day(doc["due_date"])}')
    if doc["purchase_order"]:
        dates.append(f'Bon de commande : {doc["purchase_order"]}')

    buyer = [block("CLIENT", style=SMALL), block(*party(customer))]
    if customer["delivery_address"]:
        buyer += [Spacer(1, 2 * mm), block("LIVRAISON", style=SMALL), block(customer["delivery_address"])]
    head = heading(title, dates, [block("ÉMETTEUR", style=SMALL), block(*party(seller))], buyer)

    rows = [[block(h, style=SMALL) for h in ("Désignation", "Quantité", "Prix unit. HT", "Remise", "TVA", "Total HT")]]
    for line in doc["lines"]:
        rows.append([
            block(line["description"]), block(f'{number(line["quantity"], 3)} {line["unit"]}', style=RIGHT),
            block(money(line["unit_price"]), style=RIGHT),
            block(rate(line["discount_percent"]) if Decimal(str(line["discount_percent"])) else "", style=RIGHT),
            block(rate(line["vat_rate"]), style=RIGHT), block(money(line["total_ht"]), style=RIGHT),
        ])
    lines = lines_table(rows, [66, 27, 26, 16, 14, 25])

    totals = [["Total HT", money(doc["total_ht"])]]
    if not seller["vat_exempt"]:
        totals += [[f'TVA {rate(v["rate"])} sur {money(v["base"])}', money(v["vat"])] for v in doc["vat_breakdown"]]
    totals.append(["Total TTC" if doc["kind"] != "credit_note" else "Total TTC de l'avoir", money(doc["total_ttc"])])

    story = [head, Spacer(1, 9 * mm), lines, Spacer(1, 5 * mm), KeepTogether([totals_table(totals)])]
    if doc["notes"]:
        story += [Spacer(1, 6 * mm), block(doc["notes"])]
    story += [Spacer(1, 8 * mm), KeepTogether([block(*legal_notes(doc, source), style=SMALL)])]
    return build_pdf(title, seller, story)
