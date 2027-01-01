from datetime import date
from decimal import Decimal
from typing import Annotated, Literal
from uuid import UUID

from pydantic import AfterValidator, EmailStr, Field, StringConstraints

from ..billing.schemas import Country, Input, MailBody, Money, Required, Siren, Subject, Text, VatRate
from ..people.schemas import Code, Email

Quantity = Annotated[Decimal, Field(gt=0, max_digits=12, decimal_places=3)]
Total = Annotated[Decimal, Field(gt=0, max_digits=14, decimal_places=2)]


def _iban(value: str) -> str:
    iban = "".join(value.split()).upper()
    if not iban:
        return ""
    if not (iban.isascii() and iban.isalnum() and 15 <= len(iban) <= 34) or int("".join(str(int(c, 36)) for c in iban[4:] + iban[:4])) % 97 != 1:
        raise ValueError("Cet IBAN n'est pas valide")
    return iban


class Supplier(Input):
    code: Code
    name: Required
    email: Email = None
    phone: Text = ""
    siren: Siren = ""
    vat_number: Text = ""
    iban: Annotated[Text, AfterValidator(_iban)] = ""
    vat_on_payment: bool = False  # services: the VAT is deducted once the invoice is paid
    address: Text = ""
    postal_code: Text = ""
    city: Text = ""
    country_code: Country = "FR"
    payment_terms_days: Annotated[int, Field(ge=0, le=120)] = 30
    is_active: bool = True


class OrderLine(Input):
    product_id: UUID | None = None  # a stock item: its receipt enters the stock
    description: Required
    quantity: Quantity
    unit: Required = "unité"
    unit_price: Money
    vat_rate: VatRate = Decimal(20)


class Order(Input):
    entity_id: UUID
    supplier_id: UUID
    order_date: date
    expected_date: date | None = None
    notes: Text = ""
    lines: Annotated[list[OrderLine], Field(min_length=1, max_length=200)]


class OrderAction(Input):
    action: Literal["submit", "order", "cancel", "close"]


class ReceivedLine(Input):
    line_id: UUID
    quantity: Quantity


class Receipt(Input):
    received_on: date
    reference: Annotated[str, StringConstraints(strip_whitespace=True, max_length=100)] = ""
    warehouse_id: UUID | None = None  # required when a received line is a stock item
    lines: Annotated[list[ReceivedLine], Field(min_length=1, max_length=200)]


class SupplierInvoice(Input):
    entity_id: UUID
    supplier_id: UUID
    order_id: UUID | None = None
    number: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=100)]
    invoice_date: date
    due_date: date | None = None  # None: the payment terms of the supplier
    total_ht: Money
    total: Total
    kind: Literal["invoice", "credit_note"] = "invoice"  # the amounts of a credit note are positive too


class SupplierPayment(Input):
    paid_on: date
    amount: Total | None = None  # None: all that remains
    method: Literal["transfer", "card", "check", "cash", "direct_debit", "other"] = "transfer"
    reference: Text = ""


class CreditUse(Input):
    invoice_id: UUID


class OrderMail(Input):
    recipient: EmailStr
    subject: Subject
    body: MailBody


class Restock(Input):
    entity_id: UUID
