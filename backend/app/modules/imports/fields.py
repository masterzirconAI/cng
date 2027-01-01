"""What each kind of file holds: the columns, the names they often have elsewhere, and how a cell becomes a value."""
import re
import unicodedata
from dataclasses import dataclass, field
from datetime import date, datetime

from pydantic import BaseModel, ValidationError

from ..billing.schemas import Customer, Product
from ..crm.schemas import Lead
from ..inventory.router import StockItem
from ..people.schemas import Employee
from ..procurement.schemas import Supplier


@dataclass(frozen=True)
class Column:
    key: str
    label: str
    example: object = ""
    also: str = ""  # other titles, separated by |
    kind: str = "text"  # text, money, number, integer, date, boolean, choice, digits, country
    choices: dict[str, str] = field(default_factory=dict)  # value: label
    required: bool = False
    help: str = ""


@dataclass(frozen=True)
class Kind:
    label: str
    permission: str
    feature: str
    schema: type[BaseModel]
    columns: tuple[Column, ...]
    matched_by: str
    extra: frozenset[str] = frozenset()  # read by the database, not part of the form


SIREN = Column("siren", "SIREN", "552100554", "siret|n° siren|numéro siren|n° siret", "digits", help="9 chiffres. Un SIRET est accepté.")
VAT = Column("vat_number", "N° de TVA", "FR03552100554", "tva intracommunautaire|n° tva intracommunautaire|numéro de tva|tva intracom")
EMAIL = Column("email", "E-mail", "contact@exemple.fr", "email|mail|courriel|adresse e-mail|adresse email")
PHONE = Column("phone", "Téléphone", "01 42 00 00 00", "tel|tél|téléphone fixe|portable|mobile|phone", "phone")
ADDRESS = (
    Column("address", "Adresse", "12 rue des Lilas", "rue|adresse 1|adresse ligne 1|address"),
    Column("postal_code", "Code postal", "75011", "cp|zip|code postal ville", "postal"),
    Column("city", "Ville", "Paris", "commune|city"),
    Column("country_code", "Pays", "FR", "code pays|country", "country", help="Le nom du pays ou son code à deux lettres. Vide : France."),
)

KINDS = {
    "customers": Kind("Clients", "finance.manage", "finance", Customer, (
        Column("name", "Nom", "Boulangerie Martin", "raison sociale|client|société|entreprise|nom du client|nom ou raison sociale|dénomination", required=True),
        Column("kind", "Type", "Entreprise", "type de client|catégorie", "choice", {"company": "Entreprise", "individual": "Particulier"}, help="Entreprise ou Particulier. Vide : entreprise."),
        SIREN, VAT, EMAIL, PHONE, *ADDRESS,
        Column("delivery_address", "Adresse de livraison", "", "livraison"),
        Column("einvoice_address", "Adresse de facturation électronique", "", "", help="Vide : le SIREN."),
        Column("payment_terms_days", "Délai de paiement (jours)", 30, "délai|délai de paiement|échéance|conditions de paiement", "integer", help="60 jours au plus. Vide : votre délai habituel."),
    ), "le SIREN, sinon le nom"),
    "products": Kind("Produits et services", "finance.manage", "finance", Product, (
        Column("name", "Désignation", "Conseil, journée", "nom|libellé|produit|article|service|description", required=True),
        Column("item_kind", "Nature", "Service", "type|bien ou service", "choice", {"service": "Service", "goods": "Bien"}, help="Bien ou Service. Vide : service."),
        Column("unit", "Unité", "jour", "unité de vente|unite"),
        Column("unit_price", "Prix unitaire HT", 480, "prix ht|prix|pu ht|prix de vente|prix de vente ht|tarif|prix unitaire", "money", required=True),
        Column("vat_rate", "TVA (%)", 20, "tva|taux de tva|taux tva", "number", help="20, 10, 5,5, 2,1 ou 0. Vide : 20."),
    ), "la désignation"),
    "suppliers": Kind("Fournisseurs", "procurement.manage", "procurement", Supplier, (
        Column("code", "Code", "FOURN01", "code fournisseur|référence|n° fournisseur|compte", required=True, help="Lettres, chiffres, tiret et souligné."),
        Column("name", "Nom", "Papeterie Durand", "raison sociale|fournisseur|société|nom du fournisseur", required=True),
        SIREN, VAT, EMAIL, PHONE, *ADDRESS,
        Column("iban", "IBAN", "FR7630006000011234567890189", "rib|compte bancaire", help="Chaque IBAN modifié a sa ligne dans le journal d'audit."),
        Column("vat_on_payment", "TVA sur paiement", "Non", "tva sur les encaissements", "boolean", help="Oui pour un prestataire de services sans option sur les débits."),
        Column("payment_terms_days", "Délai de paiement (jours)", 30, "délai|délai de paiement|échéance|conditions de paiement", "integer"),
    ), "le code"),
    "stock_items": Kind("Articles en stock", "inventory.manage", "inventory", StockItem, (
        Column("sku", "Référence", "VIS-M6", "sku|code|code article|réf|ref", required=True, help="Lettres, chiffres, tiret et souligné."),
        Column("name", "Désignation", "Vis M6 inox", "nom|libellé|article|description", required=True),
        Column("unit", "Unité", "boîte", "unité de stock|unite"),
        Column("min_quantity", "Stock minimum", 10, "seuil|seuil d'alerte|stock mini|stock min", "number"),
    ), "la référence"),
    "employees": Kind("Salariés", "hr.employee.manage", "hr", Employee, (
        Column("employee_number", "Matricule", "S001", "n° salarié|numéro|code salarié|matricule salarié", required=True),
        Column("first_name", "Prénom", "Camille", "", required=True),
        Column("last_name", "Nom", "Bernard", "nom de famille|nom d'usage", required=True),
        EMAIL,
        Column("job_title", "Poste", "Comptable", "fonction|emploi|intitulé du poste|métier"),
        Column("department", "Service", "", "département|équipe|code service", help="Le code ou le nom d'un service déjà créé dans CNG."),
        Column("manager", "Matricule du responsable", "", "responsable|manager", help="Sa ligne doit être placée plus haut dans le fichier, ou sa fiche déjà exister."),
        Column("hire_date", "Date d'embauche", date(2025, 9, 1), "embauche|date d'entrée|entrée|date entrée", "date"),
        Column("weekly_hours", "Heures par semaine", 35, "horaire hebdomadaire|heures hebdo|durée du travail", "number", help="Vide : 35."),
    ), "le matricule", frozenset({"department", "manager"})),
    "leads": Kind("Prospects", "crm.manage", "crm", Lead, (
        Column("company_name", "Entreprise", "Garage Petit", "société|raison sociale|nom|prospect|nom de l'entreprise", required=True),
        Column("contact_name", "Contact", "Dominique Petit", "nom du contact|interlocuteur|personne"),
        EMAIL, PHONE,
        Column("source", "Origine", "Salon", "source|provenance|canal"),
        Column("notes", "Notes", "", "commentaire|commentaires|remarques"),
    ), "l'entreprise et l'e-mail"),
}

COUNTRIES = {name: code for code, names in {
    "FR": "france", "BE": "belgique|belgium", "CH": "suisse|switzerland", "LU": "luxembourg", "DE": "allemagne|germany", "ES": "espagne|spain", "IT": "italie|italy",
    "PT": "portugal", "NL": "pays-bas|netherlands", "GB": "royaume-uni|united kingdom|uk", "IE": "irlande|ireland", "AT": "autriche|austria", "PL": "pologne|poland",
    "MC": "monaco", "MA": "maroc|morocco", "DZ": "algérie|algeria", "TN": "tunisie|tunisia", "SN": "sénégal|senegal", "CI": "côte d'ivoire|ivory coast", "CA": "canada",
    "US": "états-unis|etats-unis|usa|united states",
}.items() for name in names.split("|")}


def plain(text) -> str:
    """Without accents, case or punctuation, to compare titles and choices."""
    text = unicodedata.normalize("NFD", str(text or "")).encode("ascii", "ignore").decode().lower()
    return " ".join(re.sub(r"[^a-z0-9]+", " ", text).split())


def guess(kind: Kind, titles: list) -> dict[str, int]:
    """The column of the file that holds each field, from its title."""
    found, names = {}, [plain(t) for t in titles]
    for exact in (True, False):
        for column in kind.columns:
            wanted = [plain(column.label)] if exact else [plain(a) for a in (column.key, *column.also.split("|")) if a]
            for name in wanted:
                at = next((i for i, n in enumerate(names) if n == name and i not in found.values()), None)
                if at is not None and column.key not in found:
                    found[column.key] = at
    return found


def convert(column: Column, value):
    """The value of a cell for the form of the field. Raises ValueError with what to correct."""
    if isinstance(value, bool):
        value = "oui" if value else "non"
    if column.kind in ("money", "number", "integer"):
        return _number(value, column.kind)
    if column.kind == "date":
        return _date(value)
    text = _text(value)
    if column.kind == "boolean":
        word = plain(text)
        if word in ("oui", "o", "vrai", "true", "yes", "x", "1"):
            return True
        if word in ("non", "n", "faux", "false", "no", "0"):
            return False
        raise ValueError("indiquez Oui ou Non")
    if column.kind == "choice":
        word = plain(text)
        for key, label in column.choices.items():
            if word in (key, plain(label), plain(label) + "s"):
                return key
        raise ValueError(f"indiquez {' ou '.join(column.choices.values())}")
    if column.kind == "country":
        word = text.strip().lower()
        return text.upper() if len(text) == 2 else COUNTRIES.get(word) or _unknown_country()
    if column.kind == "digits":
        digits = re.sub(r"[\s.]", "", text)
        return digits[:9] if digits.isdigit() and len(digits) == 14 else digits
    if isinstance(value, (int, float)):  # a spreadsheet drops the leading zero
        if column.kind == "phone" and len(text) == 9 and text.isdigit():
            return "0" + text
        if column.kind == "postal" and len(text) == 4 and text.isdigit():
            return "0" + text
    return text


def _unknown_country():
    raise ValueError("pays inconnu, indiquez son code à deux lettres")


def _text(value) -> str:
    if isinstance(value, float) and value.is_integer():
        value = int(value)
    if isinstance(value, datetime):
        value = value.date()
    return str(value).strip()


def _number(value, kind: str) -> str:
    if isinstance(value, (datetime, date)):
        raise ValueError("indiquez un nombre")
    text = re.sub(r"[\s\u00a0\u202f€%]|jours?$|j$", "", _text(value))
    if "," in text:
        text = text.replace(".", "").replace(",", ".")
    if not re.fullmatch(r"-?\d+(\.\d+)?", text):
        raise ValueError("indiquez un nombre")
    number = round(float(text), 2 if kind == "money" else 3)
    if kind == "integer" and number != int(number):
        raise ValueError("indiquez un nombre entier")
    return str(int(number)) if number == int(number) else repr(number)


def _date(value) -> str:
    if isinstance(value, datetime):
        return value.date().isoformat()
    if isinstance(value, date):
        return value.isoformat()
    for pattern in ("%d/%m/%Y", "%Y-%m-%d", "%d-%m-%Y", "%d.%m.%Y", "%d/%m/%y"):
        try:
            return datetime.strptime(_text(value), pattern).date().isoformat()
        except ValueError:
            pass
    raise ValueError("indiquez une date comme 31/12/2026")


def read_line(kind: Kind, cells: list, columns: dict[str, int], entity_id: str | None) -> tuple[dict, list[str], list[str]]:
    """The full record, the fields the line fills, and what is wrong with it."""
    values, problems = {}, []
    for column in kind.columns:
        at = columns.get(column.key)
        cell = cells[at] if at is not None and at < len(cells) else None
        if cell in (None, ""):
            if column.required:
                problems.append(f"{column.label} : à remplir")
            continue
        try:
            values[column.key] = convert(column, cell)
        except ValueError as exc:
            problems.append(f"{column.label} : {exc}")
    if problems:
        return {}, [], problems
    extra = {k: values[k] for k in kind.extra if k in values}
    form = {k: v for k, v in values.items() if k not in kind.extra}
    if kind.schema is Employee:
        form["entity_id"] = entity_id
    try:
        record = kind.schema.model_validate(form).model_dump(mode="json") | extra
    except ValidationError as exc:
        labels = {c.key: c.label for c in kind.columns}
        return {}, [], [f"{labels.get(str(e['loc'][0]), e['loc'][0])} : {_french(e)}" for e in exc.errors()]
    return record, list(values), []


def _french(error: dict) -> str:
    if error["type"] == "value_error":
        return str(error.get("ctx", {}).get("error", "")) if "email" not in error["msg"] else "cette adresse n'est pas valide"
    limits = error.get("ctx", {})
    for key, text in (("le", "{} au plus"), ("ge", "{} au moins"), ("gt", "plus de {}"), ("max_length", "{} caractères au plus"), ("decimal_places", "{} décimales au plus")):
        if key in limits:
            return text.format(limits[key])
    return "valeur refusée"
