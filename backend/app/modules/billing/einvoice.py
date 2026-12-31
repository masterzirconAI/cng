"""Factur-X: the PDF of an invoice, with its data in the EN 16931 format that approved platforms read."""
from decimal import ROUND_HALF_UP, Decimal
from io import BytesIO

from facturx import generate_from_binary, generate_xml
from PIL import ImageCms
from pypdf import PdfReader, PdfWriter
from pypdf.generic import ArrayObject, DictionaryObject, NameObject, NumberObject, StreamObject, TextStringObject

# UN/ECE codes of the usual units. The others are sent as "unit"; the text of the line keeps the word.
UNITS = {
    "jour": "DAY", "jours": "DAY", "j": "DAY", "heure": "HUR", "heures": "HUR", "h": "HUR", "minute": "MIN", "minutes": "MIN", "semaine": "WEE", "semaines": "WEE",
    "mois": "MON", "an": "ANN", "année": "ANN", "kg": "KGM", "g": "GRM", "tonne": "TNE", "tonnes": "TNE", "t": "TNE", "m": "MTR", "ml": "MTR", "km": "KMT",
    "m²": "MTK", "m2": "MTK", "m³": "MTQ", "m3": "MTQ", "l": "LTR", "litre": "LTR", "litres": "LTR", "kwh": "KWH", "forfait": "LS", "lot": "XLT",
}
REASONS = {"E": "Exonération de TVA", "AE": "Autoliquidation", "K": "Livraison intracommunautaire", "G": "Exportation hors de l'Union européenne"}
REASON_CODES = {"AE": "VATEX-EU-AE", "K": "VATEX-EU-IC", "G": "VATEX-EU-G"}
CENT = Decimal("0.01")


def obstacle(doc: dict) -> str | None:
    """Why a document has no electronic data, or nothing when it has."""
    if doc["kind"] == "quote" or doc["status"] == "draft":
        return "Le format électronique concerne les factures et les avoirs émis."
    if doc["customer"]["kind"] != "company":
        return "Client particulier : la facture électronique ne concerne que les entreprises."
    if not _address(doc["customer"]):
        return "Client étranger sans e-mail ni adresse électronique : seul le PDF simple est disponible."
    return None


def _address(party: dict) -> tuple[str, str] | None:
    if party.get("einvoice_address") or party["siren"]:
        return party.get("einvoice_address") or party["siren"], "0225"
    return (party["email"], "EM") if party["email"] else None


def _party(party: dict) -> dict:
    address = _address(party)
    lines = [x.strip() for x in party["address"].splitlines() if x.strip()]
    data = {
        "name": party.get("name") or party["legal_name"], "country_code": party["country_code"], "city": party["city"], "postcode": party["postal_code"],
        "addr_l1": lines[0], "addr_l2": lines[1] if len(lines) > 1 else "", "addr_l3": ", ".join(lines[2:]),
        "vat_identifier": "".join(party["vat_number"].split()), "einvoicing_addr": address[0] if address else "", "einvoicing_addr_schemeid": address[1] if address else "",
    }
    if party["siren"]:
        data |= {"legal_identifier": party["siren"], "legal_identifier_schemeid": "0002"}
    return {k: v for k, v in data.items() if v}


def build_xml(doc: dict, source: dict | None = None) -> bytes:
    """`source` is the invoice of a credit note. The payments received since are not included: an issued document never changes."""
    seller, customer = doc["seller"], doc["customer"]
    credit, exempt = doc["kind"] == "credit_note", seller["vat_exempt"]
    goods = {line["item_kind"] for line in doc["lines"]}
    zero = "E" if exempt else doc["vat_category"]
    reason = seller["vat_exempt_note"] if exempt else doc["vat_note"] or REASONS[zero]
    code = "VATEX-FR-FRANCHISE" if exempt else REASON_CODES.get(zero)

    def category(rate) -> str:
        return "S" if Decimal(str(rate)) else zero

    rows = []
    for line in doc["lines"]:
        quantity, price, total = (Decimal(str(line[k])) for k in ("quantity", "unit_price", "total_ht"))
        name, _, more = line["description"].partition("\n")
        row = {
            "BT-126": str(line["position"]), "BT-129": f"{quantity.normalize():f}", "BT-130": UNITS.get(line["unit"].strip().lower(), "C62"), "BT-131": f"{total:.2f}",
            "BT-146": f"{price:.2f}", "BT-151": category(line["vat_rate"]), "BT-152": f'{Decimal(str(line["vat_rate"])):.2f}', "BT-153": name.strip()[:250],
        }
        if more.strip() or len(name.strip()) > 250:
            row["BT-154"] = line["description"]
        discount = (quantity * price).quantize(CENT, ROUND_HALF_UP) - total
        if discount:
            row["BG-27"] = [{"amount": f"{discount:.2f}", "reason": "Remise", "reason_code": "95"}]
        rows.append(row)

    vat = []
    for part in doc["vat_breakdown"]:
        entry = {"BT-116": f'{Decimal(str(part["base"])):.2f}', "BT-117": f'{Decimal(str(part["vat"])):.2f}', "BT-118": category(part["rate"]), "BT-119": f'{Decimal(str(part["rate"])):.2f}'}
        if not Decimal(str(part["rate"])):
            entry |= {"BT-120": reason} | ({"BT-121": code} if code else {})
        vat.append(entry)

    total = {k: f"{Decimal(str(doc[k])):.2f}" for k in ("total_ht", "total_vat", "total_ttc")}
    invoicer = _party(seller)
    if "vat_identifier" not in invoicer:
        invoicer["tax_identifier"] = seller["siren"]  # a seller without VAT number
    legal = " ".join(x for x in (seller["legal_form"], f'au capital de {seller["share_capital"]}' if seller["share_capital"] else "", seller["rcs"]) if x)
    if legal:
        invoicer["legal_info"] = legal
    data = {
        "BT-1": doc["number"], "BT-2": doc["issue_date"], "BT-3": "381" if credit else "380", "BT-5": "EUR",
        "BT-23": "M1" if len(goods) > 1 else "B1" if goods == {"goods"} else "S1",
        "BG-1": [
            {"BT-21": "BAR", "BT-22": "B2B" if customer["country_code"] == "FR" else "B2BINT"},
            {"BT-21": "PMD", "BT-22": f'Pénalités de retard : {seller["late_penalty"]}, exigibles sans rappel.'},
            {"BT-21": "PMT", "BT-22": "Indemnité forfaitaire pour frais de recouvrement en cas de retard : 40 €."},
            {"BT-21": "AAB", "BT-22": "Escompte pour paiement anticipé : néant."},
        ] + ([{"BT-22": doc["notes"]}] if doc["notes"] else []),
        "BG-4": invoicer, "BG-7": _party(customer), "BG-23": vat, "BG-25": rows,
        "BT-72": doc["service_date"] or (source or {}).get("service_date") or doc["issue_date"],
        "BT-106": total["total_ht"], "BT-109": total["total_ht"], "BT-110": total["total_vat"], "BT-112": total["total_ttc"], "BT-115": total["total_ttc"],
    }
    if zero == "K" and any(v["BT-118"] == "K" for v in vat):
        data["BG-13"] = {k: v for k, v in data["BG-7"].items() if k in ("name", "country_code", "city", "postcode", "addr_l1", "addr_l2", "addr_l3")}
    if doc["purchase_order"]:
        data["BT-13"] = doc["purchase_order"]
    if not exempt and "service" in goods:
        data["BT-8"] = "invoice" if seller["vat_on_debits"] else "payment"  # when the VAT becomes due
    if credit:
        data["BG-3"] = [{"BT-25": source["number"], "BT-26": source["issue_date"]}]
    else:
        data["BT-9"] = doc["due_date"]
        if seller["iban"]:
            data |= {"BT-81": "30", "BT-84": "".join(seller["iban"].split()), "BT-83": doc["number"]}
    return _bytes(generate_xml(data, flavor="factur-x", level="en16931", check_xsd=True, check_schematron=False))


def _bytes(xml) -> bytes:
    return xml if isinstance(xml, bytes) else xml.encode()


def _archivable(pdf: bytes) -> bytes:
    """Declares the colours, as PDF/A asks."""
    writer = PdfWriter(clone_from=PdfReader(BytesIO(pdf)))
    profile = StreamObject()
    profile.set_data(ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes())
    profile[NameObject("/N")] = NumberObject(3)
    writer._root_object[NameObject("/OutputIntents")] = ArrayObject([DictionaryObject({
        NameObject("/Type"): NameObject("/OutputIntent"), NameObject("/S"): NameObject("/GTS_PDFA1"),
        NameObject("/OutputConditionIdentifier"): TextStringObject("sRGB"), NameObject("/DestOutputProfile"): writer._add_object(profile.flate_encode()),
    })])
    out = BytesIO()
    writer.write(out)
    return out.getvalue()


def embed(pdf: bytes, xml: bytes, doc: dict) -> bytes:
    title = f'{"Avoir" if doc["kind"] == "credit_note" else "Facture"} {doc["number"]}'
    return generate_from_binary(_archivable(pdf), xml, flavor="factur-x", level="en16931", check_xsd=False, lang="fr-FR", pdf_metadata={
        "author": doc["seller"]["legal_name"], "title": title, "subject": title, "keywords": "Factur-X",
    })
