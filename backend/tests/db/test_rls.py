"""Runs the real migrations on an empty PostgreSQL and checks tenant isolation.

Needs TEST_DATABASE_URL pointing to a disposable server (a temporary database is created on it).
"""
import json
import os
from pathlib import Path
from uuid import uuid4

import psycopg
import pytest
from psycopg import errors, sql
from psycopg.conninfo import make_conninfo

URL = os.getenv("TEST_DATABASE_URL")
pytestmark = pytest.mark.skipif(not URL, reason="TEST_DATABASE_URL is not set")

MIGRATIONS = Path(__file__).parents[3] / "supabase" / "migrations"
A, B = str(uuid4()), str(uuid4())
USERS = {n: str(uuid4()) for n in ("admin_a", "employee_a", "suspended_a", "admin_b", "both", "operator", "nobody")}


@pytest.fixture(scope="module")
def conn():
    name = f"cng_test_{uuid4().hex[:8]}"
    with psycopg.connect(URL, autocommit=True) as server:
        server.execute(sql.SQL("create database {}").format(sql.Identifier(name)))
        try:
            with psycopg.connect(make_conninfo(URL, dbname=name), autocommit=True) as db:
                db.execute(Path(__file__).with_name("supabase_stub.sql").read_text())
                for migration in sorted(MIGRATIONS.glob("*.sql")):
                    db.execute(migration.read_text())
                seed(db)
                yield db
        finally:
            server.execute(sql.SQL("drop database {} with (force)").format(sql.Identifier(name)))


def seed(db):
    for user in USERS.values():
        db.execute("insert into auth.users values (%s)", [user])
    for tenant, slug in ((A, "a"), (B, "b")):
        db.execute("insert into platform.tenants (id, legal_name, display_name, slug, status) values (%s, %s, %s, %s, 'active')", [tenant, slug, slug, slug])
        db.execute("insert into platform.tenant_settings (tenant_id) values (%s)", [tenant])
        db.execute("insert into audit.events (tenant_id, action, resource_type) values (%s, 'x', 'y')", [tenant])
        db.execute("insert into licensing.subscriptions (tenant_id, package_id) select %s, id from licensing.packages where code = 'MEDIUM'", [tenant])
    for user, tenant, role, status in (
        ("admin_a", A, "tenant_admin", "active"), ("employee_a", A, "employee", "active"),
        ("suspended_a", A, "tenant_admin", "suspended"), ("admin_b", B, "tenant_admin", "active"),
        ("both", A, "accountant", "active"), ("both", B, "accountant", "active"),
    ):
        db.execute("""with m as (insert into iam.tenant_memberships (tenant_id, user_id, status) values (%s, %s, %s) returning id)
            insert into iam.member_roles (tenant_id, membership_id, role_id) select %s, m.id, r.id from m, iam.roles r where r.code = %s""",
            [tenant, USERS[user], status, tenant, role])
    db.execute("insert into platform.pilot_operators (user_id) values (%s)", [USERS["operator"]])


def as_user(db, user, query, params=None, role="authenticated"):
    with db.transaction(force_rollback=True):
        db.execute(sql.SQL("set local role {}").format(sql.Identifier(role)))
        db.execute("select set_config('request.jwt.claims', %s, true)", [json.dumps({"sub": USERS[user]})])
        return db.execute(query, params).fetchall()


def visible(db, user, table, column="tenant_id"):
    return {str(r[0]) for r in as_user(db, user, f"select {column} from {table}")}


@pytest.mark.parametrize("user,tenants,admin_of", [
    ("admin_a", {A}, {A}), ("employee_a", {A}, set()), ("suspended_a", set(), set()),
    ("admin_b", {B}, {B}), ("both", {A, B}, set()), ("nobody", set(), set()),
])
def test_members_only_see_their_companies(conn, user, tenants, admin_of):
    assert visible(conn, user, "platform.tenants", "id") == tenants
    assert visible(conn, user, "platform.tenant_settings") == tenants
    assert visible(conn, user, "licensing.subscriptions") == tenants
    assert visible(conn, user, "audit.events") == admin_of


def test_members_only_see_their_own_membership(conn):
    assert visible(conn, "admin_a", "iam.tenant_memberships", "user_id") == {USERS["admin_a"]}


def test_old_invoice_tables_are_closed_to_the_browser(conn):
    for table in ("customers", "invoices", "invoice_lines", "payments"):
        with pytest.raises(errors.InsufficientPrivilege):
            as_user(conn, "admin_a", f"select id from finance.{table}")


def test_suspended_tenant_loses_access(conn):
    with conn.transaction(force_rollback=True):
        conn.execute("update platform.tenants set status = 'suspended' where id = %s", [B])
        assert visible(conn, "admin_b", "audit.events") == set()


@pytest.mark.parametrize("statement", [
    "update iam.tenant_memberships set role_code = 'tenant_admin' returning id",
    "insert into iam.tenant_memberships (tenant_id, user_id, role_code) select tenant_id, user_id, role_code from iam.tenant_memberships returning id",
    "insert into iam.member_roles select * from iam.member_roles returning id",
    "insert into core.departments (tenant_id, code, name) select id, 'x', 'x' from platform.tenants returning id",
    "update core.entities set name = 'xx' returning id",
    "delete from audit.events returning id",
    "update platform.tenants set status = 'active' returning id",
    "insert into platform.pilot_operators (user_id) select auth.uid() returning user_id",
    "update licensing.packages set max_users = 1 returning id",
])
@pytest.mark.parametrize("user", ["employee_a", "admin_a", "operator"])
def test_browser_users_cannot_write(conn, user, statement):
    with pytest.raises(errors.InsufficientPrivilege):
        as_user(conn, user, statement)


def test_every_table_has_rls(conn):
    rows = conn.execute("""select c.oid::regclass::text from pg_class c join pg_namespace n on n.oid = c.relnamespace
        where c.relkind = 'r' and not c.relrowsecurity
        and n.nspname in ('public', 'platform', 'iam', 'licensing', 'finance', 'audit', 'billing', 'core')""").fetchall()
    assert rows == []


def test_backend_can_write_but_not_rewrite_the_audit_log(conn):
    assert as_user(conn, "nobody", "insert into audit.events (action, resource_type) values ('x', 'y') returning id", role="service_role")
    for statement in ("update audit.events set action = 'z' returning id", "delete from audit.events returning id"):
        with pytest.raises(errors.InsufficientPrivilege):
            as_user(conn, "nobody", statement, role="service_role")


def test_browser_cannot_run_backend_functions(conn):
    for call in ("iam.list_members(%s, %s)", "audit.list_events(%s, %s, 0, 1)", "iam.access(%s, %s)", "core.list_entities(%s, %s)", "billing.delete_draft(%s, %s, null)"):
        with pytest.raises(errors.InsufficientPrivilege):
            as_user(conn, "admin_a", f"select {call}", [A, USERS["admin_a"]])
    with pytest.raises(errors.InsufficientPrivilege):
        as_user(conn, "admin_a", "select iam.user_id_by_email('x')")


CREATE = "select platform.create_tenant(%s, 'Exemple SAS', 'exemple', 'STARTER')"


def test_only_the_backend_with_an_admin_creates_tenants(conn):
    assert as_user(conn, "nobody", CREATE, [USERS["operator"]], role="service_role")
    for actor, role in (("operator", "authenticated"), ("admin_a", "service_role")):
        with pytest.raises(errors.InsufficientPrivilege):
            as_user(conn, actor, CREATE, [USERS[actor]], role=role)


def test_email_confirmation_activates_the_invitation(conn):
    with conn.transaction(force_rollback=True):
        conn.execute("insert into iam.tenant_memberships (tenant_id, user_id, role_code, status) values (%s, %s, 'tenant_admin', 'invited')", [A, USERS["nobody"]])
        assert visible(conn, "nobody", "platform.tenants", "id") == set()
        conn.execute("update auth.users set email_confirmed_at = now() where id = %s", [USERS["nobody"]])
        assert visible(conn, "nobody", "platform.tenants", "id") == {A}


def test_even_the_database_owner_cannot_change_an_issued_invoice(conn):
    with conn.transaction(force_rollback=True):
        customer, doc = conn.execute("""with c as (insert into billing.customers (tenant_id, name, siren, address, postal_code, city)
            values (%s, 'C', '552100554', 'a', '1', 'b') returning id)
            select id, gen_random_uuid() from c""", [A]).fetchone()
        conn.execute("""insert into billing.company_profiles (tenant_id, entity_id, legal_name, siren, address, postal_code, city, vat_number)
            select tenant_id, id, 'AA', '732829320', 'a', '1', 'b', 'FR1' from core.entities where tenant_id = %s""", [A])
        entity = conn.execute("select id from core.entities where tenant_id = %s", [A]).fetchone()[0]
        line = {"description": "x", "item_kind": "service", "quantity": 1, "unit": "u", "unit_price": 10, "vat_rate": 20}
        data = json.dumps({"entity_id": str(entity), "kind": "invoice", "customer_id": str(customer), "lines": [line]})
        doc = conn.execute("select billing.save_document(%s, %s, null, %s)", [A, USERS["admin_a"], data]).fetchone()[0]
        conn.execute("select billing.issue_document(%s, %s, %s)", [A, USERS["admin_a"], doc])
        for statement in (
            "update billing.documents set total_ttc = 1 where id = %s", "update billing.documents set status = 'draft', number = null where id = %s",
            "delete from billing.documents where id = %s", "update billing.document_lines set quantity = 2 where document_id = %s",
            "delete from billing.document_lines where document_id = %s",
        ):
            with pytest.raises(errors.RaiseException), conn.transaction():
                conn.execute(statement, [doc])
