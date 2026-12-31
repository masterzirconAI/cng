"""Taking all the data of a company away."""
import io
import json
import zipfile

from app import limits
from app.modules.exports import router as exports

from .conftest import Api, execute


def unzip(response):
    assert response.status_code == 200, response.text
    archive = zipfile.ZipFile(io.BytesIO(response.content))
    assert archive.testzip() is None
    return archive


def upload(admin, entity, name, content):
    response = admin.http.post(f"{admin.base}/documents", files={"file": (name, content)}, data={"entity_id": entity, "title": name})
    assert response.status_code == 201, response.text
    return response.json()["id"]


def test_the_whole_company_and_nothing_else(company, api, customer, staff, platform, monkeypatch):
    monkeypatch.setattr(exports, "ROWS", 2)
    invoice = api.issued(customer)
    api("POST", "/customers", {"name": "Deuxième", "address": "x", "postal_code": "69006", "city": "Lyon"})
    api("POST", "/customers", {"name": "Troisième", "address": "x", "postal_code": "69006", "city": "Lyon"})
    admin = staff("tenant_admin")
    archive = unzip(admin.http.post(f"{admin.base}/export"))
    manifest = json.loads(archive.read("manifeste.json"))

    def rows(table):
        found = [json.loads(line) for line in archive.read(f"donnees/{table}.jsonl").decode().splitlines()]
        assert len(found) == manifest["tables"][table]["rows"]
        return found
    assert sorted(c["name"] for c in rows("billing.customers")) == ["Client & Fils <SARL>", "Deuxième", "Troisième"]  # read two by two
    assert [d["id"] for d in rows("billing.documents")] == [invoice] and len(rows("billing.document_lines")) == 2
    assert [t["id"] for t in rows("platform.tenants")] == [company.tenant] and all("@" in p["email"] for p in rows("iam.people"))
    for table in manifest["tables"]:
        assert all(str(r.get("tenant_id", company.tenant)) == str(company.tenant) for r in rows(table)), table
        assert not any(k.endswith("_hash") for r in rows(table) for k in r), table
    assert not any(t.startswith("ai.") or t == "core.notifications" for t in manifest["tables"])
    assert execute("select count(*) from audit.events where tenant_id = %s and action = 'company.exported'", company.tenant) == 1


def test_files_come_by_parts(company, staff, monkeypatch):
    limits._counts.clear()
    admin = staff("tenant_admin")
    documents = {upload(admin, company.entity, f"note {n}.txt", f"Texte {n}".encode()): f"Texte {n}".encode() for n in range(5)}
    monkeypatch.setattr(exports, "FILES", 2)
    found, after, parts = {}, None, 0
    while parts == 0 or after:
        response = admin.http.get(f"{admin.base}/export/files", params={"after": after} if after else {})
        archive = unzip(response)
        found |= {name.split("/")[1]: archive.read(name) for name in archive.namelist()}
        after, parts = response.headers.get("X-Next"), parts + 1
    assert found == documents and parts == 3
    monkeypatch.setattr(exports, "PART", 1)  # a file larger than a part still leaves alone
    assert len(unzip(admin.http.get(f"{admin.base}/export/files")).namelist()) == 1


def test_an_export_takes_every_right(company, staff):
    limits._counts.clear()
    staff("hr_manager")("POST", "/export", status=403)
    admin = staff("tenant_admin")
    # Administration alone does not give the salaries.
    role = admin("POST", "/roles", {"name": "Gestion seule", "permissions": ["tenant.manage", "users.read"]})["id"]
    code = execute("select code from iam.roles where id = %s", role)
    partial = staff(code)
    partial("POST", "/export", status=403)
    partial("GET", "/export/files", status=403)


def test_the_legal_notice_is_public(platform):
    from app import platform_settings
    platform("PUT", "/settings/legal.publisher", {"value": "Exemple SAS"}, 204)
    platform_settings.forget()
    found = Api("none").http.get("/api/v1/legal", headers={"Authorization": ""}).json()
    assert found["publisher"] == "Exemple SAS" and set(found) == {"publisher", "address", "registration", "director", "contact", "privacy_contact", "host"}
    platform("PUT", "/settings/legal.publisher", {"value": None}, 204)
