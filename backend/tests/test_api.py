import json
from types import SimpleNamespace

import pytest
import yaml
from fastapi.testclient import TestClient
from supabase import AuthApiError, PostgrestAPIError

from app.auth import get_supabase
from app.main import app

TENANT = "00000000-0000-0000-0000-000000000001"
TOKEN = "header.eyJhYWwiOiAiYWFsMSJ9.signature"  # {"aal": "aal1"}
NEW_TENANT = {"legal_name": "Exemple SAS", "slug": "exemple-sas", "package_code": "STARTER"}


class Query:
    """Minimal stand-in for a PostgREST query: applies eq/in filters to in-memory rows."""

    def __init__(self, db, name):
        self.db, self.name, self.rows = db, name, db.tables.get(name, [])

    def select(self, *_): return self
    def order(self, *_, **__): return self
    def limit(self, *_): return self
    def range(self, *_): return self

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
        if token != TOKEN:
            raise AuthApiError("bad token", 403, "bad_jwt")
        return SimpleNamespace(user=SimpleNamespace(id="u1", email="u1@example.fr", factors=None))

    def schema(self, name): return SimpleNamespace(table=lambda t: Query(self, f"{name}.{t}"), rpc=self.rpc)

    def rpc(self, name, *_):
        def execute():
            if name == "platform_settings":
                return SimpleNamespace(data={})
            if name == "access":
                return SimpleNamespace(data={"permissions": {}, "mfa_required": False})
            if name == "tenant_license":
                return SimpleNamespace(data={"features": ["finance"]})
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
    return TestClient(app, headers={"Authorization": f"Bearer {TOKEN}"})


def operator(sb, active=True):
    sb.tables["platform.pilot_operators"] = [{"user_id": "u1", "is_active": active}]


def test_health():
    assert TestClient(app).get("/health").status_code == 200


@pytest.mark.parametrize("path", ["/api/v1/me", "/api/v1/tenants", "/api/v1/packages"])
@pytest.mark.parametrize("header", [{}, {"Authorization": "Bearer "}, {"Authorization": "Bearer bad"}])
def test_routes_require_a_valid_session(sb, path, header):
    assert TestClient(app).get(path, headers=header).status_code == 401


def test_auth_outage_is_not_reported_as_invalid_session(sb, client):
    sb.auth_error = AuthApiError("down", 500, "unexpected_failure")
    assert client.get("/api/v1/me").status_code == 503


def test_me_lists_companies_and_platform_role(sb, client):
    sb.tables["iam.tenant_memberships"] = [
        {"user_id": "u1", "tenant_id": TENANT, "status": "active"},
        {"user_id": "someone-else", "tenant_id": "other", "status": "active"},
    ]
    sb.tables["platform.tenants"] = [{"id": TENANT, "legal_name": "A"}, {"id": "other", "legal_name": "B"}]
    body = client.get("/api/v1/me").json()
    assert body["is_operator"] is False
    assert [m["tenant"]["legal_name"] for m in body["memberships"]] == ["A"]
    assert body["memberships"][0]["features"] == ["finance"]


@pytest.mark.parametrize("active,read,write", [(None, 403, 403), (False, 403, 403), (True, 200, 201)])
def test_platform_permissions(sb, client, active, read, write):
    if active is not None:
        operator(sb, active)
    assert client.get("/api/v1/tenants").status_code == read
    assert client.post("/api/v1/tenants", json=NEW_TENANT).status_code == write


@pytest.mark.parametrize("code,status", [("23505", 409), ("42501", 403), ("22023", 422)])
def test_create_tenant_maps_database_errors(sb, client, code, status):
    operator(sb)
    sb.rpc_error = code
    assert client.post("/api/v1/tenants", json=NEW_TENANT).status_code == status


@pytest.mark.parametrize("change", [{"slug": "Pas Valide"}, {"country_code": "12"}, {"package_code": ""}])
def test_create_tenant_rejects_invalid_input(sb, client, change):
    operator(sb)
    assert client.post("/api/v1/tenants", json=NEW_TENANT | change).status_code == 422


def test_errors_share_one_format_and_a_request_id(sb, client):
    refused = client.get("/api/v1/tenants", headers={"X-Request-ID": "my-request-1"})
    assert refused.headers["X-Request-ID"] == "my-request-1"
    assert refused.json() == {"detail": "Pilot operator access required", "code": "forbidden", "request_id": "my-request-1"}
    operator(sb)
    invalid = client.post("/api/v1/tenants", json={"slug": "secret value"}, headers={"X-Request-ID": "not valid!"})
    body = invalid.json()
    assert invalid.status_code == 422 and body["code"] == "invalid_request" and "secret value" not in invalid.text
    assert body["request_id"] == invalid.headers["X-Request-ID"] != "not valid!"
    assert client.get("/nowhere").json()["code"] == "not_found"


def test_access_log_has_the_route_but_no_identifier(sb, client, caplog):
    caplog.set_level("INFO", "cng.access")
    client.put(f"/api/v1/tenants/{TENANT}", json={})
    line = json.loads(caplog.messages[-1])
    assert (line["route"], line["method"], line["status"]) == ("/api/v1/tenants/{tenant_id}", "PUT", 403)
    assert TENANT not in caplog.text


def test_unexpected_errors_do_not_leak_details(sb, client, caplog):
    operator(sb)
    sb.rpc_error = "XX000"
    response = client.post("/api/v1/tenants", json=NEW_TENANT, headers={"Origin": "http://localhost:5173"})
    assert response.status_code == 500 and response.json()["code"] == "internal_error"
    assert response.headers["access-control-allow-origin"] and response.json()["request_id"] in caplog.text


def test_contract_describes_every_endpoint():
    http = TestClient(app)
    schema = http.get("/openapi.json").json()
    assert yaml.safe_load(http.get("/openapi.yaml").text) == schema
    for path, operations in schema["paths"].items():
        for method, operation in operations.items():
            if path in ("/health", "/ready", "/api/v1/token", "/api/v1/legal") or path.startswith(("/api/v1/shared/", "/api/v1/signing/")):  # the key or the link is the proof
                assert "security" not in operation
            else:
                assert path.startswith("/api/v1/") and operation["security"] and operation["tags"]
                assert operation.get("x-permission") or path in ("/api/v1/me", "/api/v1/me/profile"), (method, path)
                assert operation["responses"]["403"]["content"]["application/json"]["schema"]["$ref"].endswith("/Error")
    issue = schema["paths"]["/api/v1/tenants/{tenant_id}/billing/documents/{document_id}/issue"]["post"]
    assert (issue["x-permission"], issue["x-feature"]) == ("finance.manage", "finance")


def test_large_requests_are_refused_even_without_their_size(sb, client):
    from app.http import MAX_BODY

    def parts():  # sent by pieces: no Content-Length
        for _ in range(MAX_BODY // 65536 + 2):
            yield b"x" * 65536
    for body in (parts(), b"x" * (MAX_BODY + 1)):
        response = client.post("/api/v1/tenants", content=body, headers={"Content-Type": "application/json"})
        assert (response.status_code, response.json()["code"]) == (413, "too_large"), response.text
        assert response.json()["request_id"] == response.headers["X-Request-ID"]


def test_an_outage_of_the_accounts_is_not_a_fault(sb, client):
    from supabase import AuthRetryableError
    sb.auth_error = AuthRetryableError("unreachable", 0)
    assert client.get("/api/v1/me").status_code == 503
