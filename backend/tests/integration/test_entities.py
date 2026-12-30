"""Several legal entities in one company, roles limited to an entity, and custom roles."""
from datetime import date
from uuid import uuid4

import pytest

from .conftest import COMPANY, CUSTOMER, Api, add_membership, first_entity
from .test_company import email, members


@pytest.fixture
def manage(company):
    api = company("tenant_admin")
    api.base = f"/api/v1/tenants/{company.tenant}"
    return api


@pytest.fixture
def second(manage):
    return manage("POST", "/entities", {"code": "lyon", "name": "Exemple Lyon"})["id"]


@pytest.fixture
def lyon(company, manage, second):
    """An accountant of the second entity only."""
    return company("accountant", second)


def test_each_entity_numbers_its_own_documents(api, customer, company, lyon):
    lyon("GET", f"/profile?entity_id={lyon.entity}")
    lyon.save_profile(COMPANY | {"legal_name": "Exemple Lyon", "siren": "552100554"})
    year = date.today().year
    for member in (api, lyon):
        doc = member.issued(customer)
        issued = member("GET", f"/documents/{doc}")
        assert issued["number"] == f"FA-{year}-0001"
        assert issued["seller"]["legal_name"] == ("Exemple" if member is api else "Exemple Lyon")
    assert len(api("GET", "/documents?kind=invoice")["items"]) == 2
    assert len(api("GET", f"/documents?kind=invoice&entity_id={lyon.entity}")["items"]) == 1
    total = api("GET", "/dashboard")["invoiced_ttc"]
    assert total == 2 * api("GET", f"/dashboard?entity_id={lyon.entity}")["invoiced_ttc"] == 2 * lyon("GET", "/dashboard")["invoiced_ttc"]


def test_an_entity_is_closed_to_the_others(api, customer, company, lyon):
    doc = api.issued(customer)
    payment = api("POST", f"/documents/{doc}/payments", {"amount": 1, "paid_on": str(date.today())})["id"]
    draft = api.document(customer)
    # The number of another entity and its content stay hidden; customers are shared.
    assert lyon("GET", "/documents?kind=invoice")["items"] == []
    assert len(lyon("GET", "/customers")["items"]) == 1
    assert lyon("GET", f"/profile?entity_id={company.entity}") is None
    for path in (f"/documents/{doc}", f"/documents/{doc}/pdf"):
        lyon("GET", path, status=404)
    lines = [{"description": "x", "quantity": 1, "unit_price": 1, "vat_rate": 20}]
    lyon("POST", "/documents", {"entity_id": company.entity, "kind": "invoice", "customer_id": customer, "lines": lines}, status=403)
    lyon("PUT", f"/documents/{draft}", {"customer_id": customer, "lines": lines}, status=403)
    lyon("DELETE", f"/documents/{draft}", status=403)
    lyon("POST", f"/documents/{draft}/issue", status=403)
    lyon("POST", f"/documents/{doc}/credit-note", status=403)
    lyon("POST", f"/documents/{doc}/payments", {"amount": 1, "paid_on": str(date.today())}, status=403)
    lyon("DELETE", f"/payments/{payment}", status=403)
    lyon("PUT", f"/profile?entity_id={company.entity}", COMPANY, status=403)


def test_an_entity_of_another_company_is_refused(manage, api, customer, platform):
    other = platform("POST", "/tenants", {"legal_name": "Autre", "slug": f"t-{uuid4().hex}", "package_code": "MEDIUM"})["id"]
    foreign = first_entity(other)
    api("PUT", f"/profile?entity_id={foreign}", COMPANY, status=403)
    api("POST", "/documents", {"entity_id": foreign, "kind": "quote", "customer_id": customer, "lines": []}, status=404)
    manage("PUT", f"/entities/{foreign}", {"code": "X", "name": "Pirate"}, status=404)
    manage("POST", "/members", {"email": email(), "roles": [{"role": "employee", "entity_id": foreign}]}, status=404)


def test_entity_management(manage, company, second, api, customer):
    manage("POST", "/entities", {"code": "LYON", "name": "Doublon"}, status=422)
    manage("PUT", f"/entities/{second}", {"code": "LYON", "name": "Exemple Lyon", "is_active": False})
    api("POST", "/documents", {"entity_id": second, "kind": "quote", "customer_id": customer, "lines": []}, status=404)
    manage("PUT", f"/entities/{company.entity}", {"code": "001", "name": "Exemple", "is_active": False}, status=422)
    for role, entity in (("accountant", None), ("tenant_admin", second)):  # an administrator of one entity does not manage the company
        member = company(role, entity)
        member.base = manage.base
        for path in ("/entities", "/members", "/audit"):
            member("GET", path, status=403)
        member("POST", "/entities", {"code": "X", "name": "Pirate"}, status=403)


def test_billing_is_in_euros_only(manage, api, customer):
    swiss = manage("POST", "/entities", {"code": "CH", "name": "Exemple Suisse", "country_code": "ch", "currency_code": "chf"})["id"]
    api("POST", "/documents", {"entity_id": swiss, "kind": "quote", "customer_id": customer, "lines": []}, status=422)


def test_a_member_can_have_several_roles(manage, company, sign_up, second, customer, api, admin):
    user, token = sign_up()
    address = admin.auth.admin.get_user_by_id(user).user.email
    roles = [{"role": "accountant", "entity_id": second}, {"role": "manager", "entity_id": None}]
    manage("POST", "/members", {"email": address, "roles": roles}, status=202)
    member = Api(token, company.tenant, second)
    member.document(customer)
    api.document(customer)
    assert len(member("GET", "/documents?kind=invoice")["items"]) == 2  # manager: reads everything
    member("POST", "/documents", {"entity_id": company.entity, "kind": "invoice", "customer_id": customer, "lines": []}, status=403)
    access = member.http.get("/api/v1/me").json()["memberships"][0]["access"]
    rights = {e["id"]: "finance.manage" in e["permissions"] for e in access["entities"]}
    assert rights == {second: True, company.entity: False}


def test_custom_roles(manage, company, sign_up, admin, api):
    role = {"name": "Lecture finance", "permissions": ["finance.read"]}
    role_id = manage("POST", "/roles", role)["id"]
    manage("POST", "/roles", role, status=422)
    manage("POST", "/roles", {"name": "Inconnu", "permissions": ["nope"]}, status=422)
    code = next(r["code"] for r in manage("GET", "/roles")["items"] if r["id"] == role_id)
    user, token = sign_up()
    address = admin.auth.admin.get_user_by_id(user).user.email
    manage("POST", "/members", {"email": address, "roles": [{"role": code}]}, status=202)
    member = Api(token, company.tenant)
    member("GET", "/customers")
    member("POST", "/customers", CUSTOMER, status=403)
    manage("PUT", f"/roles/{role_id}", role | {"permissions": ["finance.read", "finance.manage"]})
    member("POST", "/customers", CUSTOMER)
    manage("DELETE", f"/roles/{role_id}", status=422)  # still assigned
    system = next(r["id"] for r in manage("GET", "/roles")["items"] if r["code"] == "employee")
    manage("PUT", f"/roles/{system}", {"name": "Pirate", "permissions": ["finance.read"]}, status=404)
    manage("DELETE", f"/roles/{system}", status=404)


def test_nobody_gives_more_rights_than_they_have(manage, company, sign_up, admin):
    code = {r["id"]: r["code"] for r in manage("GET", "/roles")["items"]}
    recruiter = manage("POST", "/roles", {"name": "Gestion des accès", "permissions": ["users.read", "users.manage", "roles.manage", "tenant.read"]})["id"]
    code = {r["id"]: r["code"] for r in manage("GET", "/roles")["items"]}[recruiter]
    user, token = sign_up()
    address = admin.auth.admin.get_user_by_id(user).user.email
    manage("POST", "/members", {"email": address, "roles": [{"role": code}]}, status=202)
    delegate = Api(token)
    delegate.base = manage.base
    target = email()
    delegate("POST", "/members", {"email": target, "roles": [{"role": "tenant_admin"}]}, status=403)
    assert target not in members(manage)
    delegate("POST", "/members", {"email": target, "roles": [{"role": code}]}, status=202)
    boss = next(m for m in members(manage).values() if m["roles"][0]["role"] == "tenant_admin")
    delegate("PUT", f"/members/{boss['id']}", {"roles": [{"role": code}], "status": "revoked"}, status=403)
    delegate("POST", "/roles", {"name": "Tout", "permissions": ["finance.manage"]}, status=403)
    delegate("PUT", f"/roles/{recruiter}", {"name": "Gestion des accès", "permissions": ["users.read"]}, status=422)  # their own role


def test_a_custom_role_stays_in_its_company(manage, platform, sign_up):
    role_id = manage("POST", "/roles", {"name": "Privé", "permissions": ["tenant.read"]})["id"]
    code = next(r["code"] for r in manage("GET", "/roles")["items"] if r["id"] == role_id)
    other = platform("POST", "/tenants", {"legal_name": "Autre", "slug": f"t-{uuid4().hex}", "package_code": "MEDIUM"})["id"]
    user, token = sign_up()
    add_membership(other, user, "tenant_admin")
    stranger = Api(token)
    stranger.base = f"/api/v1/tenants/{other}"
    assert code not in [r["code"] for r in stranger("GET", "/roles")["items"]]
    stranger("POST", "/members", {"email": email(), "roles": [{"role": code}]}, status=422)
    stranger("PUT", f"/roles/{role_id}", {"name": "Pirate", "permissions": ["tenant.read"]}, status=404)
