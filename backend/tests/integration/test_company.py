from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

import pytest

from .conftest import COMPANY, CUSTOMER, Api, add_membership, execute


def email():
    return f"{uuid4().hex}@example.fr"


def package(tenant, users, features="{}"):
    """Gives the company its own package."""
    code = uuid4().hex
    execute("insert into licensing.packages (code, name, max_users, feature_flags) values (%s, 'Test', %s, %s)", code, users, features)
    execute("update licensing.subscriptions set package_id = (select id from licensing.packages where code = %s) where tenant_id = %s", code, tenant)
    return code


@pytest.fixture
def admin_api(company):
    api = company("tenant_admin")
    api.base = f"/api/v1/tenants/{company.tenant}"
    return api


def members(api):
    return {m["email"]: m for m in api("GET", "/members")["items"]}


def test_member_lifecycle(admin_api, sign_up, admin):
    address = email()
    assert admin_api("POST", "/members", {"email": address, "roles": [{"role": "accountant"}]}, status=202)["status"] == "invited"
    member = members(admin_api)[address]
    # Accepting the invitation confirms the address, which activates the membership.
    admin.auth.admin.update_user_by_id(member["user_id"], {"email_confirm": True, "password": "motdepasse-long"})
    assert members(admin_api)[address]["status"] == "active"
    admin_api("POST", "/members", {"email": address, "roles": [{"role": "employee"}]}, status=422)

    path = f"/members/{member['id']}"
    for role, status in (("manager", "active"), ("manager", "suspended"), ("employee", "active"), ("employee", "revoked")):
        admin_api("PUT", path, {"roles": [{"role": role}], "status": status}, status=204)
        after = members(admin_api)[address]
        assert (after["roles"], after["status"]) == ([{"role": role, "entity_id": None}], status)
    assert all(e["request_id"] for e in admin_api("GET", "/audit")["items"])
    actions = [e["action"] for e in admin_api("GET", "/audit")["items"]]
    assert actions[:5] == ["member.updated"] * 4 + ["member.invited"]


def test_existing_account_joins_a_second_company(admin_api, sign_up, admin):
    user, token = sign_up()
    address = admin.auth.admin.get_user_by_id(user).user.email
    assert admin_api("POST", "/members", {"email": address, "roles": [{"role": "employee"}]}, status=202)["status"] == "active"
    assert len(Api(token)("GET", "/me")["memberships"]) == 1


def test_only_administrators_manage_members(company, admin_api):
    company("employee")
    member_id = next(m["id"] for m in members(admin_api).values() if m["roles"][0]["role"] == "employee")
    for role in ("manager", "accountant", "hr_manager", "employee"):
        api = company(role)
        api.base = admin_api.base
        api("GET", "/members", status=200 if role == "manager" else 403)
        api("GET", "/audit", status=403)
        api("POST", "/members", {"email": email(), "roles": [{"role": "employee"}]}, status=403)
        api("PUT", f"/members/{member_id}", {"roles": [{"role": "tenant_admin"}], "status": "active"}, status=403)


def test_forbidden_changes(admin_api, company, platform, sign_up):
    me = next(m for m in members(admin_api).values())
    admin_api("PUT", f"/members/{me['id']}", {"roles": [{"role": "employee"}], "status": "active"}, status=422)
    for role in ("platform_admin", "unknown"):
        admin_api("POST", "/members", {"email": email(), "roles": [{"role": role}]}, status=422)
    # A member of another company cannot be reached through this one.
    user, token = sign_up()
    other = platform("POST", "/tenants", {"legal_name": "Autre", "slug": f"t-{uuid4().hex}", "package_code": "STARTER"})["id"]
    add_membership(other, user, "tenant_admin")
    foreign = next(iter(Api(token).http.get(f"/api/v1/tenants/{other}/members").json()["items"]))
    admin_api("PUT", f"/members/{foreign['id']}", {"roles": [{"role": "employee"}], "status": "active"}, status=404)
    admin_api("PUT", f"/members/{uuid4()}", {"roles": [{"role": "employee"}], "status": "active"}, status=404)


def test_user_limit(admin_api, company):
    package(company.tenant, 2)
    admin_api("POST", "/members", {"email": email(), "roles": [{"role": "employee"}]}, status=202)
    assert "limite" in admin_api("POST", "/members", {"email": email(), "roles": [{"role": "employee"}]}, status=422)["detail"]
    second = next(m for m in members(admin_api).values() if m["status"] == "invited")
    admin_api("PUT", f"/members/{second['id']}", {"roles": [{"role": "employee"}], "status": "revoked"}, status=204)
    admin_api("POST", "/members", {"email": email(), "roles": [{"role": "employee"}]}, status=202)
    admin_api("PUT", f"/members/{second['id']}", {"roles": [{"role": "employee"}], "status": "active"}, status=422)


def test_user_limit_holds_under_concurrency(admin_api, company):
    package(company.tenant, 3)
    with ThreadPoolExecutor(5) as pool:
        codes = list(pool.map(lambda _: admin_api.http.post(f"{admin_api.base}/members", json={"email": email(), "roles": [{"role": "employee"}]}).status_code, range(5)))
    assert sorted(codes) == [202, 202, 422, 422, 422]


def test_package_controls_billing(company):
    api = company("tenant_admin")
    api.save_profile(COMPANY)
    customer = api("POST", "/customers", CUSTOMER)["id"]
    invoice = api.issued(customer)
    me = lambda: api.http.get("/api/v1/me").json()["memberships"][0]["features"]  # noqa: E731
    assert "finance" in me() and "inventory" not in me()

    package(company.tenant, 10, '{"hr": true}')
    assert me() == ["hr"]
    assert "offre" in api("POST", "/customers", CUSTOMER, status=403)["detail"]
    api("POST", f"/documents/{invoice}/payments", {"amount": 1, "paid_on": "2026-01-01"}, status=403)
    api("GET", f"/documents/{invoice}")
    assert api("GET", f"/documents/{invoice}/pdf").startswith(b"%PDF")

    package(company.tenant, 10, '{"all_modules": true}')
    api("POST", "/customers", CUSTOMER)
    execute("update licensing.subscriptions set ends_at = now() - interval '1 day' where tenant_id = %s", company.tenant)
    api("POST", "/customers", CUSTOMER, status=403)


def test_operator_manages_companies(company, platform):
    api = company("tenant_admin")
    path = f"/tenants/{company.tenant}"
    assert api.http.put(f"/api/v1{path}", json={"status": "active", "package_code": "ENTERPRISE"}).status_code == 403
    platform("PUT", path, {"status": "active", "package_code": "ENTERPRISE"}, status=204)
    row = next(t for t in platform("GET", "/tenants")["items"] if t["id"] == company.tenant)
    assert (row["status"], row["package_code"]) == ("active", "ENTERPRISE")
    platform("PUT", path, {"status": "active", "package_code": "UNKNOWN"}, status=404)

    small = package(company.tenant, 10)
    platform("PUT", path, {"status": "active", "package_code": "ENTERPRISE"}, status=204)
    execute("update licensing.packages set max_users = 1 where code = %s", small)
    company("employee")
    platform("PUT", path, {"status": "active", "package_code": small}, status=422)

    platform("PUT", path, {"status": "suspended", "package_code": "ENTERPRISE"}, status=204)
    api("GET", "/customers", status=403)
    platform("PUT", path, {"status": "active", "package_code": "ENTERPRISE"}, status=204)
    api("GET", "/customers")
