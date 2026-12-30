"""Settings of the platform and of each company, packages and licences."""
from datetime import date, timedelta
from uuid import uuid4

import pytest

from app import platform_settings

from .conftest import execute
from .test_people import people, team  # noqa: F401
from .test_purchasing import order, shop  # noqa: F401


@pytest.fixture(autouse=True)
def clean():
    execute("delete from core.setting_values where tenant_id is null")
    platform_settings.forget()
    yield
    execute("delete from core.setting_values where tenant_id is null")
    platform_settings.forget()


def values(api, path="/settings"):
    return {s["key"]: s for s in api("GET", path)["items"]}


def test_a_company_follows_the_platform_until_it_chooses(platform, staff):
    boss = staff("tenant_admin")
    assert values(boss)["reminders.contract_days"]["value"] == 30
    platform("PUT", "/settings/reminders.contract_days", {"value": 45}, 204)
    assert values(boss)["reminders.contract_days"]["value"] == 45
    boss("PUT", "/settings/reminders.contract_days", {"value": 10}, 204)
    found = values(boss)["reminders.contract_days"]
    assert (found["value"], found["inherited"], found["changed"]) == (10, 45, True)
    boss("PUT", "/settings/reminders.contract_days", {"value": None}, 204)
    assert values(boss)["reminders.contract_days"]["value"] == 45
    assert execute("select count(*) from audit.events where tenant_id = %s and action = 'setting.changed'", boss.base.rpartition("/")[2]) == 2


def test_values_are_checked(platform, staff):
    boss = staff("tenant_admin")
    for key, value in (("sharing.max_days", 0), ("sharing.max_days", 1.5), ("sharing.max_days", "3"), ("sharing.max_days", True), ("sharing.guests", 1), ("purchasing.approval_from", -1)):
        boss("PUT", f"/settings/{key}", {"value": value}, 422)
    boss("PUT", "/settings/unknown", {"value": 1}, 404)
    platform("PUT", "/settings/mail.security", {"value": "rot13"}, 422)
    platform("PUT", "/settings/mail.from", {"value": "a\nBcc: b"}, 422)


def test_each_level_has_its_own_rights(platform, staff):
    boss, other = staff("tenant_admin"), staff("employee")
    boss("PUT", "/settings/api.max_keys", {"value": 5}, 404)  # a setting of the platform
    assert not any(k.startswith("mail.") for k in values(boss))
    other("GET", "/settings", status=403)
    other("PUT", "/settings/sharing.guests", {"value": False}, 403)
    for method, path, body in (("GET", "/settings", None), ("PUT", "/settings/api.max_keys", {"value": 5}), ("GET", "/package-settings", None), ("POST", "/settings/mail-test", {"to": "a@example.fr"})):
        assert boss.http.request(method, f"/api/v1{path}", json=body).status_code == 403
    assert values(platform)["mail.enabled"]["value"] is False


def test_small_orders_need_no_approval(shop):
    shop.admin("PUT", "/settings/purchasing.approval_from", {"value": 1_000_000}, 204)
    found = order(shop, "submitted")
    assert shop.buyer("GET", f"/purchase-orders/{found}")["status"] == "approved"


def test_expenses_follow_the_rules_of_the_company(team):
    team.admin("PUT", "/settings/expenses.receipt_required", {"value": True}, 204)
    team.admin("PUT", "/settings/expenses.receipt_from", {"value": 50}, 204)
    team.admin("PUT", "/settings/expenses.max_age_days", {"value": 30}, 204)
    body = {"expense_date": str(date.today()), "category": "meal", "description": "Repas", "amount": 49, "submit": True}
    team.worker("POST", "/expenses", body)
    assert "justificatif" in str(team.worker("POST", "/expenses", body | {"amount": 50}, 422))
    team.worker("POST", "/expenses", body | {"amount": 50, "submit": False})
    assert "ancienne" in str(team.worker("POST", "/expenses", body | {"expense_date": str(date.today() - timedelta(days=31))}, 422))


def test_packages(platform, company):
    code = f"T{uuid4().hex[:8]}".upper()
    package = {"code": code, "name": "Essai", "max_users": 3, "features": ["hr"]}
    created = platform("POST", "/package-settings", package)["id"]
    platform("POST", "/package-settings", package, 422)
    platform("POST", "/package-settings", package | {"code": "AUTRE1", "features": ["unknown"]}, 422)
    platform("PUT", f"/tenants/{company.tenant}", {"status": "active", "package_code": code}, 204)
    boss = company("tenant_admin")
    company("employee")
    assert boss.http.get("/api/v1/me").json()["memberships"][0]["features"] == ["hr"]
    platform("PUT", f"/package-settings/{created}", package | {"features": ["hr", "documents"]})
    assert set(boss.http.get("/api/v1/me").json()["memberships"][0]["features"]) == {"hr", "documents"}
    platform("PUT", f"/package-settings/{created}", package | {"max_users": 1}, 422)
    assert next(p for p in platform("GET", "/package-settings")["items"] if p["code"] == code)["tenants"] == 1


def test_flags_that_are_not_modules_are_kept(platform):
    code = f"T{uuid4().hex[:8]}".upper()
    package = {"code": code, "name": "Tout", "max_users": 3, "features": ["hr"]}
    created = platform("POST", "/package-settings", package)["id"]
    execute("""update licensing.packages set feature_flags = '{"all_modules": true, "advanced_governance": true}' where id = %s""", created)
    platform("PUT", f"/package-settings/{created}", package)
    assert execute("select feature_flags from licensing.packages where id = %s", created) == {"hr": True, "advanced_governance": True}


def test_licences_are_limited_by_the_seats(platform, staff):
    boss, ana, bob = staff("tenant_admin"), staff("employee"), staff("employee")
    tenant = boss.base.rpartition("/")[2]
    path = "/licences/document_collaboration"
    boss("PUT", f"{path}/{ana.user}", {"assigned": True}, 422)
    assert boss.http.put(f"/api/v1/tenant-licences/{tenant}/document_collaboration", json={"seats": 9}).status_code == 403
    platform("PUT", f"/tenant-licences/{tenant}/document_collaboration", {"seats": 1}, 204)
    boss("PUT", f"{path}/{ana.user}", {"assigned": True}, 204)
    boss("PUT", f"{path}/{bob.user}", {"assigned": True}, 422)
    ana("PUT", f"{path}/{bob.user}", {"assigned": True}, 403)
    platform("PUT", f"/tenant-licences/{tenant}/document_collaboration", {"seats": 0}, 422)
    assert next(a for a in boss("GET", "/licences")["items"] if a["code"] == "document_collaboration")["user_ids"] == [ana.user]
    execute("update iam.tenant_memberships set status = 'suspended' where user_id = %s", ana.user)
    boss("PUT", f"{path}/{bob.user}", {"assigned": True}, 204)  # the licence came back
