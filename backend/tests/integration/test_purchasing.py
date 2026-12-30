"""Suppliers, purchase orders, receipts, supplier invoices and stock."""
from concurrent.futures import ThreadPoolExecutor
from datetime import date

import pytest

from .conftest import Api, add_membership, execute

NONE = "00000000-0000-0000-0000-000000000000"


@pytest.fixture
def shop(company, staff):
    execute("update licensing.subscriptions set package_id = (select id from licensing.packages where code = 'ENTERPRISE') where tenant_id = %s", company.tenant)

    class Shop:
        tenant, entity, account = company.tenant, company.entity, staticmethod(staff)
        buyer, accountant, manager, admin = (staff(r) for r in ("procurement_manager", "accountant", "manager", "tenant_admin"))
    shop = Shop()
    shop.supplier = shop.buyer("POST", "/suppliers", {"code": "bois", "name": "Bois & Cie"})["id"]
    shop.item = shop.buyer("POST", "/stock/items", {"sku": "VIS-4", "name": "Vis", "min_quantity": 5})["id"]
    shop.depot = warehouse(shop, "DEPOT")
    return shop


def warehouse(shop, code, entity=None):
    return shop.buyer("POST", "/stock/warehouses", {"entity_id": entity or shop.entity, "code": code, "name": code})["id"]


def order(shop, status="ordered", lines=None, **values):
    lines = lines or [{"product_id": shop.item, "description": "Vis", "quantity": 10, "unit_price": "2.50"},
                      {"description": "Livraison", "quantity": 1, "unit_price": "9.99", "vat_rate": "5.5"}]
    id = shop.buyer("POST", "/purchase-orders", {"entity_id": shop.entity, "supplier_id": shop.supplier, "order_date": "2026-01-05", "lines": lines, **values})["id"]
    if status != "draft":
        act(shop, id, "submit")
    if status in ("approved", "ordered"):
        shop.manager("POST", f"/purchase-orders/{id}/decision", {"approved": True}, status=204)
    if status == "ordered":
        act(shop, id, "order")
    return id


def act(shop, id, action, status=204):
    shop.buyer("POST", f"/purchase-orders/{id}/action", {"action": action}, status=status)


def receive(shop, id, quantities, status=201, api=None, **values):
    lines = shop.buyer("GET", f"/purchase-orders/{id}")["lines"]
    return (api or shop.buyer)("POST", f"/purchase-orders/{id}/receipts", {"received_on": "2026-01-10", "warehouse_id": shop.depot,
        "lines": [{"line_id": line["id"], "quantity": q} for line, q in zip(lines, quantities) if q], **values}, status=status)


def move(shop, type, quantity, status=201, **values):
    return shop.buyer("POST", "/stock/movements", {"type": type, "product_id": shop.item, "warehouse_id": shop.depot, "quantity": quantity, "reason": "Test", **values}, status=status)


def stock(shop):
    item = next(p for p in shop.buyer("GET", "/stock")["products"] if p["id"] == shop.item)
    return item["quantity"], item["value"]


def test_order_from_draft_to_stock(shop):
    id = order(shop, "draft")
    path = f"/purchase-orders/{id}"
    found = shop.buyer("GET", path)
    assert (found["number"], found["total_ht"], found["total"]) == (f"BC-{date.today().year}-0001", 34.99, 40.54)  # VAT 5.00 + 0.55
    act(shop, id, "order", 422)
    receive(shop, id, [10], 422)
    act(shop, id, "submit")
    shop.buyer("PUT", path, {"entity_id": shop.entity, "supplier_id": shop.supplier, "order_date": "2026-01-05", "lines": [{"description": "x", "quantity": 1, "unit_price": 1}]}, status=422)
    shop.manager("POST", f"{path}/decision", {"approved": False}, status=422)
    shop.manager("POST", f"{path}/decision", {"approved": True}, status=204)
    act(shop, id, "order")

    receive(shop, id, [11], 422)
    receive(shop, id, [4], 422, warehouse_id=None)
    receive(shop, id, [4], 422, received_on="2099-01-01")
    receive(shop, id, [4], reference="BL-1")
    assert shop.buyer("GET", path)["status"] == "partially_received" and stock(shop) == (4, 10)
    act(shop, id, "cancel", 422)
    receive(shop, id, [7], 422)
    receive(shop, id, [6, 1])
    found = shop.buyer("GET", path)
    assert found["status"] == "received" and stock(shop) == (10, 25)
    assert [len(r["lines"]) for r in found["receipts"]] == [2, 1]
    movement = shop.buyer("GET", "/stock/movements")["items"][0]
    assert (movement["type"], movement["quantity"], movement["order_number"]) == ("receipt", 6, found["number"])


def test_a_refused_receipt_changes_nothing(shop):
    id = order(shop)
    receive(shop, id, [10, 2], 422)  # the first line is right, the second is not
    assert stock(shop) == (0, 0) and shop.buyer("GET", f"/purchase-orders/{id}")["receipts"] == []


def test_nobody_approves_their_own_order(shop):
    line = [{"description": "x", "quantity": 1, "unit_price": 1}]
    body = {"entity_id": shop.entity, "supplier_id": shop.supplier, "order_date": "2026-01-05", "lines": line}
    for api, status in ((shop.accountant, 422), (shop.admin, 204)):
        id = api("POST", "/purchase-orders", body)["id"]
        api("POST", f"/purchase-orders/{id}/action", {"action": "submit"}, status=204)
        api("POST", f"/purchase-orders/{id}/decision", {"approved": True}, status=status)


def test_refused_order_can_be_corrected(shop):
    id = order(shop, "submitted")
    shop.manager("POST", f"/purchase-orders/{id}/decision", {"approved": False, "comment": "Trop cher"}, status=204)
    assert shop.buyer("GET", f"/purchase-orders/{id}")["decision_comment"] == "Trop cher"
    shop.buyer("PUT", f"/purchase-orders/{id}", {"entity_id": shop.entity, "supplier_id": shop.supplier, "order_date": "2026-01-05",
               "lines": [{"description": "x", "quantity": 1, "unit_price": 1}]}, status=204)
    found = shop.buyer("GET", f"/purchase-orders/{id}")
    assert (found["status"], found["total"], len(found["lines"])) == ("draft", 1.2, 1)
    act(shop, id, "cancel")
    act(shop, id, "submit", 422)


def test_closing_a_partial_delivery(shop):
    id = order(shop)
    act(shop, id, "close", 422)
    receive(shop, id, [4])
    act(shop, id, "close")
    receive(shop, id, [1], 422)


def test_order_numbers_are_unique(shop):
    with ThreadPoolExecutor(5) as pool:
        ids = list(pool.map(lambda _: order(shop, "draft"), range(5)))
    numbers = {o["number"] for o in shop.buyer("GET", "/purchase-orders")["items"]}
    assert len(ids) == 5 and numbers == {f"BC-{date.today().year}-000{n}" for n in range(1, 6)}


def test_stock_movements(shop):
    move(shop, "entry", 10, unit_cost=2)
    move(shop, "entry", 10, unit_cost=4)
    assert stock(shop) == (20, 60)  # average cost: 3
    move(shop, "issue", 21, 422)
    move(shop, "issue", 0, 422)
    move(shop, "issue", 5)
    assert stock(shop) == (15, 45)
    other = warehouse(shop, "ATELIER")
    move(shop, "transfer", 5, 422, to_warehouse_id=shop.depot)
    move(shop, "transfer", 5, 404)
    move(shop, "transfer", 5, to_warehouse_id=other)
    assert stock(shop) == (15, 45)
    move(shop, "count", 10, 422)
    move(shop, "count", 3)
    assert stock(shop) == (8, 24)
    move(shop, "count", 4)
    assert stock(shop) == (9, 27)
    item = {"sku": "VIS-4", "name": "Vis", "min_quantity": 10}
    shop.buyer("PUT", f"/stock/items/{shop.item}", item, status=204)
    assert shop.buyer("GET", "/stock")["products"][0]["is_low"]
    shop.buyer("PUT", f"/stock/items/{shop.item}", item | {"is_active": False}, status=422)
    shop.buyer("PUT", f"/stock/warehouses/{other}", {"entity_id": shop.entity, "code": "ATELIER", "name": "A", "is_active": False}, status=422)
    page = shop.buyer("GET", "/stock/movements?limit=2")
    assert len(page["items"]) == 2 and page["has_more"]


def test_concurrent_issues_never_oversell(shop):
    move(shop, "entry", 5, unit_cost=1)

    def issue(_):
        return shop.buyer.http.post(f"{shop.buyer.base}/stock/movements", json={"type": "issue", "product_id": shop.item, "warehouse_id": shop.depot, "quantity": 2, "reason": "x"}).status_code
    with ThreadPoolExecutor(5) as pool:
        assert sorted(pool.map(issue, range(5))) == [201, 201, 422, 422, 422]
    assert stock(shop)[0] == 1


def test_supplier_invoice(shop):
    id = order(shop)
    receive(shop, id, [4])
    body = {"entity_id": shop.entity, "supplier_id": shop.supplier, "order_id": id, "number": "F-77", "invoice_date": "2026-01-15", "total_ht": 25, "total": 30}
    invoice = shop.buyer("POST", "/supplier-invoices", body)["id"]
    path = f"/supplier-invoices/{invoice}"
    found = shop.buyer("GET", "/supplier-invoices")["items"][0]
    assert (found["due_date"], found["order_received_ht"], found["order_invoiced_ht"]) == ("2026-02-14", 10, 25)
    assert found["is_overdue"]
    shop.buyer("POST", "/supplier-invoices", body, status=422)  # entered twice
    shop.buyer("PUT", path, body | {"total_ht": 31}, status=422)
    shop.buyer("PUT", path, body | {"order_id": order(shop, "approved")}, status=422)

    file = {"file": ("facture.pdf", b"%PDF-1.7 x")}
    assert shop.buyer.http.put(f"{shop.buyer.base}{path}/file", files=file).status_code == 200
    assert shop.manager("GET", f"{path}/file") == b"%PDF-1.7 x"
    assert shop.buyer("GET", "/documents")["items"][0]["title"] == "Facture fournisseur F-77"

    shop.buyer("POST", f"{path}/decision", {"approved": True}, status=422)
    shop.accountant("POST", f"{path}/payment", {"paid_on": "2026-01-20"}, status=422)
    shop.manager("POST", f"{path}/decision", {"approved": True}, status=204)
    shop.buyer("PUT", path, body, status=422)
    assert shop.buyer.http.put(f"{shop.buyer.base}{path}/file", files={"file": ("f.pdf", b"%PDF-2")}).status_code == 422
    shop.buyer("POST", f"{path}/payment", {"paid_on": "2026-01-20"}, status=403)
    shop.accountant("POST", f"{path}/payment", {"paid_on": "2026-01-10"}, status=422)
    shop.accountant("POST", f"{path}/payment", {"paid_on": "2026-01-20"}, status=204)
    assert shop.buyer("GET", "/supplier-invoices")["items"][0]["status"] == "paid"


def test_suppliers(shop):
    supplier = {"code": "BOIS", "name": "Bois & Cie", "siren": "732 829 320", "iban": "FR14 2004 1010 0505 0001 3M02 606"}
    shop.buyer("POST", "/suppliers", supplier, status=422)  # same code
    shop.buyer("PUT", f"/suppliers/{shop.supplier}", supplier | {"iban": "FR15 2004 1010 0505 0001 3M02 606"}, status=422)
    shop.buyer("PUT", f"/suppliers/{shop.supplier}", supplier, status=204)
    assert shop.admin("GET", "/audit")["items"][0]["action"] == "supplier.iban_changed"
    shop.buyer("PUT", f"/suppliers/{shop.supplier}", supplier | {"is_active": False}, status=204)
    shop.buyer("POST", "/purchase-orders", {"entity_id": shop.entity, "supplier_id": shop.supplier, "order_date": "2026-01-05",
               "lines": [{"description": "x", "quantity": 1, "unit_price": 1}]}, status=404)
    shop.account("employee")("GET", "/suppliers", status=403)
    shop.manager("POST", "/suppliers", supplier | {"code": "X"}, status=403)


def test_rights_of_one_entity(shop):
    lyon = str(execute("insert into core.entities (tenant_id, code, name) values (%s, 'LYON', 'Lyon') returning id", shop.tenant))
    local = shop.account("procurement_manager", lyon)
    id = order(shop, "draft")
    assert local("GET", "/purchase-orders")["items"] == [] and local("GET", "/stock")["warehouses"] == []
    local("GET", f"/purchase-orders/{id}", status=404)
    local("POST", f"/purchase-orders/{id}/action", {"action": "cancel"}, status=404)
    body = {"supplier_id": shop.supplier, "order_date": "2026-01-05", "lines": [{"description": "x", "quantity": 1, "unit_price": 1}]}
    local("POST", "/purchase-orders", body | {"entity_id": shop.entity}, status=403)
    local("PUT", f"/purchase-orders/{id}", body | {"entity_id": lyon}, status=403)
    local("POST", "/purchase-orders", body | {"entity_id": lyon})
    local("POST", "/stock/movements", {"type": "entry", "product_id": shop.item, "warehouse_id": shop.depot, "quantity": 1, "reason": "x"}, status=403)
    move(shop, "entry", 5, unit_cost=1)
    move(shop, "transfer", 1, 422, to_warehouse_id=warehouse(shop, "LYON", lyon))
    assert local("GET", "/stock/movements")["items"] == []
    sent = order(shop)
    receive(shop, sent, [1], 422, warehouse_id=shop.buyer("GET", "/stock")["warehouses"][-1]["id"])


def test_companies_are_isolated(shop, sign_up, platform):
    tenant = platform("POST", "/tenants", {"legal_name": "Autre", "slug": f"x-{shop.item}", "package_code": "ENTERPRISE"})["id"]
    user, token = sign_up()
    add_membership(tenant, user, "tenant_admin")
    other = Api(token)
    other.base = f"/api/v1/tenants/{tenant}"
    entity = str(execute("select id from core.entities where tenant_id = %s", tenant))
    id = order(shop)
    for path in ("suppliers", "purchase-orders", "supplier-invoices", "stock"):
        assert other.http.get(f"/api/v1/tenants/{shop.tenant}/{path}").status_code == 403
    other("GET", f"/purchase-orders/{id}", status=404)
    line = {"description": "x", "quantity": 1, "unit_price": 1}
    other("POST", "/purchase-orders", {"entity_id": entity, "supplier_id": shop.supplier, "order_date": "2026-01-05", "lines": [line]}, status=404)
    mine = other("POST", "/suppliers", {"code": "A", "name": "A"})["id"]
    other("POST", "/purchase-orders", {"entity_id": entity, "supplier_id": mine, "order_date": "2026-01-05", "lines": [line | {"product_id": shop.item}]}, status=404)
    other("POST", "/stock/movements", {"type": "entry", "product_id": shop.item, "warehouse_id": shop.depot, "quantity": 1, "reason": "x"}, status=404)


def test_package_without_the_modules(shop):
    id = order(shop, "draft")
    for code, purchases in (("MEDIUM", 201), ("STARTER", 403)):
        execute("update licensing.subscriptions set package_id = (select id from licensing.packages where code = %s) where tenant_id = %s", code, shop.tenant)
        shop.buyer("POST", "/suppliers", {"code": code, "name": code}, status=purchases)
        move(shop, "entry", 1, 403)
    assert shop.buyer("GET", f"/purchase-orders/{id}")["status"] == "draft"  # still readable
