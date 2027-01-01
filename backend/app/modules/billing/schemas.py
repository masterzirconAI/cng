from datetime import date
from decimal import Decimal
from typing import Annotated, Literal
from uuid import UUID

from pydantic import AfterValidator, BaseModel, ConfigDict, EmailStr, Field, StringConstraints

Text = Annotated[str, StringConstraints(strip_whitespace=True, max_length=2000)]
Required = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=500)]
Country = Annotated[str, StringConstraints(to_upper=True, pattern=r"^[A-Za-z]{2}$")]
EinvoiceAddress = Annotated[str, StringConstraints(strip_whitespace=True, pattern=r"^[A-Za-z0-9_.-]{0,125}$"), Field(description="On the network of approved platforms. Empty: the SIREN")]
Terms = Annotated[int, Field(ge=0, le=60)]
Money = Annotated[Decimal, Field(ge=0, max_digits=12, decimal_places=2)]


def _vat_rate(value: Decimal) -> Decimal:
    if value not in {Decimal(r) for r in ("0", "2.1", "5.5", "10", "20")}:
        raise ValueError("Taux de TVA inconnu")
    return value


def _siren(value: str) -> str:
    """Nine digits with a valid Luhn key; spaces are accepted."""
    digits = "".join(value.split())
    if not digits:
        return ""
    if not (digits.isascii() and digits.isdigit() and len(digits) == 9):
        raise ValueError("Le SIREN comporte 9 chiffres")
    doubled = (int(c) * (1 + i % 2) for i, c in enumerate(digits))
    if sum(n - 9 if n > 9 else n for n in doubled) % 10:
        raise ValueError("Ce SIREN n'est pas valide")
    return digits


VatRate = Annotated[Decimal, AfterValidator(_vat_rate)]
Siren = Annotated[str, AfterValidator(_siren)]


class Input(BaseModel):
    model_config = ConfigDict(extra="forbid")


class CompanyProfile(Input):
    legal_name: Annotated[Required, Field(min_length=2)]
    legal_form: Text = ""
    share_capital: Text = ""
    siren: Annotated[Siren, Field(min_length=9)]
    rcs: Text = ""
    vat_number: Text = ""
    address: Required
    postal_code: Required
    city: Required
    country_code: Country = "FR"
    email: Text = ""
    phone: Text = ""
    iban: Text = ""
    vat_exempt: bool = False
    vat_exempt_note: Required = "TVA non applicable, art. 293 B du CGI"
    vat_on_debits: bool = False
    payment_terms_days: Terms = 30
    einvoice_address: EinvoiceAddress = ""
    late_penalty: Required = "Taux de refinancement de la BCE majoré de 10 points"


class Customer(Input):
    kind: Literal["company", "individual"] = "company"
    name: Required
    email: Text = ""
    phone: Text = ""
    siren: Siren = ""
    vat_number: Text = ""
    address: Text = ""
    postal_code: Text = ""
    city: Text = ""
    country_code: Country = "FR"
    delivery_address: Text = ""
    einvoice_address: EinvoiceAddress = ""
    payment_terms_days: Terms | None = None
    archived: bool = False


class Product(Input):
    name: Required
    item_kind: Literal["goods", "service"] = "service"
    unit: Required = "unité"
    unit_price: Money
    vat_rate: VatRate = Decimal(20)
    stock_item_id: UUID | None = None  # leaves the stock when the invoice is issued
    archived: bool = False


class Line(Input):
    description: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=2000)]
    item_kind: Literal["goods", "service"] = "service"
    quantity: Annotated[Decimal, Field(gt=0, max_digits=12, decimal_places=3)]
    unit: Required = "unité"
    unit_price: Money
    discount_percent: Annotated[Decimal, Field(ge=0, le=100, decimal_places=2)] = Decimal(0)
    vat_rate: VatRate
    product_id: UUID | None = None


class DocumentUpdate(Input):
    customer_id: UUID
    service_date: date | None = None
    purchase_order: Text = ""
    vat_category: Literal["E", "AE", "K", "G"] = Field(default="E", description="Lines without VAT: E exempt, AE reverse charge, K delivery inside the European Union, G export")
    vat_note: Text = ""
    notes: Text = ""
    lines: Annotated[list[Line], Field(max_length=200)] = []


class DocumentCreate(DocumentUpdate):
    entity_id: UUID
    kind: Literal["quote", "invoice"]


class QuoteAnswer(Input):
    accepted: bool


class Payment(Input):
    amount: Annotated[Decimal, Field(gt=0, max_digits=14, decimal_places=2)]
    paid_on: date
    method: Literal["transfer", "card", "check", "cash", "direct_debit", "other"] = "transfer"
    reference: Text = ""


TemplateCode = Literal["quote", "invoice", "credit_note", "reminder_1", "reminder_2", "reminder_3"]
Subject = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=200, pattern=r"^[^\r\n]+$")]
MailBody = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=5000)]


class MailTemplate(BaseModel):
    subject: Subject
    body: MailBody = Field(description="{numero}, {montant}, {reste}, {echeance}, {retard}, {client} and {societe} are replaced")
    days: Annotated[int, Field(ge=1, le=365)] | None = Field(default=None, description="Reminders: days after the due date. Null: not used")


class Mailing(BaseModel):
    level: Annotated[int, Field(ge=0, le=3)] = 0
    recipient: EmailStr
    subject: Subject
    body: MailBody


class Hold(BaseModel):
    held: bool
