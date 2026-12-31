"""Two-factor authentication: once activated it is always asked, and a company or the Pilot can require it."""
import base64
import hashlib
import hmac
import struct
import time
from datetime import datetime, timedelta, timezone

import httpx
import pytest

from app import platform_settings

from .conftest import ANON, URL, Api, execute


def code(secret):
    digest = hmac.new(base64.b32decode(secret + "=" * (-len(secret) % 8)), struct.pack(">Q", int(time.time()) // 30), hashlib.sha1).digest()
    start = digest[-1] & 15
    return f"{(struct.unpack('>I', digest[start:start + 4])[0] & 0x7FFFFFFF) % 1_000_000:06d}"


def auth(token, method, path, body=None):
    response = httpx.request(method, f"{URL}/auth/v1{path}", headers={"apikey": ANON, "Authorization": f"Bearer {token}"}, json=body)
    assert response.status_code == 200, response.text
    return response.json()


def activate(api):
    """The same person with a second factor: their new session. `api` keeps the former one."""
    token = api.http.headers["Authorization"].removeprefix("Bearer ")
    factor = auth(token, "POST", "/factors", {"factor_type": "totp", "friendly_name": "Téléphone"})
    challenge = auth(token, "POST", f"/factors/{factor['id']}/challenge", {})
    session = auth(token, "POST", f"/factors/{factor['id']}/verify", {"challenge_id": challenge["id"], "code": code(factor["totp"]["secret"])})
    strong = Api(session["access_token"])
    strong.base, strong.user = api.base, getattr(api, "user", None)
    return strong


def tables(api, table):
    """What the token reads without the API."""
    token = api.http.headers["Authorization"]
    schema, name = table.split(".")
    response = httpx.get(f"{URL}/rest/v1/{name}?select=*", headers={"apikey": ANON, "Authorization": token, "Accept-Profile": schema})
    assert response.status_code == 200, response.text
    return response.json()


def me(api):
    return api.http.get("/api/v1/me")


def test_a_password_alone_is_not_enough_once_activated(staff):
    boss = staff("tenant_admin")
    assert len(tables(boss, "iam.tenant_memberships")) > 0
    strong = activate(boss)
    # GoTrue closes the other sessions or lowers them: either way, the former token opens nothing.
    assert me(boss).status_code in (401, 403)
    assert boss.http.get(f"{boss.base}/members").status_code in (401, 403)
    assert tables(boss, "iam.tenant_memberships") == []
    assert me(strong).status_code == 200 and len(tables(strong, "iam.tenant_memberships")) > 0


def test_a_company_can_require_it(staff, platform):
    boss, ana = staff("tenant_admin"), staff("accountant")
    key = boss("POST", "/api-keys", {"name": "Boutique", "roles": [{"role": "accountant"}], "expires_at": (datetime.now(timezone.utc) + timedelta(30)).isoformat()})["key"]
    token = ana.http.post("/api/v1/token", json={"api_key": key}).json()["access_token"]
    boss("PUT", "/settings/security.mfa_required", {"value": True}, 204)
    assert "Mon compte" in ana.http.get(f"{ana.base}/members").json()["detail"]
    seen, = me(ana).json()["memberships"]
    assert seen["access"] is None and seen["needs_two_factor"] is True
    assert tables(ana, "platform.tenants") is not None and tables(ana, "billing.customers") == [] and tables(ana, "audit.events") == []
    strong = activate(ana)
    seen, = me(strong).json()["memberships"]
    assert seen["access"] and seen["needs_two_factor"] is False
    # An integration has no telephone.
    assert Api(token).http.get("/api/v1/me").json()["memberships"][0]["needs_two_factor"] is False


@pytest.fixture
def required(platform):
    platform("PUT", "/settings/security.mfa_operators", {"value": True}, 204)
    platform_settings.forget()
    yield
    execute("delete from core.setting_values where key = 'security.mfa_operators'")
    platform_settings.forget()


def test_the_pilot_team(sign_up, required):
    user, token = sign_up()
    execute("insert into platform.pilot_operators (user_id) values (%s)", user)
    weak = Api(token)
    assert me(weak).json()["operator_needs_two_factor"] is True
    weak("GET", "/tenants", status=403)
    activate(weak)("GET", "/tenants")


def test_a_lost_telephone(staff, platform):
    ana = staff("employee")
    strong = activate(ana)
    email = me(strong).json()["user"]["email"]
    assert strong.http.post("/api/v1/accounts/two-factor-reset", json={"email": email}).status_code == 403
    platform("POST", "/accounts/two-factor-reset", {"email": email}, 204)
    assert execute("select count(*) from auth.mfa_factors where user_id = %s", ana.user) == 0
    platform("POST", "/accounts/two-factor-reset", {"email": email}, 422)


def test_headers(staff):
    headers = me(staff("employee")).headers
    assert headers["cache-control"] == "no-store" and headers["x-content-type-options"] == "nosniff" and "frame-ancestors 'none'" in headers["content-security-policy"]
