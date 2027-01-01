"""Suppliers, purchase orders, receipts and supplier invoices."""
import logging
import subprocess
from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends, File, HTTPException, Response, UploadFile

from ...auth import Supabase
from ...tenants import Access, call, require, require_feature
from ..documents.files import identify
from ..documents.reading import Unreadable, ibans, read, sirens
from ..documents.service import read_upload, send, store
from ..people.schemas import Decision
from .pdf import render_order
from .schemas import CreditUse, Order, OrderAction, OrderMail, Receipt, Restock, Supplier, SupplierInvoice, SupplierPayment

router = APIRouter(prefix="/api/v1/tenants/{tenant_id}", tags=["purchasing"])
log = logging.getLogger("cng.procurement")

Reader = Annotated[Access, Depends(require("procurement.read"))]
Buyer = Annotated[Access, Depends(require("procurement.manage", "procurement"))]
Approver = Annotated[Access, Depends(require("procurement.read", "procurement"))]  # with the right to approve, or standing in for someone who has it: checked by the database
Payer = Annotated[Access, Depends(require("finance.manage", "procurement"))]
Receiver = Annotated[Access, Depends(require_feature("procurement"))]  # buyers and stock managers: checked by the database


@router.get("/suppliers")
def list_suppliers(tenant_id: UUID, reader: Reader, sb: Supabase):
    return {"items": call(sb, "procurement", "list_suppliers", tenant_id, reader.user)}


@router.post("/suppliers", status_code=201)
def create_supplier(tenant_id: UUID, payload: Supplier, buyer: Buyer, sb: Supabase):
    return {"id": call(sb, "procurement", "save_supplier", tenant_id, buyer.user, id=None, data=payload.model_dump(mode="json"))}


@router.put("/suppliers/{supplier_id}", status_code=204)
def update_supplier(tenant_id: UUID, supplier_id: UUID, payload: Supplier, buyer: Buyer, sb: Supabase):
    call(sb, "procurement", "save_supplier", tenant_id, buyer.user, id=str(supplier_id), data=payload.model_dump(mode="json"))


def order_params(payload: Order) -> dict:
    data = payload.model_dump(mode="json")
    return {"entity": data.pop("entity_id"), "supplier": data.pop("supplier_id")} | data


@router.get("/purchase-orders")
def list_orders(tenant_id: UUID, reader: Reader, sb: Supabase):
    """The 500 most recent orders of the entities the caller can read."""
    return {"items": call(sb, "procurement", "list_orders", tenant_id, reader.user)}


@router.post("/purchase-orders", status_code=201)
def create_order(tenant_id: UUID, payload: Order, buyer: Buyer, sb: Supabase):
    return {"id": call(sb, "procurement", "save_order", tenant_id, buyer.user, id=None, **order_params(payload))}


@router.get("/purchase-orders/{order_id}")
def get_order(tenant_id: UUID, order_id: UUID, reader: Reader, sb: Supabase):
    return call(sb, "procurement", "get_order", tenant_id, reader.user, id=str(order_id))


@router.get("/purchase-orders/{order_id}/pdf", response_class=Response)
def download_order(tenant_id: UUID, order_id: UUID, reader: Reader, sb: Supabase):
    order = call(sb, "procurement", "order_document", tenant_id, reader.user, id=str(order_id))
    return Response(render_order(order), media_type="application/pdf", headers={"Content-Disposition": f'attachment; filename="{order["number"]}.pdf"'})


@router.post("/purchase-orders/{order_id}/mails", status_code=202)
def send_order(tenant_id: UUID, order_id: UUID, payload: OrderMail, buyer: Buyer, sb: Supabase):
    """Queues the order for the supplier, with its PDF. An approved order becomes ordered."""
    return {"id": call(sb, "procurement", "send_order", tenant_id, buyer.user, id=str(order_id), **payload.model_dump())}


@router.post("/purchase-orders/restock", status_code=201)
def restock(tenant_id: UUID, payload: Restock, buyer: Buyer, sb: Supabase):
    """Drafts one order per usual supplier for the items below their minimum, less what is already on order."""
    return {"orders": call(sb, "procurement", "restock", tenant_id, buyer.user, entity=str(payload.entity_id))}


@router.put("/purchase-orders/{order_id}", status_code=204)
def update_order(tenant_id: UUID, order_id: UUID, payload: Order, buyer: Buyer, sb: Supabase):
    """Drafts and refused orders only. A refused order becomes a draft again."""
    call(sb, "procurement", "save_order", tenant_id, buyer.user, id=str(order_id), **order_params(payload))


@router.post("/purchase-orders/{order_id}/action", status_code=204)
def advance_order(tenant_id: UUID, order_id: UUID, payload: OrderAction, buyer: Buyer, sb: Supabase):
    """`submit` for approval, `order` once sent to the supplier, `cancel`, or `close` when the rest will not be delivered."""
    call(sb, "procurement", "advance_order", tenant_id, buyer.user, id=str(order_id), action=payload.action)


@router.post("/purchase-orders/{order_id}/decision", status_code=204)
def decide_order(tenant_id: UUID, order_id: UUID, payload: Decision, approver: Approver, sb: Supabase):
    call(sb, "procurement", "decide_order", tenant_id, approver.user, id=str(order_id), **payload.model_dump())


@router.post("/purchase-orders/{order_id}/receipts", status_code=201)
def receive_order(tenant_id: UUID, order_id: UUID, payload: Receipt, receiver: Receiver, sb: Supabase):
    """Records a delivery, full or partial. Stock items enter the chosen warehouse at the price of the order."""
    data = payload.model_dump(mode="json")
    return {"id": call(sb, "procurement", "receive_order", tenant_id, receiver.user, id=str(order_id), warehouse=data.pop("warehouse_id"), **data)}


def invoice_params(payload: SupplierInvoice) -> dict:
    data = payload.model_dump(mode="json")
    return {"entity": data.pop("entity_id"), "supplier": data.pop("supplier_id"), "order": data.pop("order_id")} | data


@router.get("/supplier-invoices")
def list_invoices(tenant_id: UUID, reader: Reader, sb: Supabase):
    """The 500 most recent invoices. For those of an order, compares what was billed with what was received."""
    return {"items": call(sb, "procurement", "list_invoices", tenant_id, reader.user)}


@router.post("/supplier-invoices", status_code=201)
def create_invoice(tenant_id: UUID, payload: SupplierInvoice, buyer: Buyer, sb: Supabase):
    return {"id": call(sb, "procurement", "save_invoice", tenant_id, buyer.user, id=None, **invoice_params(payload))}


@router.post("/supplier-invoices/read")
def read_invoice(tenant_id: UUID, buyer: Buyer, sb: Supabase, file: Annotated[UploadFile, File()]):
    """Reads an invoice to fill in the form: nothing is recorded. The supplier is recognised by its SIREN or IBAN."""
    content = read_upload(sb, file)
    _, mime_type = identify((file.filename or "")[-200:], content)
    try:
        found = read(content, mime_type, max_pages=3, timeout=30)
    except Unreadable as exc:
        raise HTTPException(422, str(exc)) from exc
    except (subprocess.TimeoutExpired, OSError, RuntimeError) as exc:
        log.exception("Reading an invoice failed")
        raise HTTPException(422, "La lecture automatique a échoué. Saisissez la facture.") from exc
    if found.engine == "xml":  # the electronic data names the seller
        numbers, accounts = ([found.fields[key][0]] if key in found.fields else [] for key in ("siren", "iban"))
    else:
        numbers, accounts = sirens(found.text), ibans(found.text)
    suppliers = [s["id"] for s in call(sb, "procurement", "list_suppliers", tenant_id, buyer.user) if s["is_active"] and (s["siren"] in numbers or s["iban"] in accounts)]
    return {"document_type": found.document_type, "confidence": found.confidence, "supplier_id": suppliers[0] if len(suppliers) == 1 else None,
            "fields": {k: {"value": v, "confidence": c} for k, (v, c) in found.fields.items()}}


@router.put("/supplier-invoices/{invoice_id}", status_code=204)
def update_invoice(tenant_id: UUID, invoice_id: UUID, payload: SupplierInvoice, buyer: Buyer, sb: Supabase):
    call(sb, "procurement", "save_invoice", tenant_id, buyer.user, id=str(invoice_id), **invoice_params(payload))


@router.post("/supplier-invoices/{invoice_id}/decision", status_code=204)
def decide_invoice(tenant_id: UUID, invoice_id: UUID, payload: Decision, approver: Approver, sb: Supabase):
    call(sb, "procurement", "decide_invoice", tenant_id, approver.user, id=str(invoice_id), **payload.model_dump())


@router.post("/supplier-invoices/{invoice_id}/payment", status_code=204)
def pay_invoice(tenant_id: UUID, invoice_id: UUID, payload: SupplierPayment, payer: Payer, sb: Supabase):
    """Records that an approved invoice was paid, all or in part. No payment is made. For a credit note: the refund received."""
    call(sb, "procurement", "pay_invoice", tenant_id, payer.user, id=str(invoice_id), **payload.model_dump(mode="json"))


@router.post("/supplier-invoices/{invoice_id}/credit")
def use_credit(tenant_id: UUID, invoice_id: UUID, payload: CreditUse, payer: Payer, sb: Supabase):
    """Uses this credit note to pay an invoice of the same supplier, as far as both allow."""
    return {"amount": call(sb, "procurement", "use_credit", tenant_id, payer.user, id=str(invoice_id), invoice=str(payload.invoice_id))}


@router.delete("/supplier-payments/{payment_id}", status_code=204)
def void_payment(tenant_id: UUID, payment_id: UUID, payer: Payer, sb: Supabase):
    """The payment stays visible in the accounts, with the entry that cancels it."""
    call(sb, "procurement", "void_payment", tenant_id, payer.user, id=str(payment_id))


@router.put("/supplier-invoices/{invoice_id}/file")
def upload_invoice_file(tenant_id: UUID, invoice_id: UUID, buyer: Buyer, sb: Supabase, file: Annotated[UploadFile, File()]):
    return store(sb, tenant_id, buyer.user, file, "procurement", "begin_invoice_file", id=str(invoice_id))


@router.get("/supplier-invoices/{invoice_id}/file", response_class=Response)
def download_invoice_file(tenant_id: UUID, invoice_id: UUID, reader: Reader, sb: Supabase):
    return send(sb, call(sb, "procurement", "open_invoice_file", tenant_id, reader.user, id=str(invoice_id)))
