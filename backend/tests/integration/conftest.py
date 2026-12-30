"""Scenarios against a running Supabase (`supabase start`), never a production project.

Needs SUPABASE_URL, SUPABASE_ANON_KEY, SUPABASE_SERVICE_ROLE_KEY and TEST_DATABASE_URL (same project).
"""
import os
import time
from uuid import uuid4

os.environ["TZ"] = "Europe/Paris"  # the day of the application, set before the libraries read the clock
time.tzset()

import psycopg  # noqa: E402
import pytest  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from supabase import create_client  # noqa: E402

URL, ANON, SERVICE = (os.getenv(f"SUPABASE_{k}") for k in ("URL", "ANON_KEY", "SERVICE_ROLE_KEY"))
DATABASE = os.getenv("TEST_DATABASE_URL")
if not (DATABASE and URL and ANON and SERVICE):
    collect_ignore_glob = ["test_*.py"]

from app.main import app  # noqa: E402

COMPANY = {"legal_name": "Exemple", "legal_form": "SAS", "siren": "732 829 320", "vat_number": "FR44732829320",
           "address": "1 rue de la Paix", "postal_code": "75002", "city": "Paris"}
CUSTOMER = {"name": "Client & Fils <SARL>", "siren": "552100554", "address": "2 avenue Foch", "postal_code": "69006", "city": "Lyon"}
LINES = [
    {"description": "Conseil", "quantity": "2.5", "unit": "jour", "unit_price": "480.00", "vat_rate": "20"},
    {"description": "Livre", "item_kind": "goods", "quantity": 3, "unit_price": "9.99", "discount_percent": 10, "vat_rate": "5.5"},
]
HT, TTC = 1226.97, 1468.45  # 1200.00 + 26.97; VAT 240.00 + 1.48


class Api:
    def __init__(self, token, tenant=None, entity=None):
        self.http = TestClient(app, headers={"Authorization": f"Bearer {token}"})
        self.base = f"/api/v1/tenants/{tenant}/billing" if tenant else "/api/v1"
        self.entity = entity

    def __call__(self, method, path, body=None, status=None):
        response = self.http.request(method, self.base + path, json=body)
        assert response.status_code == (status or {"POST": 201}.get(method, 200)), response.text
        return response.json() if response.content and "json" in response.headers["content-type"] else response.content

    def document(self, customer, kind="invoice", lines=LINES, **extra):
        return self("POST", "/documents", {"entity_id": self.entity, "kind": kind, "customer_id": customer, "lines": lines, **extra})["id"]

    def issued(self, customer, **kw):
        doc = self.document(customer, **kw)
        self("POST", f"/documents/{doc}/issue", status=200)
        return doc


    def save_profile(self, profile, **kw):
        return self("PUT", f"/profile?entity_id={self.entity}", profile, **kw)


def execute(query, *params):
    """Test setup that the application itself is not allowed to do."""
    with psycopg.connect(DATABASE) as db:
        cursor = db.execute(query, params)
        return cursor.fetchone()[0] if cursor.description else None


def first_entity(tenant):
    return str(execute("select id from core.entities where tenant_id = %s order by code limit 1", tenant))


def add_membership(tenant, user, role, entity=None):
    execute("""with m as (insert into iam.tenant_memberships (tenant_id, user_id, status) values (%s, %s, 'active') returning id, tenant_id)
        insert into iam.member_roles (tenant_id, membership_id, role_id, entity_id)
        select m.tenant_id, m.id, r.id, %s from m, iam.roles r where r.code = %s""", tenant, user, entity, role)


@pytest.fixture(scope="session")
def admin():
    return create_client(URL, SERVICE)


@pytest.fixture(scope="session")
def sign_up(admin):
    def create():
        email, password = f"{uuid4().hex}@example.fr", uuid4().hex
        user = admin.auth.admin.create_user({"email": email, "password": password, "email_confirm": True}).user
        session = create_client(URL, ANON).auth.sign_in_with_password({"email": email, "password": password}).session
        return user.id, session.access_token
    return create


@pytest.fixture(scope="session")
def platform(sign_up):
    user, token = sign_up()
    execute("insert into platform.pilot_operators (user_id) values (%s)", user)
    return Api(token)


@pytest.fixture
def company(sign_up, platform):
    """A new company; returns a function giving API access with a role."""
    tenant = platform("POST", "/tenants", {"legal_name": "Exemple SAS", "slug": f"t-{uuid4().hex}", "package_code": "MEDIUM"})["id"]

    def member(role, entity=None):
        user, token = sign_up()
        add_membership(tenant, user, role, entity)
        return Api(token, tenant, entity or member.entity)
    member.tenant, member.entity = tenant, first_entity(tenant)
    return member


@pytest.fixture
def api(company):
    api = company("tenant_admin")
    api.save_profile(COMPANY)
    return api


@pytest.fixture
def customer(api):
    return api("POST", "/customers", CUSTOMER)["id"]


@pytest.fixture
def staff(company, sign_up):
    """API access of a new member, on the root of the company."""
    def account(role, entity=None):
        user, token = sign_up()
        add_membership(company.tenant, user, role, entity)
        api = Api(token)
        api.base, api.user = f"/api/v1/tenants/{company.tenant}", user
        return api
    return account
