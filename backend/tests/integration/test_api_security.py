"""Every route of the API, called by people who must not get in. A new route is covered as soon as it exists."""
import re
from uuid import uuid4

import httpx
import pytest
from fastapi.testclient import TestClient

from app import limits
from app.config import get_settings
from app.contract import api_routes
from app.main import app

from .conftest import ANON, URL, Api, execute

OPEN = ("/health", "/ready", "/api/v1/token", "/api/v1/legal")
OPEN_PREFIXES = ("/api/v1/shared/", "/api/v1/signing/")  # the secret of the link is the proof
ROUTES = sorted((m, r.path) for r in api_routes(app) for m in r.methods if r.path not in OPEN and not r.path.startswith(OPEN_PREFIXES))


def address(path, tenant):
    return re.sub(r"{\w+}", lambda _: str(uuid4()), path.replace("{tenant_id}", str(tenant)))


@pytest.fixture(autouse=True)
def fresh_counters():
    limits._counts.clear()
    yield
    limits._counts.clear()


def test_nothing_answers_without_a_session(company):
    http = TestClient(app)
    wrong = {}
    for method, path in ROUTES:
        for headers in ({}, {"Authorization": f"Bearer {ANON}"}):  # the public key of the site is not a session
            limits._counts.clear()
            response = http.request(method, address(path, company.tenant), headers=headers)
            if response.status_code != 401:
                wrong[method, path, bool(headers)] = response.status_code
    assert len(ROUTES) > 250 and not wrong


def test_another_company_gets_nothing(company, platform, sign_up):
    """The administrator of one company, on every route of another one, then on those of the platform."""
    from .conftest import add_membership
    other = platform("POST", "/tenants", {"legal_name": "Autre", "slug": f"t-{uuid4().hex}", "package_code": "ENTERPRISE"})["id"]
    user, token = sign_up()
    add_membership(other, user, "tenant_admin")
    http = TestClient(app, headers={"Authorization": f"Bearer {token}"})
    wrong = {}
    for method, path in ROUTES:
        if path in ("/api/v1/me", "/api/v1/me/profile"):  # one's own account
            continue
        limits._counts.clear()
        response = http.request(method, address(path, company.tenant))
        if response.status_code != 403:
            wrong[method, path] = response.status_code
    assert not wrong


def test_the_database_shows_nothing_to_a_stranger(company, sign_up, api, customer):
    """Straight to the database, around the API, with a valid account that belongs to no company."""
    _, token = sign_up()
    tables = execute("""select array_agg(n.nspname || '.' || c.relname order by 1) from pg_class c join pg_namespace n on n.oid = c.relnamespace
        where c.relkind in ('r', 'v') and has_table_privilege('authenticated', c.oid, 'select') and has_schema_privilege('authenticated', n.oid, 'usage')
          and exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'tenant_id')
          and n.nspname in ('platform', 'iam', 'licensing', 'audit', 'billing', 'core', 'documents', 'hr', 'procurement', 'inventory', 'finance', 'crm', 'projects', 'reports', 'payroll', 'ai', 'workflow')""")
    assert "billing.customers" in tables
    seen = {}
    with httpx.Client(headers={"apikey": ANON, "Authorization": f"Bearer {token}"}) as http:
        for name in tables:
            schema, table = name.split(".")
            response = http.get(f"{URL}/rest/v1/{table}", params={"tenant_id": "not.is.null", "limit": 1}, headers={"Accept-Profile": schema})
            if response.status_code != 200 or response.json():
                seen[name] = response.status_code
    # A system role has no company: the filter leaves it out. Any row here belongs to somebody else.
    assert not seen


def test_nobody_writes_around_the_api():
    """No table can be written, and no function that changes something can be called, with a session alone."""
    assert execute("""select count(*) from information_schema.role_table_grants where grantee in ('anon', 'authenticated') and privilege_type <> 'SELECT'
        and table_schema in ('platform', 'iam', 'licensing', 'audit', 'billing', 'core', 'documents', 'hr', 'time_tracking', 'procurement', 'inventory', 'finance', 'crm', 'projects', 'reports', 'payroll', 'ai', 'workflow', 'private')""") == 0
    assert execute("""select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where p.provolatile = 'v' and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute'))
        and n.nspname in ('platform', 'iam', 'licensing', 'audit', 'billing', 'core', 'documents', 'hr', 'time_tracking', 'procurement', 'inventory', 'finance', 'crm', 'projects', 'reports', 'payroll', 'ai', 'workflow', 'private')""") == 0
    assert execute("""select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace where c.relkind = 'r' and not c.relrowsecurity
        and n.nspname in ('platform', 'iam', 'licensing', 'audit', 'billing', 'core', 'documents', 'hr', 'time_tracking', 'procurement', 'inventory', 'finance', 'crm', 'projects', 'reports', 'payroll', 'ai', 'workflow', 'private')""") == 0
    assert execute("""select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where p.prosecdef and n.nspname in ('platform', 'iam', 'licensing', 'audit', 'billing', 'core', 'documents', 'hr',
        'time_tracking', 'procurement', 'inventory', 'finance', 'crm', 'projects', 'reports', 'payroll', 'ai', 'workflow', 'private') and not exists (select 1 from unnest(p.proconfig) s where s like 'search_path=%%')""") == 0


def test_strangers_cannot_sign_up():
    """An account comes from an invitation only."""
    response = httpx.post(f"{URL}/auth/v1/signup", headers={"apikey": ANON}, json={"email": f"{uuid4().hex}@example.fr", "password": uuid4().hex})
    assert response.status_code in (400, 403, 422) and response.json()["error_code"] == "signup_disabled"


def test_someone_trying_tokens_is_stopped(monkeypatch):
    monkeypatch.setattr(get_settings(), "requests_per_address", 3)
    stranger = Api("a.b.c")
    for _ in range(3):
        stranger("GET", "/me", status=401)
    stranger("GET", "/me", status=429)
    http = TestClient(app)
    answers = [http.post("/api/v1/shared/open", json={"token": "x" * 40}).status_code for _ in range(4)]
    assert answers == [404, 404, 404, 429]
    assert http.post("/api/v1/signing/open", json={"token": "x" * 40}).status_code == 429
    assert http.post("/api/v1/token", json={"api_key": "cng_x"}).status_code == 429
