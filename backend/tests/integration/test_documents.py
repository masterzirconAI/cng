"""Central document storage, with both providers."""
import hashlib
from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

import psycopg
import pytest

from app.config import get_settings
from app.modules.documents import router as documents_router

from .conftest import DATABASE, Api, execute, first_entity

PDF = b"%PDF-1.7\n" + b"contenu " * 50


@pytest.fixture(params=["supabase", "file_share"], autouse=True)
def provider(request, monkeypatch, tmp_path):
    monkeypatch.setattr(get_settings(), "storage_provider", request.param)
    monkeypatch.setattr(get_settings(), "storage_root", str(tmp_path))
    return request.param


class Files(Api):
    def __init__(self, api, tenant):
        self.http, self.entity, self.base = api.http, api.entity, f"/api/v1/tenants/{tenant}/documents"

    def upload(self, content=PDF, name="contrat.pdf", status=201, path="", **form):
        data = {} if path else {"entity_id": self.entity, **form}
        response = self.http.post(self.base + path, files={"file": (name, content)}, data=data)
        assert response.status_code == status, response.text
        return response.json()

    def titles(self, query=""):
        return [d["title"] for d in self("GET", f"?{query}")["items"]]


@pytest.fixture
def files(company):
    return lambda role, entity=None: Files(company(role, entity), company.tenant)


@pytest.fixture
def admin_files(files):
    return files("tenant_admin")


def test_document_lifecycle(admin_files, company):
    api = admin_files
    doc = api.upload(title="Contrat cadre")["id"]
    second = PDF + b"v2"
    assert api.upload(second, "contrat-signe.pdf", path=f"/{doc}/versions") == {"id": doc, "version": 2}
    api.upload(second, path=f"/{doc}/versions", status=422)  # identical
    found = api("GET", f"/{doc}")
    assert (found["title"], found["current_version"], [v["version"] for v in found["versions"]]) == ("Contrat cadre", 2, [2, 1])
    assert found["versions"][0]["checksum_sha256"] == hashlib.sha256(second).hexdigest()
    assert "storage" not in str(found)

    response = api.http.get(f"{api.base}/{doc}/content")
    assert response.content == second and response.headers["content-type"] == "application/pdf"
    assert response.headers["content-disposition"] == "attachment; filename*=UTF-8''contrat-signe.pdf"
    assert api("GET", f"/{doc}/content?version=1") == PDF
    api("GET", f"/{doc}/content?version=3", status=404)

    change = {"title": "Contrat 2027", "classification": "internal"}
    api("PUT", f"/{doc}", change | {"archived": True}, status=204)
    assert (api.titles(), api.titles("archived=true")) == ([], ["Contrat 2027"])
    api.upload(b"%PDF-3", path=f"/{doc}/versions", status=422)
    api("PUT", f"/{doc}", change, status=204)
    assert api.titles("search=SIGNE") == ["Contrat 2027"] and api.titles("search=%25") == []
    events = api.http.get(f"/api/v1/tenants/{company.tenant}/audit").json()["items"]
    assert [e["action"].removeprefix("document.") for e in events][:6] == ["restored", "archived", "downloaded", "downloaded", "uploaded", "uploaded"]


def test_files_are_filed_by_company_entity_and_module(admin_files, company):
    doc = admin_files.upload(module="FINANCE")["id"]
    key = execute("select storage_path from documents.document_versions where document_id = %s", doc)
    assert key == f"{company.tenant}/{company.entity}/FINANCE/{doc}/version-000001.pdf"


def test_refused_files(admin_files):
    for name, content in (("x.pdf", b"<html>"), ("x.html", b"<html>"), ("x.exe", b"MZ"), ("x.txt", b"a\x00b"), ("x.pdf", b""), ("pdf", PDF)):
        admin_files.upload(content, name, status=422)
    admin_files.upload(b"%PDF-" + b"0" * (25 * 1024 * 1024), status=413)
    admin_files.upload(b"%PDF-" + b"0" * (27 * 1024 * 1024), status=413)
    assert admin_files.titles() == []


def test_each_module_has_its_own_readers(files):
    admin = files("tenant_admin")
    docs = {m: admin.upload(title=m, module=m)["id"] for m in ("GED", "HR", "PAYROLL", "FINANCE")}
    for role, readable in (("employee", {"GED"}), ("hr_manager", {"HR", "PAYROLL"}), ("hr_user", {"HR"}), ("accountant", {"FINANCE", "PAYROLL"}), ("finance_manager", {"FINANCE"})):
        member = files(role)
        assert set(member.titles()) == readable, role
        for module, doc in docs.items():
            member("GET", f"/{doc}", status=200 if module in readable else 404)
            member("GET", f"/{doc}/content", status=200 if module in readable else 404)
    employee = files("employee")
    employee.upload(module="GED", status=403)
    employee.upload(path=f"/{docs['GED']}/versions", content=b"%PDF-x", status=403)
    employee.upload(path=f"/{docs['HR']}/versions", content=b"%PDF-x", status=404)
    employee("PUT", f"/{docs['GED']}", {"title": "x", "classification": "internal"}, status=403)
    files("hr_manager").upload(module="HR")
    files("hr_manager").upload(module="FINANCE", status=403)


def test_confidential_documents(files):
    admin = files("tenant_admin")
    doc = admin.upload(title="Secret", classification="confidential")["id"]
    employee, manager = files("employee"), files("manager")
    assert (employee.titles(), manager.titles()) == ([], ["Secret"])
    employee("GET", f"/{doc}/content", status=404)
    admin("PUT", f"/{doc}", {"title": "Public", "classification": "internal"}, status=204)
    assert employee.titles() == ["Public"]


def test_isolation_between_entities_and_companies(files, company, platform, sign_up):
    admin = files("tenant_admin")
    doc = admin.upload()["id"]
    lyon = admin.http.post(f"/api/v1/tenants/{company.tenant}/entities", json={"code": "LYON", "name": "Lyon"}).json()["id"]
    local = files("manager", lyon)
    assert local.titles() == [] and {m["entity_id"] for m in local("GET", "/modules")["items"]} == {lyon}
    local("GET", f"/{doc}/content", status=404)
    local.upload(title="Lyon")
    local.entity = company.entity
    local.upload(status=403)

    other = platform("POST", "/tenants", {"legal_name": "Autre", "slug": f"t-{uuid4().hex}", "package_code": "MEDIUM"})["id"]
    admin.entity = first_entity(other)
    admin.upload(status=404)
    stranger = Files(admin, other)
    stranger("GET", f"/{doc}/content", status=403)


def test_the_package_must_include_documents(files, company):
    admin = files("tenant_admin")
    doc = admin.upload()["id"]
    code = uuid4().hex
    execute("insert into licensing.packages (code, name, max_users) values (%s, 'x', 10)", code)
    execute("update licensing.subscriptions set package_id = (select id from licensing.packages where code = %s) where tenant_id = %s", code, company.tenant)
    admin.upload(status=403)
    assert admin("GET", f"/{doc}/content") == PDF  # still readable


def test_a_failed_upload_leaves_no_document(admin_files, monkeypatch):
    class Broken:
        def put(self, *_):
            raise OSError("disk full")
    monkeypatch.setattr(documents_router, "open_storage", lambda *_: Broken())
    assert "disk" not in admin_files.upload(status=502)["detail"]
    monkeypatch.undo()
    assert admin_files.titles() == []


def test_concurrent_versions_get_different_numbers(admin_files):
    doc = admin_files.upload()["id"]
    with ThreadPoolExecutor(4) as pool:
        versions = list(pool.map(lambda i: admin_files.upload(PDF + str(i).encode(), path=f"/{doc}/versions")["version"], range(4)))
    assert sorted(versions) == [2, 3, 4, 5]
    assert admin_files("GET", f"/{doc}")["current_version"] == 5


def test_integrity_check(files, tmp_path, provider):
    admin = files("tenant_admin")
    altered, missing, _ = (admin.upload(PDF + str(i).encode(), title=str(i))["id"] for i in range(3))
    files("manager")("POST", "/integrity-check", status=403)
    assert admin("POST", "/integrity-check", status=200) == {"checked": 3, "problems": [], "has_more": False}
    if provider == "file_share":
        next(tmp_path.glob(f"**/{altered}/*.pdf")).write_bytes(b"%PDF-changed")
        next(tmp_path.glob(f"**/{missing}/*.pdf")).unlink()
        problems = {p["document_id"]: p["problem"] for p in admin("POST", "/integrity-check", status=200)["problems"]}
        assert problems == {altered: "altered", missing: "missing"}
        for doc in problems:
            admin("GET", f"/{doc}/content", status=502)


def test_a_stored_version_is_immutable(admin_files):
    doc = admin_files.upload()["id"]
    for statement in ("update documents.document_versions set checksum_sha256 = repeat('0', 64) where document_id = %s",
                      "update documents.records set storage_path = 'x' where id = %s"):
        with pytest.raises(psycopg.errors.RaiseException), psycopg.connect(DATABASE) as db:
            db.execute(statement, [doc])
