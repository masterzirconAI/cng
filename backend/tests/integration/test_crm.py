"""Leads, contacts, opportunities and follow-up."""
import pytest

from .conftest import COMPANY, Api, execute

NONE = "00000000-0000-0000-0000-000000000000"


def enterprise(tenant):
    execute("update licensing.subscriptions set package_id = (select id from licensing.packages where code = 'ENTERPRISE') where tenant_id = %s", tenant)


@pytest.fixture
def desk(company, staff):
    enterprise(company.tenant)

    class Desk:
        tenant, entity, account = company.tenant, company.entity, staticmethod(staff)
        admin, manager, accountant, employee = (staff(r) for r in ("tenant_admin", "manager", "accountant", "employee"))
    Desk.customer = Desk.admin("POST", "/billing/customers", {"name": "Boulangerie Martin"})["id"]
    return Desk


def opportunity(desk, api=None, status=201, **values):
    body = {"entity_id": desk.entity, "customer_id": desk.customer, "name": "Site web", "expected_value": "5000", **values}
    return (api or desk.manager)("POST", "/crm/opportunities", body, status=status).get("id")


def find(desk, id, api=None):
    return next((o for o in (api or desk.manager)("GET", "/crm/opportunities")["items"] if o["id"] == id), None)


def change(desk, id, status=204, api=None, **values):
    keys = ("entity_id", "customer_id", "name", "stage", "expected_value", "probability", "expected_close", "owner_user_id", "lost_reason", "notes")
    current = find(desk, id)
    (api or desk.manager)("PUT", f"/crm/opportunities/{id}", {k: current[k] for k in keys} | values, status=status)


def test_a_lead_becomes_a_customer(desk):
    lead = desk.manager("POST", "/crm/leads", {"company_name": "Garage Noir", "contact_name": "Léa Noir", "email": "lea@example.fr", "phone": "0102030405",
                                             "owner_user_id": desk.manager.user})["id"]
    desk.manager("POST", "/crm/activities", {"kind": "call", "subject": "Premier appel", "due_on": "2026-01-05", "lead_id": lead})
    body = {"entity_id": desk.entity, "name": "Refonte", "expected_value": "1200.50"}
    id = desk.manager("POST", f"/crm/leads/{lead}/convert", body)["id"]
    found = find(desk, id)
    assert (found["customer"], found["expected_value"], found["probability"], found["owner_user_id"]) == ("Garage Noir", 1200.5, 20, desk.manager.user)
    card = desk.manager("GET", f"/crm/customers/{found['customer_id']}")
    assert (card["email"], card["contacts"][0]["last_name"], card["activities"][0]["subject"]) == ("lea@example.fr", "Léa Noir", "Premier appel")
    assert desk.manager("GET", "/crm/leads")["items"][0]["status"] == "converted"
    desk.manager("POST", f"/crm/leads/{lead}/convert", body, status=422)
    desk.manager("PUT", f"/crm/leads/{lead}", {"company_name": "x"}, status=422)


def test_a_lead_can_join_an_existing_customer(desk):
    lead = desk.manager("POST", "/crm/leads", {"company_name": "Martin"})["id"]
    path, body = f"/crm/leads/{lead}/convert", {"entity_id": desk.entity, "name": "x"}
    desk.manager("POST", path, body | {"customer_id": NONE}, status=404)
    id = desk.manager("POST", path, body | {"customer_id": desk.customer})["id"]
    assert find(desk, id)["customer_id"] == desk.customer
    assert len(desk.manager("GET", "/crm/choices")["customers"]) == 1
    assert desk.manager("GET", f"/crm/customers/{desk.customer}")["contacts"] == []


def test_stages(desk):
    id = opportunity(desk)
    change(desk, id, stage="negotiation", probability=70)
    change(desk, id, 422, stage="lost")
    change(desk, id, stage="lost", lost_reason="Trop cher")
    found = find(desk, id)
    assert found["probability"] == 0 and found["lost_reason"] == "Trop cher" and found["closed_at"]
    change(desk, id, stage="won")
    found = find(desk, id)
    assert found["probability"] == 100 and found["lost_reason"] == "" and found["can_quote"] is False
    change(desk, id, stage="proposal", probability=50)
    assert find(desk, id)["closed_at"] is None
    log = execute("select string_agg(action, ',' order by occurred_at) from audit.events where tenant_id = %s and resource_type = 'opportunity'", desk.tenant)
    assert log == "opportunity.saved,opportunity.saved,opportunity.lost,opportunity.won,opportunity.saved"


def test_quote_from_an_opportunity(desk):
    id = opportunity(desk)
    desk.manager("POST", f"/crm/opportunities/{id}/quote", status=403)  # reads the finances, but does not write them
    quote = desk.admin("POST", f"/crm/opportunities/{id}/quote")["id"]
    document = desk.admin("GET", f"/billing/documents/{quote}")
    assert (document["kind"], document["status"], document["total_ht"], document["customer_id"]) == ("quote", "draft", 5000, desk.customer)
    found = find(desk, id)
    assert (found["stage"], found["probability"], found["quotes"][0]["id"]) == ("proposal", 40, quote)
    seller = desk.account("employee")
    role = desk.admin("POST", "/roles", {"name": "Commercial", "permissions": ["crm.read", "crm.manage"]})["id"]
    execute("""insert into iam.member_roles (tenant_id, membership_id, role_id) select tenant_id, id, %s from iam.tenant_memberships where user_id = %s""", role, seller.user)
    assert find(desk, id, seller)["quotes"] == [] and find(desk, id, seller)["can_quote"] is False
    change(desk, id, 422, customer_id=desk.admin("POST", "/billing/customers", {"name": "Autre"})["id"])
    # The customer card shows issued documents only, and only to those who can read them.
    desk.admin("PUT", f"/billing/profile?entity_id={desk.entity}", COMPANY)
    desk.admin("PUT", f"/billing/customers/{desk.customer}", {"name": "Boulangerie Martin", "address": "1 rue", "postal_code": "75001", "city": "Paris"})
    path = f"/crm/customers/{desk.customer}"
    assert desk.manager("GET", path)["documents"] == []
    desk.admin("POST", f"/billing/documents/{quote}/issue", status=200)
    assert desk.manager("GET", path)["documents"][0]["id"] == quote and seller("GET", path)["documents"] == []


def test_activities(desk):
    id = opportunity(desk)
    base = {"kind": "call", "subject": "Relancer", "due_on": "2026-01-05"}
    desk.manager("POST", "/crm/activities", base, status=422)
    desk.manager("POST", "/crm/activities", base | {"customer_id": NONE}, status=404)
    desk.manager("POST", "/crm/activities", base | {"customer_id": desk.customer, "assigned_to": desk.employee.user}, status=422)
    first = desk.manager("POST", "/crm/activities", base | {"opportunity_id": id, "assigned_to": desk.manager.user})["id"]
    desk.manager("POST", "/crm/activities", base | {"kind": "note", "subject": "Vu au salon", "customer_id": desk.customer, "done": True})
    items = desk.manager("GET", "/crm/activities")["items"]
    assert [(a["id"], a["is_late"], a["is_mine"], a["about"], a["opportunity"]) for a in items] == [(first, True, True, "Boulangerie Martin", "Site web")]
    desk.manager("PUT", f"/crm/activities/{first}", base | {"opportunity_id": id, "done": True}, status=204)
    assert desk.manager("GET", "/crm/activities")["items"] == []
    assert len(desk.manager("GET", f"/crm/customers/{desk.customer}")["activities"]) == 2


def test_contacts(desk):
    path = f"/crm/customers/{desk.customer}/contacts"
    id = desk.manager("POST", path, {"first_name": "Jean", "last_name": "Martin", "email": ""})["id"]
    desk.manager("PUT", f"{path}/{id}", {"last_name": "Martin", "job_title": "Gérant", "is_active": False}, status=204)
    contact = desk.manager("GET", f"/crm/customers/{desk.customer}")["contacts"][0]
    assert (contact["first_name"], contact["job_title"], contact["is_active"]) == ("", "Gérant", False)
    other = desk.admin("POST", "/billing/customers", {"name": "Autre"})["id"]
    desk.manager("PUT", f"/crm/customers/{other}/contacts/{id}", {"last_name": "x"}, status=404)


def test_rights(desk, company, platform):
    id = opportunity(desk)
    for api in (desk.accountant, desk.employee):
        api("GET", "/crm/opportunities", status=403)
        opportunity(desk, api, 403)
    # A salesperson of one entity sees neither the deals of the other nor their activities.
    lyon = desk.admin("POST", "/entities", {"code": "LYON", "name": "Lyon"})["id"]
    local = desk.account("manager", lyon)
    desk.manager("POST", "/crm/activities", {"kind": "task", "subject": "x", "due_on": "2026-01-05", "opportunity_id": id})
    assert local("GET", "/crm/opportunities")["items"] == [] and local("GET", "/crm/activities")["items"] == []
    assert local("GET", f"/crm/customers/{desk.customer}")["opportunities"] == []
    opportunity(desk, local, 403)
    change(desk, id, 404, api=local)
    change(desk, id, 422, owner_user_id=local.user)
    change(desk, id, 422, entity_id=lyon)
    opportunity(desk, local, entity_id=lyon)
    # Another company
    other = Api(platform.http.headers["Authorization"].split()[1])
    other.base = desk.manager.base
    other("GET", "/crm/leads", status=403)
    # Without the module: still readable, no longer writable
    execute("update licensing.subscriptions set package_id = (select id from licensing.packages where code = 'MEDIUM') where tenant_id = %s", desk.tenant)
    assert find(desk, id)["name"] == "Site web"
    opportunity(desk, status=403)
