"""Won deals, possible duplicates, and what a project costs and earns."""
from .conftest import COMPANY, execute
from .test_crm import change, desk, find, opportunity  # noqa: F401
from .test_notifications import titles
from .test_projects import WEEK, employee, project, site  # noqa: F401

ADDRESS = {"name": "Boulangerie Martin", "address": "1 rue", "postal_code": "75001", "city": "Paris", "siren": "552100554"}


def quoted(desk, **values):  # noqa: F811
    """A deal with an issued quote."""
    desk.admin("PUT", f"/billing/profile?entity_id={desk.entity}", COMPANY)
    desk.admin("PUT", f"/billing/customers/{desk.customer}", ADDRESS)
    deal = opportunity(desk, owner_user_id=desk.manager.user, **values)
    quote = desk.admin("POST", f"/crm/opportunities/{deal}/quote")["id"]
    desk.admin("POST", f"/billing/documents/{quote}/issue", status=200)
    return deal, quote


def test_an_accepted_quote_wins_the_deal(desk):  # noqa: F811
    deal, quote = quoted(desk)
    change(desk, deal, expected_value="9000")
    desk.admin("POST", f"/billing/documents/{quote}/answer", {"accepted": False}, 204)
    assert find(desk, deal)["stage"] == "proposal"
    desk.admin("POST", f"/billing/documents/{quote}/answer", {"accepted": True}, 204)
    found = find(desk, deal)
    assert (found["stage"], found["probability"], found["expected_value"], bool(found["closed_at"])) == ("won", 100, 5000, True)
    assert titles(desk.manager)[0] == "Affaire gagnée : Site web"
    deal, quote = quoted(desk, name="Deux")  # invoiced at once: accepted too
    desk.admin("POST", f"/billing/documents/{quote}/invoice")
    assert find(desk, deal)["stage"] == "won"
    desk.admin("PUT", "/settings/crm.win_on_accept", {"value": False}, 204)
    deal, quote = quoted(desk, name="Trois")
    desk.admin("POST", f"/billing/documents/{quote}/answer", {"accepted": True}, 204)
    assert find(desk, deal)["stage"] == "proposal"


def test_possible_duplicates(desk):  # noqa: F811
    customer = desk.admin("POST", "/billing/customers", {"name": "S.A.R.L. Café Zoé", "siren": "552100554", "email": "zoe@example.fr", "phone": "04 78 00 00 01"})["id"]
    lead = desk.manager("POST", "/crm/leads", {"company_name": "Cafe Zoe"})["id"]

    def look(who=desk.manager, **values):
        return {(d["kind"], tuple(d["why"])) for d in who("POST", "/crm/duplicates", values, 200)["items"]}
    assert look(name="café  zoé SAS") == {("customer", ("même nom",)), ("lead", ("même nom",))}
    assert look(name="Autre", email="ZOE@example.fr", phone="+33 4 78 00 00 01", siren="552 100 554") == {("customer", ("même SIREN", "même e-mail", "même téléphone"))}
    assert look(name="Café Zoé", except_id=customer) == {("lead", ("même nom",))} and look(name="cafe zoe", except_id=lead) == {("customer", ("même nom",))}
    assert look(name="Café") == look(name="SA") == look() == set()
    desk.employee("POST", "/crm/duplicates", {"name": "Café Zoé"}, 403)
    assert look(desk.accountant, name="Café Zoé")


def put(api, project, kind, id, status=204):  # noqa: F811
    api("PUT", f"/projects/links/{kind}/{id}", {"project_id": project}, status)


def test_the_margin_of_a_project(site):  # noqa: F811
    admin, lead, worker = site.admin, site.lead, site.worker
    deal, quote = quoted(site)
    admin("POST", f"/billing/documents/{quote}/answer", {"accepted": True}, 204)
    site.manager("PUT", site.path, {"entity_id": site.entity, "code": "SITE", "name": "Site web", "status": "active", "manager_user_id": lead.user, "team": [worker.user],
                                    "customer_id": site.customer, "opportunity_id": deal}, 204)
    assert admin("GET", f"/projects/links/document/{quote}")["project_id"] == site.id  # came with the deal
    invoice = admin("POST", f"/billing/documents/{quote}/invoice")["id"]
    assert lead("GET", site.path)["money"]["billed"] == 0  # a draft
    admin("POST", f"/billing/documents/{invoice}/issue", status=200)

    buyer, boss = site.account("procurement_manager"), site.account("tenant_admin")
    supplier = buyer("POST", "/suppliers", {"code": "S1", "name": "Bois"})["id"]
    order = buyer("POST", "/purchase-orders", {"entity_id": site.entity, "supplier_id": supplier, "order_date": WEEK, "lines": [{"description": "Bois", "quantity": 1, "unit_price": 1000}]})["id"]
    put(buyer, site.id, "purchase_order", order)
    buyer("POST", f"/purchase-orders/{order}/action", {"action": "submit"}, 204)
    boss("POST", f"/purchase-orders/{order}/decision", {"approved": True}, 204)
    money = lead("GET", site.path)["money"]
    assert (money["billed"], money["committed"], money["cost"]) == (5000, 1000, 0)
    buyer("POST", f"/purchase-orders/{order}/action", {"action": "order"}, 204)
    bill = {"entity_id": site.entity, "supplier_id": supplier, "invoice_date": WEEK}
    for number, kind, ht, more in (("F1", "invoice", 600, {"order_id": order}), ("A1", "credit_note", 100, {})):
        id = buyer("POST", "/supplier-invoices", bill | {"number": number, "kind": kind, "total_ht": ht, "total": ht * 1.2} | more)["id"]
        if more:
            assert buyer("GET", f"/projects/links/supplier_invoice/{id}")["project_id"] == site.id
        else:
            put(buyer, site.id, "supplier_invoice", id)
        boss("POST", f"/supplier-invoices/{id}/decision", {"approved": True}, 204)

    employee(site, worker, "1")
    expense = worker("POST", "/expenses", {"expense_date": WEEK, "category": "meal", "description": "Repas", "amount": 33, "vat_amount": 3, "submit": True})["id"]
    assert [p["id"] for p in worker("GET", f"/projects/links/expense/{expense}")["projects"]] == [site.id]
    put(worker, site.id, "expense", expense)
    boss("POST", f"/expenses/{expense}/decision", {"approved": True}, 204)
    sheet = worker("PUT", f"/timesheets/{WEEK}", {"entries": [{"work_date": WEEK, "hours": 5, "project_id": site.id}], "submit": True})["id"]
    boss("POST", f"/timesheets/{sheet}/decision", {"approved": True}, 204)
    found = lead("GET", site.path)["money"]
    assert found == {"billed": 5000, "purchases": 500, "committed": 400, "expenses": 30, "time": 0, "cost": 530, "margin": 4470, "time_counted": False}
    admin("PUT", "/settings/projects.hour_cost", {"value": 30}, 204)
    found = lead("GET", site.path)["money"]
    assert (found["time"], found["margin"], found["time_counted"]) == (150, 4320, True)
    admin("PUT", "/settings/projects.cost_from_salaries", {"value": True}, 204)
    assert lead("GET", site.path)["money"]["time"] == 150  # no salary known
    me = worker("GET", "/expenses")["me"]
    admin("POST", "/salaries", {"employee_id": me, "effective_from": "2026-01-01", "monthly_gross": 2600})
    assert lead("GET", site.path)["money"]["time"] == 121.71  # 2600 x 1.42 x 12 / 52 / 35 x 5 h
    assert [p["margin"] for p in lead("GET", "/projects/profitability")["items"]] == [4348.29]
    # A member of the team sees no amount.
    assert worker("GET", site.path)["money"] is None and worker("GET", "/projects/profitability")["items"] == []


def test_what_can_be_put_in_a_project(site):  # noqa: F811
    _, quote = quoted(site)
    other = site.admin("POST", "/billing/customers", {"name": "Autre"})["id"]
    wrong, closed = project(site, code="a", customer_id=other), project(site, code="b")
    execute("update projects.projects set status = 'completed' where id = %s", closed)
    for id in (wrong, closed):
        put(site.admin, id, "document", quote, 422)
    put(site.manager, site.id, "document", quote, 403)  # reads the finances only
    put(site.employee, site.id, "document", quote, 404)
    site.admin("GET", "/projects/links/record/" + quote, status=422)
    put(site.admin, site.id, "document", quote)
    invoice = site.admin("POST", f"/billing/documents/{quote}/invoice")["id"]
    link = f"/projects/links/document/{invoice}"
    assert site.admin("GET", link)["project_id"] == site.id
    site.admin("POST", f"/billing/documents/{invoice}/issue", status=200)
    put(site.admin, None, "document", invoice)  # still possible once issued
    assert site.admin("GET", link)["project_id"] is None


def test_copying_a_project(site):  # noqa: F811
    first = site.lead("POST", f"{site.path}/milestones", {"name": "Maquette", "due_on": "2026-01-20"})["id"]
    site.lead("POST", f"{site.path}/tasks", {"title": "Dessiner", "due_on": "2026-01-10", "assignee_user_id": site.worker.user, "milestone_id": first, "status": "done"})
    site.manager("PUT", site.path, {"entity_id": site.entity, "code": "SITE", "name": "Site web", "status": "active", "manager_user_id": site.lead.user, "team": [site.worker.user],
                                    "start_date": "2026-01-01", "end_date": "2026-01-31", "budget_hours": 40}, 204)
    body = {"code": "site2", "name": "Autre site", "start_date": "2026-03-01"}
    site.lead("POST", f"{site.path}/copy", body, 403)
    copy = site.manager("POST", f"{site.path}/copy", body)["id"]
    found = site.lead("GET", f"/projects/{copy}")
    assert (found["status"], found["end_date"], found["budget_hours"], len(found["team"])) == ("planned", "2026-03-31", 40, 1)
    task, milestone = found["task_list"][0], found["milestones"][0]
    assert (task["title"], task["status"], task["assignee"], task["due_on"], task["milestone_id"]) == ("Dessiner", "todo", None, "2026-03-10", milestone["id"])
    assert milestone["due_on"] == "2026-03-20"
    site.manager("POST", f"{site.path}/copy", body, 422)  # the code is taken
