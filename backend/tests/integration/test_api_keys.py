from datetime import datetime, timedelta, timezone

import pytest

from app import limits, platform_settings, usage

from .conftest import CUSTOMER, Api, add_membership, execute

NEXT_MONTH = (datetime.now(timezone.utc) + timedelta(days=30)).isoformat()


@pytest.fixture
def boss(company):
    api = company("tenant_admin")
    api.base = f"/api/v1/tenants/{company.tenant}"
    return api


def new_key(boss, role="accountant", name="Site web", **change):
    return boss("POST", "/api-keys", {"name": name, "roles": [{"role": role}], "expires_at": NEXT_MONTH} | change)


def token(key, status=200):
    return Api("none")("POST", "/token", {"api_key": key}, status)


def client(key, tenant):
    api = Api(token(key)["access_token"])
    api.base = f"/api/v1/tenants/{tenant}"
    return api


def test_a_key_works_with_its_own_roles_and_only_them(boss, company):
    created = new_key(boss)
    machine = client(created["key"], company.tenant)
    machine("POST", "/billing/customers", CUSTOMER)
    assert len(machine("GET", "/billing/customers")["items"]) == 1  # read with Row Level Security
    machine("GET", "/members", status=403)
    listed = boss("GET", "/api-keys")["items"]
    assert [(k["name"], k["status"], k["last_used_at"] is not None) for k in listed] == [("Site web", "active", True)]
    assert created["key"] not in str(listed)
    events = boss("GET", "/audit")["items"]
    assert any(e["action"] == "api_key.created" for e in events)
    assert created["key"][-20:] not in str(events)


def test_a_key_is_not_a_person_and_never_manages_access(boss, company):
    before = boss("GET", "/members")
    machine = client(new_key(boss, "tenant_admin")["key"], company.tenant)
    after = boss("GET", "/members")
    assert (after["license"]["used_users"], len(after["items"])) == (before["license"]["used_users"], len(before["items"]))
    machine("POST", "/entities", {"code": "LYON", "name": "Lyon", "country_code": "FR", "currency_code": "EUR"})
    assert "Clé d'API Site web" in {e["actor_email"] for e in boss("GET", "/audit")["items"]}
    machine("GET", "/api-keys", status=403)
    machine("POST", "/api-keys", {"name": "Autre", "roles": [{"role": "employee"}], "expires_at": NEXT_MONTH}, 403)
    machine("POST", "/members", {"email": "x@example.fr", "roles": [{"role": "employee"}]}, 403)
    machine("POST", "/roles", {"name": "Tout", "permissions": ["users.manage"]}, 403)


def test_a_revoked_or_expired_key_stops_at_once(boss, company):
    first, second = new_key(boss), new_key(boss, name="Banque")
    machines = [client(k["key"], company.tenant) for k in (first, second)]
    boss("DELETE", f"/api-keys/{first['id']}", status=204)
    execute("update iam.api_keys set expires_at = now() where user_id = %s", second["id"])
    for key, machine in zip((first, second), machines):
        assert machine.http.get(machine.base + "/reports").status_code == 403
        rows = machine.http.get(machine.base + "/billing/customers")
        assert rows.status_code == 403 or rows.json()["items"] == []
        token(key["key"], 401)
    boss("DELETE", f"/api-keys/{first['id']}", status=404)
    assert {k["status"] for k in boss("GET", "/api-keys")["items"]} == {"revoked", "expired"}


@pytest.mark.parametrize("change", [{"expires_at": "2020-01-01T00:00:00Z"}, {"expires_at": "2099-01-01T00:00:00Z"}, {"expires_at": "2027-01-01T00:00:00"},
                                    {"roles": []}, {"roles": [{"role": "platform_admin"}]}, {"name": " "}])
def test_invalid_keys_are_refused_without_leaving_an_account(boss, change):
    count = "select count(*) from auth.users where email like '%%@api-keys.cng.invalid'"
    before = execute(count)
    boss("POST", "/api-keys", {"name": "Site", "roles": [{"role": "accountant"}], "expires_at": NEXT_MONTH} | change, 422)
    assert execute(count) == before


def test_names_are_unique_and_keys_belong_to_their_company(boss, company, sign_up, platform):
    key = new_key(boss)
    new_key_body = {"name": "site WEB", "roles": [{"role": "accountant"}], "expires_at": NEXT_MONTH}
    boss("POST", "/api-keys", new_key_body, 422)
    other = platform("POST", "/tenants", {"legal_name": "Autre", "slug": f"o-{company.tenant}", "package_code": "MEDIUM"})["id"]
    user, access = sign_up()
    add_membership(other, user, "tenant_admin")
    stranger = Api(access)
    stranger.base = f"/api/v1/tenants/{other}"
    assert stranger("GET", "/api-keys")["items"] == []
    stranger("DELETE", f"/api-keys/{key['id']}", status=404)
    client(key["key"], other)("GET", "/reports", status=403)


@pytest.mark.parametrize("key", ["", "cng_x", "cng_" + "0" * 32 + "_" + "a" * 43])
def test_wrong_keys_get_no_token(key):
    token(key, 401)


def test_only_administrators_see_keys_and_usage(company):
    for role in ("employee", "accountant"):
        api = company(role)
        api.base = f"/api/v1/tenants/{company.tenant}"
        api("GET", "/api-keys", status=403)
        api("GET", "/api-usage", status=403)


def test_usage_is_counted_by_company_without_identifiers(boss, company, platform, sign_up):
    machine = client(new_key(boss)["key"], company.tenant)
    machine("GET", "/billing/customers")
    machine("GET", "/members", status=403)
    outsider = Api(sign_up()[1])
    outsider.base = boss.base
    outsider("GET", "/members", status=403)
    usage.flush()
    data = boss("GET", "/api-usage?days=7")
    assert (data["requests"], data["errors"], len(data["days"])) == (3, 1, 7)  # the outsider is not counted here
    assert data["days"][-1]["requests"] == 3
    assert "/api/v1/tenants/{tenant_id}/members" in {e["route"] for e in data["endpoints"]}
    assert {(c["name"], c["requests"]) for c in data["callers"] if c["api_key"]} == {("Clé d'API Site web", 2)}
    assert [(k["requests"], k["errors"]) for k in boss("GET", "/api-keys")["items"]] == [(2, 1)]
    overview = platform("GET", "/api-usage")
    assert overview["requests"] >= 4 and any(t["name"] == "Exemple SAS" for t in overview["tenants"])
    platform("GET", "/api-usage?days=400", status=422)
    assert outsider.http.get("/api/v1/api-usage").status_code == 403


def test_too_many_requests_are_refused(boss, monkeypatch):
    monkeypatch.setattr(platform_settings, "load", lambda sb: {"api.requests_per_minute": 2})
    limits._counts.clear()
    answers = [boss.http.get("/api/v1/me") for _ in range(6)]  # the minute can change once on the way
    refused = [a for a in answers if a.status_code == 429]
    assert refused and refused[0].json()["code"] == "rate_limited" and 0 < int(refused[0].headers["Retry-After"]) <= 60
