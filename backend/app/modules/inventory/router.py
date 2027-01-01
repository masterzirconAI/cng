"""Stock items, warehouses and stock movements."""
from decimal import Decimal
from typing import Annotated, Literal
from uuid import UUID

from fastapi import APIRouter, Depends, Query
from pydantic import Field

from ...auth import Supabase
from ...tenants import Access, call, require
from ..billing.schemas import Input, Required
from ..people.schemas import Code

router = APIRouter(prefix="/api/v1/tenants/{tenant_id}/stock", tags=["stock"])

Reader = Annotated[Access, Depends(require("inventory.read"))]
Manager = Annotated[Access, Depends(require("inventory.manage", "inventory"))]
Quantity = Annotated[Decimal, Field(ge=0, max_digits=14, decimal_places=3)]


class StockItem(Input):
    sku: Code
    name: Required
    unit: Required = "unité"
    min_quantity: Quantity = Decimal(0)
    is_active: bool = True
    supplier: UUID | None = Field(default=None, alias="supplier_id")
    order_quantity: Quantity = Decimal(0)  # ordered at least, when the item runs low


class Warehouse(Input):
    entity_id: UUID
    code: Code
    name: Required
    is_active: bool = True


class Movement(Input):
    type: Literal["entry", "issue", "transfer", "count"]
    product_id: UUID
    warehouse_id: UUID
    to_warehouse_id: UUID | None = None  # for a transfer
    quantity: Quantity  # for a count: what was found
    unit_cost: Annotated[Decimal, Field(ge=0, max_digits=12, decimal_places=4)] | None = None  # for an entry
    reason: Required


@router.get("")
def stock_overview(tenant_id: UUID, reader: Reader, sb: Supabase):
    """Items, warehouses and quantities, valued at weighted average cost."""
    return call(sb, "inventory", "overview", tenant_id, reader.user)


@router.post("/items", status_code=201)
def create_item(tenant_id: UUID, payload: StockItem, manager: Manager, sb: Supabase):
    return {"id": call(sb, "inventory", "save_product", tenant_id, manager.user, id=None, **payload.model_dump(mode="json"))}


@router.put("/items/{item_id}", status_code=204)
def update_item(tenant_id: UUID, item_id: UUID, payload: StockItem, manager: Manager, sb: Supabase):
    call(sb, "inventory", "save_product", tenant_id, manager.user, id=str(item_id), **payload.model_dump(mode="json"))


def warehouse_params(payload: Warehouse) -> dict:
    data = payload.model_dump(mode="json")
    return {"entity": data.pop("entity_id")} | data


@router.post("/warehouses", status_code=201)
def create_warehouse(tenant_id: UUID, payload: Warehouse, manager: Manager, sb: Supabase):
    return {"id": call(sb, "inventory", "save_warehouse", tenant_id, manager.user, id=None, **warehouse_params(payload))}


@router.put("/warehouses/{warehouse_id}", status_code=204)
def update_warehouse(tenant_id: UUID, warehouse_id: UUID, payload: Warehouse, manager: Manager, sb: Supabase):
    call(sb, "inventory", "save_warehouse", tenant_id, manager.user, id=str(warehouse_id), **warehouse_params(payload))


@router.get("/movements")
def list_movements(
    tenant_id: UUID, reader: Reader, sb: Supabase, item_id: UUID | None = None,
    offset: Annotated[int, Query(ge=0)] = 0, limit: Annotated[int, Query(ge=1, le=100)] = 50,
):
    rows = call(sb, "inventory", "list_movements", tenant_id, reader.user, product=str(item_id) if item_id else None, offset=offset, limit=limit + 1)
    return {"items": rows[:limit], "has_more": len(rows) > limit}


@router.post("/movements", status_code=201)
def record_movement(tenant_id: UUID, payload: Movement, manager: Manager, sb: Supabase):
    """A recorded movement cannot be changed: correct it with another one."""
    data = payload.model_dump(mode="json")
    return {"id": call(sb, "inventory", "record_movement", tenant_id, manager.user, type=data["type"], product=data["product_id"], warehouse=data["warehouse_id"],
                       to=data["to_warehouse_id"], quantity=data["quantity"], unit_cost=data["unit_cost"], reason=data["reason"])}
