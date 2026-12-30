from types import SimpleNamespace

import pytest
from fastapi.testclient import TestClient
from supabase import AuthApiError, PostgrestAPIError

from app.auth import get_supabase
from app.main import app

TENANT = "00000000-0000-0000-0000-000000000001"
NEW_TENANT = {"legal_name": "Exemple SAS", "slug": "exemple-sas", "package_code": "starter"}


class Query:
    """Minimal stand-in for a PostgREST query: applies eq/in filters to in-memory rows."""

    def __init__(self, db, name):
        self.db, self.name, self.rows = db, name, db.tables.get(name, [])

    def select(self, *_): return self
    def order(self, *_, **__): return self
    def limit(self, *_): return self

    def eq(self, column, value):
        self.rows = [r for r in self.rows if r.get(column) == value]
        return self

    def in_(self, column, values):
        self.rows = [r for r in self.rows if r.get(column) in values]
        return self

    def upsert(self, row, **_): return self.insert(row)

    def insert(self, row):
        self.db.written.append((self.name, row))
        return self

    def execute(self): return SimpleNamespace(data=self.rows)


class FakeSupabase:
    def __init__(self):
        self.tables, self.written, self.rpc_error, self.auth_error = {}, [], None, None
        self.auth = SimpleNamespace(
            get_user=self.get_user,
            admin=SimpleNamespace(invite_user_by_email=lambda email: SimpleNamespace(user=SimpleNamespace(id="invited"))),
        )

    def get_user(self, token):
        if self.auth_error:
            raise self.auth_error
        if token != "good":
            raise AuthApiError("bad token", 403, "bad_jwt")
        return SimpleNamespace(user=SimpleNamespace(id="u1", email="u1@example.fr"))

    def schema(self, name): return SimpleNamespace(table=lambda t: Query(self, f"{name}.{t}"))

    def rpc(self, *_):
        def execute():
            if self.rpc_error:
                raise PostgrestAPIError({"code": self.rpc_error, "message": "x", "hint": None, "details": None})
            return SimpleNamespace(data=TENANT)
        return SimpleNamespace(execute=execute)


@pytest.fixture
def sb():
    fake = FakeSupabase()
    app.dependency_overrides[get_supabase] = lambda: fake
    yield fake
    app.dependency_overrides.clear()


@pytest.fixture
def client(sb):
    return TestClient(app, headers={"Authorization": "Bearer good"})


def operator(sb, role, active=True):
    sb.tables["pilot.platform_operators"] = [{"user_id": "u1", "role": role, "is_active": active}]


def test_health():
    assert TestClient(app).get("/health").status_code == 200


@pytest.mark.parametrize("path", ["/v1/me", "/v1/tenants", "/v1/packages"])
@pytest.mark.parametrize("header", [{}, {"Authorization": "Bearer "}, {"Authorization": "Bearer bad"}])
def test_routes_require_a_valid_session(sb, path, header):
    assert TestClient(app).get(path, headers=header).status_code == 401


def test_auth_outage_is_not_reported_as_invalid_session(sb, client):
    sb.auth_error = AuthApiError("down", 500, "unexpected_failure")
    assert client.get("/v1/me").status_code == 503


def test_me_lists_companies_and_platform_role(sb, client):
    sb.tables["iam.tenant_memberships"] = [
        {"user_id": "u1", "tenant_id": TENANT, "role": "finance", "status": "active"},
        {"user_id": "someone-else", "tenant_id": "other", "role": "finance", "status": "active"},
    ]
    sb.tables["pilot.tenants"] = [{"id": TENANT, "legal_name": "A"}, {"id": "other", "legal_name": "B"}]
    body = client.get("/v1/me").json()
    assert body["platform_role"] is None
    assert [(m["tenant"]["legal_name"], m["role"]) for m in body["memberships"]] == [("A", "finance")]


@pytest.mark.parametrize("role,active,read,write", [
    (None, True, 403, 403),
    ("pilot_admin", False, 403, 403),
    ("pilot_support", True, 200, 403),
    ("pilot_auditor", True, 200, 403),
    ("pilot_admin", True, 200, 201),
])
def test_platform_permissions(sb, client, role, active, read, write):
    if role:
        operator(sb, role, active)
    assert client.get("/v1/tenants").status_code == read
    assert client.post("/v1/tenants", json=NEW_TENANT).status_code == write


@pytest.mark.parametrize("code,status", [("23505", 409), ("42501", 403), ("22023", 422)])
def test_create_tenant_maps_database_errors(sb, client, code, status):
    operator(sb, "pilot_admin")
    sb.rpc_error = code
    assert client.post("/v1/tenants", json=NEW_TENANT).status_code == status


@pytest.mark.parametrize("change", [{"slug": "Pas Valide"}, {"country_code": "12"}, {"package_code": "gold"}])
def test_create_tenant_rejects_invalid_input(sb, client, change):
    operator(sb, "pilot_admin")
    assert client.post("/v1/tenants", json=NEW_TENANT | change).status_code == 422


def test_invite_admin_records_membership_and_audit(sb, client):
    operator(sb, "pilot_admin")
    url = f"/v1/tenants/{TENANT}/invite-admin"
    assert client.post(url, json={"email": "a@example.fr"}).status_code == 404
    sb.tables["pilot.tenants"] = [{"id": TENANT, "status": "active"}]
    assert client.post(url, json={"email": "pas-un-email"}).status_code == 422
    assert client.post(url, json={"email": "a@example.fr"}).status_code == 202
    assert [name for name, _ in sb.written] == ["iam.tenant_memberships", "audit.events"]
