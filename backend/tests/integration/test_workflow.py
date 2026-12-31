"""Approval circuits on orders, supplier invoices, expenses and leave."""
from .conftest import execute
from .test_people import ask, people, team  # noqa: F401
from .test_purchasing import act, order, shop  # noqa: F401


def role(code):
    return str(execute("select id from iam.roles where code = %s", code))


def circuit(api, *steps, subject="purchase_order", status=201, **values):
    return api("POST", "/approvals/circuits", {"name": "Circuit", "subject": subject, "steps": list(steps)} | values, status)


def person(api):
    return {"name": "Une personne", "kind": "person", "user_id": api.user}


def waiting(api):
    return api("GET", "/approvals")["waiting"]


def decide(api, request, approved=True, status=200, comment=""):
    return api("POST", f"/approvals/requests/{request['id']}/decision", {"approved": approved, "comment": comment}, status)


def notices(api):
    return [n["title"] for n in api("GET", "/notifications")["items"]]


def test_an_order_goes_through_each_step(shop):  # noqa: F811
    clerk = shop.account("employee")
    circuit(shop.admin, person(clerk), {"name": "Direction", "kind": "role", "role_id": role("accountant")}, minimum=30)
    id = order(shop, "submitted")
    # The usual approver steps aside: neither button, nor notification.
    assert shop.manager("GET", f"/purchase-orders/{id}")["can_decide"] is False
    shop.manager("POST", f"/purchase-orders/{id}/decision", {"approved": True}, status=422)
    assert not any("Commande" in t for t in notices(shop.manager))
    request, = waiting(clerk)
    assert request["steps"] == ["Une personne", "Direction"] and "Bois & Cie, 34,99 € HT" in request["detail"] and "10 " in request["detail"]
    assert notices(clerk) == [f"À valider : {request['title']}"]
    assert waiting(shop.accountant) == []
    decide(shop.accountant, request, status=404)
    decide(shop.manager, request, status=422)
    assert decide(clerk, request)["status"] == "pending"
    decide(clerk, request, status=422)
    assert shop.buyer("GET", f"/purchase-orders/{id}")["status"] == "submitted"
    assert decide(shop.accountant, waiting(shop.accountant)[0])["status"] == "approved"
    assert shop.buyer("GET", f"/purchase-orders/{id}")["status"] == "approved"
    mine, = shop.buyer("GET", "/approvals")["mine"]
    assert mine["status"] == "approved" and [d["step"] for d in mine["decisions"]] == ["Une personne", "Direction"]
    act(shop, id, "order")


def test_a_refusal_ends_the_circuit(shop):  # noqa: F811
    circuit(shop.admin, person(shop.accountant), person(shop.admin))
    id = order(shop, "submitted")
    request, = waiting(shop.accountant)
    decide(shop.accountant, request, False, 422)
    assert decide(shop.accountant, request, False, comment="Trop cher")["status"] == "rejected"
    found = shop.buyer("GET", f"/purchase-orders/{id}")
    assert (found["status"], found["decision_comment"]) == ("rejected", "Trop cher")
    assert waiting(shop.admin) == []


def test_the_most_precise_circuit_is_used(shop):  # noqa: F811
    circuit(shop.admin, person(shop.accountant), minimum=1000)
    order(shop, "submitted")
    assert waiting(shop.accountant) == []  # too small: the usual rule
    low = circuit(shop.admin, person(shop.manager), minimum=5)["id"]
    circuit(shop.admin, person(shop.accountant), minimum=20)
    circuit(shop.admin, person(shop.admin), minimum=30, is_active=False)
    order(shop, "submitted")
    assert len(waiting(shop.accountant)) == 1 and waiting(shop.manager) == []
    circuit(shop.admin, person(shop.manager), entity_id=shop.entity)
    order(shop, "submitted")
    assert len(waiting(shop.manager)) == 1
    shop.admin("DELETE", f"/approvals/circuits/{low}", status=204)


def test_cancelling_the_order_closes_the_request(shop):  # noqa: F811
    circuit(shop.admin, person(shop.accountant))
    id = order(shop, "submitted")
    request, = waiting(shop.accountant)
    act(shop, id, "cancel")
    assert waiting(shop.accountant) == []
    decide(shop.accountant, request, status=422)


def test_a_change_of_circuit_spares_what_is_sent(shop):  # noqa: F811
    id = circuit(shop.admin, person(shop.accountant))["id"]
    order(shop, "submitted")
    shop.admin("PUT", f"/approvals/circuits/{id}", {"name": "Autre", "subject": "purchase_order", "steps": [person(shop.manager)]})
    assert len(waiting(shop.accountant)) == 1
    assert len(shop.admin("GET", "/approvals")["others"]) == 1
    shop.admin("DELETE", f"/approvals/circuits/{id}", status=204)
    assert decide(shop.accountant, waiting(shop.accountant)[0])["status"] == "approved"


def test_nobody_approves_their_own_request(shop):  # noqa: F811
    circuit(shop.admin, person(shop.buyer), {"name": "Achats", "kind": "role", "role_id": role("procurement_manager")})
    order(shop, "submitted")
    assert waiting(shop.buyer) == []
    request, = waiting(shop.admin)  # nobody else in the step: the administrator
    decide(shop.buyer, request, status=422)
    decide(shop.admin, request)
    assert decide(shop.admin, waiting(shop.admin)[0])["status"] == "approved"


def test_a_corrected_invoice_starts_again(shop):  # noqa: F811
    circuit(shop.admin, person(shop.accountant), person(shop.manager), subject="supplier_invoice")
    body = {"entity_id": shop.entity, "supplier_id": shop.supplier, "number": "F-1", "invoice_date": "2026-01-05", "total_ht": "100.00", "total": "120.00"}
    id = shop.buyer("POST", "/supplier-invoices", body)["id"]
    decide(shop.accountant, waiting(shop.accountant)[0])
    assert len(waiting(shop.manager)) == 1
    shop.buyer("PUT", f"/supplier-invoices/{id}", body | {"total_ht": "900.00", "total": "1080.00"}, status=204)
    assert waiting(shop.manager) == [] and "900,00" in waiting(shop.accountant)[0]["detail"]
    decide(shop.accountant, waiting(shop.accountant)[0])
    decide(shop.manager, waiting(shop.manager)[0])
    assert execute("select status from procurement.supplier_invoices where id = %s", id) == "approved"


def test_leave_and_expense_reach_the_manager(team):  # noqa: F811
    execute("update licensing.subscriptions set package_id = (select id from licensing.packages where code = 'ENTERPRISE') where tenant_id = %s", team.company.tenant)
    manager = {"name": "Responsable", "kind": "manager"}
    circuit(team.admin, manager, minimum=2, subject="leave")
    circuit(team.admin, manager, subject="expense")
    ask(team.worker, "2026-07-06", "2026-07-10", code="CSS")
    team.worker("POST", "/expenses", {"expense_date": "2026-01-05", "category": "meal", "description": "Déjeuner", "amount": "18.50", "submit": True})
    found = waiting(team.boss)
    assert sorted(r["subject"] for r in found) == ["expense", "leave"]
    for r in found:
        assert decide(team.boss, r)["status"] == "approved"
    assert execute("select status::text from hr.leave_requests where tenant_id = %s", team.company.tenant) == "approved"
    assert execute("select status from finance.expenses where tenant_id = %s", team.company.tenant) == "approved"


def test_rights_and_licence(shop, platform, admin):  # noqa: F811
    body = {"name": "Circuit", "subject": "expense", "steps": [person(shop.accountant)]}
    shop.accountant("POST", "/approvals/circuits", body, 403)
    shop.accountant("GET", "/approvals/circuits", status=403)
    outsider = platform("POST", "/tenants", {"legal_name": "Autre", "slug": f"w-{shop.tenant}", "package_code": "MEDIUM"})["id"]
    assert shop.admin.http.post(f"/api/v1/tenants/{outsider}/approvals/circuits", json=body).status_code == 403
    for step in ({"name": "x", "kind": "role"}, {"name": "x", "kind": "person", "user_id": role("accountant")}, {"name": "x", "kind": "role", "role_id": shop.entity}):
        circuit(shop.admin, step, status=422)
    circuit(shop.admin, person(shop.accountant))
    id = order(shop, "submitted")
    # Two days later, a reminder, once.
    execute("update workflow.requests set step_since = now() - interval '49 hours' where subject_id = %s", id)
    for _ in range(2):
        admin.schema("workflow").rpc("run_reminders", {}).execute()
    assert sum(t.startswith("Toujours à valider") for t in notices(shop.accountant)) == 1
    # Without an active circuit, the usual rule. The current request still ends.
    execute("update workflow.circuits set is_active = false where tenant_id = %s", shop.tenant)
    other = order(shop, "submitted")
    assert shop.manager("GET", f"/purchase-orders/{other}")["can_decide"] is True
    decide(shop.accountant, waiting(shop.accountant)[0])
