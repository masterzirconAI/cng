"""Suppliers, purchase orders, receipts and supplier invoices."""
from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends, File, Response, UploadFile

from ...auth import Supabase
from ...tenants import Access, call, require, require_feature
from ..documents.service import send, store
from ..people.schemas import Decision
from .schemas import Order, OrderAction, Receipt, Supplier, SupplierInvoice, SupplierPayment

router = APIRouter(prefix="/api/v1/tenants/{tenant_id}", tags=["purchasing"])

Reader = Annotated[Access, Depends(require("procurement.read"))]
Buyer = Annotated[Access, Depends(require("procurement.manage", "procurement"))]
Approver = Annotated[Access, Depends(require("procurement.approve", "procurement"))]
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


@router.put("/supplier-invoices/{invoice_id}", status_code=204)
def update_invoice(tenant_id: UUID, invoice_id: UUID, payload: SupplierInvoice, buyer: Buyer, sb: Supabase):
    call(sb, "procurement", "save_invoice", tenant_id, buyer.user, id=str(invoice_id), **invoice_params(payload))


@router.post("/supplier-invoices/{invoice_id}/decision", status_code=204)
def decide_invoice(tenant_id: UUID, invoice_id: UUID, payload: Decision, approver: Approver, sb: Supabase):
    call(sb, "procurement", "decide_invoice", tenant_id, approver.user, id=str(invoice_id), **payload.model_dump())


@router.post("/supplier-invoices/{invoice_id}/payment", status_code=204)
def pay_invoice(tenant_id: UUID, invoice_id: UUID, payload: SupplierPayment, payer: Payer, sb: Supabase):
    """Records that an approved invoice was paid. No payment is made."""
    call(sb, "procurement", "pay_invoice", tenant_id, payer.user, id=str(invoice_id), paid_on=payload.paid_on.isoformat())


@router.put("/supplier-invoices/{invoice_id}/file")
def upload_invoice_file(tenant_id: UUID, invoice_id: UUID, buyer: Buyer, sb: Supabase, file: Annotated[UploadFile, File()]):
    return store(sb, tenant_id, buyer.user, file, "procurement", "begin_invoice_file", id=str(invoice_id))


@router.get("/supplier-invoices/{invoice_id}/file", response_class=Response)
def download_invoice_file(tenant_id: UUID, invoice_id: UUID, reader: Reader, sb: Supabase):
    return send(sb, call(sb, "procurement", "open_invoice_file", tenant_id, reader.user, id=str(invoice_id)))
