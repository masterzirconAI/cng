"""Documents shared with colleagues and guests, comments and approvals."""
import io
import json
from datetime import date, timedelta
from urllib.request import ProxyHandler, build_opener

import pytest
from fastapi.testclient import TestClient
from PIL import Image

from app import platform_settings
from app.main import app

from .conftest import Api, execute, first_entity
from .test_notifications import MAILPIT, SMTP_PORT, titles

GUEST = "invite@example.fr"


def picture(color="white", kind="PNG"):
    out = io.BytesIO()
    Image.new("RGB", (400, 300), color).save(out, kind)
    return out.getvalue()


def pdf(pages=2):
    first, *others = [Image.new("RGB", (300, 400), "white") for _ in range(pages)]
    out = io.BytesIO()
    first.save(out, "PDF", save_all=True, append_images=others)
    return out.getvalue()


class Shared:
    """An administrator who owns a document, and two employees."""
    def __init__(self, staff, platform, tenant):
        self.admin, self.ana, self.bob = staff("tenant_admin"), staff("employee"), staff("employee")
        self.tenant, self.entity = tenant, first_entity(tenant)
        platform("PUT", f"/tenant-licences/{tenant}/document_collaboration", {"seats": 5}, 204)
        self.id = self.upload(pdf(), "contrat.pdf")
        self.path = f"/documents/{self.id}"
        self.emails = {a.user: execute("select email from auth.users where id = %s", a.user) for a in (self.admin, self.ana, self.bob)}

    def upload(self, content, name, classification="internal", api=None, path="", status=201):
        response = (api or self.admin).http.post(f"{self.admin.base}/documents{path}", files={"file": (name, content)},
                                                 data={} if path else {"entity_id": self.entity, "title": "Contrat cadre", "classification": classification})
        assert response.status_code == status, response.text
        return response.json().get("id")

    def license(self, *members):
        for m in members:
            self.admin("PUT", f"/licences/document_collaboration/{m.user}", {"assigned": True}, 204)

    def hide(self):
        """Employees read internal documents: only a confidential one shows what sharing opens."""
        self.admin("PUT", self.path, {"title": "Contrat cadre", "classification": "confidential"}, 204)

    def link(self, status=201, document=None, **kw):
        return self.admin("POST", f"/documents/{document or self.id}/guests", {"email": GUEST, "days": 7, "send_email": False} | kw, status)


@pytest.fixture
def shared(staff, platform, company):
    platform_settings.forget()
    return Shared(staff, platform, company.tenant)


@pytest.fixture
def guest():
    http = TestClient(app)

    def ask(action, link, status=200, **kw):
        body = {"token": link["token"]} | kw
        response = http.post(f"/api/v1/shared/{action}", json=body)
        assert response.status_code == status, response.text
        return response
    return ask


def test_a_colleague_receives_a_link_and_reads_only(shared):
    ana = shared.ana
    shared.hide()
    ana("GET", shared.path, status=404)
    shared.admin("PUT", f"{shared.path}/readers/{ana.user}", {"access": "read"}, 204)
    note = ana("GET", "/notifications")["items"][0]
    assert (note["title"], note["tab"], note["target_id"]) == ("Document partagé pour consultation : Contrat cadre", "documents", shared.id)
    found = ana("GET", shared.path)
    assert (found["can_edit"], found["can_manage"]) == (False, False)
    assert [d["id"] for d in ana("GET", "/documents")["items"]] == [shared.id]
    assert ana("GET", f"{shared.path}/content").startswith(b"%PDF")
    shared.upload(pdf(3), "b.pdf", api=ana, path=f"/{shared.id}/versions", status=403)
    shared.bob("GET", shared.path, status=404)
    ana("PUT", f"{shared.path}/readers/{shared.bob.user}", {"access": "read"}, 403)
    shared.admin("PUT", f"{shared.path}/readers/{ana.user}", {"access": "read"}, 204)
    assert len(titles(ana)) == 1  # nothing new, nothing to say
    shared.admin("PUT", f"{shared.path}/readers/{ana.user}", {"access": None}, 204)
    ana("GET", shared.path, status=404)


def test_a_colleague_who_can_edit_adds_a_version(shared):
    ana = shared.ana
    shared.admin("PUT", f"{shared.path}/readers/{ana.user}", {"access": "edit"}, 204)
    assert titles(ana) == ["Document partagé pour modification : Contrat cadre"]
    assert ana("GET", shared.path)["can_edit"] is True
    shared.upload(pdf(3), "b.pdf", api=ana, path=f"/{shared.id}/versions")
    assert titles(shared.admin) == ["Nouvelle version : Contrat cadre"]
    assert shared.admin("GET", "/notifications")["items"][0]["target_id"] == shared.id
    # The rest stays with those who manage the document.
    ana("PUT", shared.path, {"title": "Autre", "classification": "internal"}, 403)
    ana("POST", f"{shared.path}/guests", {"email": GUEST, "days": 1}, 403)
    assert ana("GET", f"{shared.path}/collaboration")["readers"] == []


def test_comments_need_a_licence(shared):
    ana = shared.ana
    shared.hide()
    shared.admin("PUT", f"{shared.path}/readers/{ana.user}", {"access": "read"}, 204)
    assert "licence" in str(ana("POST", f"{shared.path}/comments", {"body": "Bonjour"}, 422))
    shared.license(ana, shared.bob)
    comment = ana("POST", f"{shared.path}/comments", {"body": "Page 2 à revoir"})["id"]
    assert titles(shared.admin) == ["Nouveau commentaire : Contrat cadre"]
    seen = shared.admin("GET", f"{shared.path}/collaboration")["comments"]
    assert [(c["body"], c["author"], c["version"], c["own"]) for c in seen] == [("Page 2 à revoir", shared.emails[ana.user], 1, False)]
    shared.bob("POST", f"{shared.path}/comments", {"body": "?"}, 404)  # a licence does not open the document
    shared.admin("DELETE", f"{shared.path}/comments/{comment}", status=404)  # only its author
    ana("DELETE", f"{shared.path}/comments/{comment}", status=204)


def test_approval(shared):
    admin, ana, bob = shared.admin, shared.ana, shared.bob
    shared.hide()
    body = {"approver_ids": [ana.user], "message": "Avant signature", "due_on": str(date.today() + timedelta(days=3))}
    shared.license(admin)
    assert "licence" in str(admin("POST", f"{shared.path}/approvals", body, 422))
    shared.license(ana, bob)
    admin("POST", f"{shared.path}/approvals", body | {"approver_ids": [admin.user]}, 422)
    admin("POST", f"{shared.path}/approvals", body | {"due_on": "2020-01-01"}, 422)
    admin("POST", f"{shared.path}/approvals", body, 204)
    admin("POST", f"{shared.path}/approvals", body, 422)  # already asked
    note = ana("GET", "/notifications")["items"][0]
    assert (note["title"], note["target_id"]) == ("Document à valider : Contrat cadre", shared.id)
    approval = ana("GET", f"{shared.path}/collaboration")["approvals"][0]
    assert approval["can_decide"] and approval["status"] == "pending"
    decision = f"{shared.path}/approvals/{approval['id']}/decision"
    admin("POST", decision, {"approved": True}, 404)  # not the one who was asked
    ana("POST", f"{shared.path}/approvals", body | {"approver_ids": [bob.user]}, 422)  # bob cannot read it, ana cannot let him
    ana("POST", decision, {"approved": False}, 422)  # a refusal is explained
    ana("POST", decision, {"approved": False, "comment": "Prix faux"}, 204)
    ana("POST", decision, {"approved": True}, 422)
    assert titles(admin) == ["Document refusé : Contrat cadre"]


def test_an_approval_is_for_one_version(shared):
    shared.license(shared.admin, shared.ana)
    shared.admin("POST", f"{shared.path}/approvals", {"approver_ids": [shared.ana.user]}, 204)
    approval = shared.ana("GET", f"{shared.path}/collaboration")["approvals"][0]["id"]
    shared.upload(pdf(3), "b.pdf", path=f"/{shared.id}/versions")
    shared.ana("POST", f"{shared.path}/approvals/{approval}/decision", {"approved": True}, 422)
    shared.ana("POST", f"{shared.path}/approvals/{approval}/cancel", status=404)
    shared.admin("POST", f"{shared.path}/approvals/{approval}/cancel", status=204)


def test_a_guest_reads_one_version_without_an_account(shared, guest):
    link = shared.link()
    shared.upload(pdf(3), "b.pdf", path=f"/{shared.id}/versions")
    found = guest("open", link).json()
    assert (found["title"], found["guest"], found["pages"], found["can_download"]) == ("Contrat cadre", GUEST, 2, False)
    assert "storage" not in str(found) and "checksum" not in str(found)
    page = guest("page", link, page=2)
    assert page.headers["content-type"] == "image/jpeg" and Image.open(io.BytesIO(page.content)).width > 500
    guest("page", link, 404, page=3)
    guest("download", link, 403)
    guest("open", {"token": "x" * 43}, 404)
    row = shared.admin("GET", f"{shared.path}/collaboration")["guests"][0]
    assert (row["email"], row["openings"], row["status"], "token" in str(row)) == (GUEST, 1, "active", False)
    assert execute("select count(*) from documents.guest_links where token_hash = %s", link["token"]) == 0
    shared.admin("DELETE", f"{shared.path}/guests/{link['id']}", status=204)
    guest("page", link, 404, page=1)


def test_a_code_protects_the_link(shared, guest):
    link = shared.link(with_code=True)
    guest("open", link, 401)
    for _ in range(4):
        guest("open", link, 401, code="nope")
    assert guest("open", link, code=link["code"]).status_code == 200  # the count starts again
    for _ in range(4):
        guest("page", link, 401, code="nope", page=1)
    guest("page", link, 404, code="nope", page=1)
    guest("open", link, 404, code=link["code"])
    assert shared.admin("GET", f"{shared.path}/collaboration")["guests"][0]["status"] == "locked"


def test_the_company_decides_what_guests_can_do(shared, guest):
    text, secret = shared.upload(b"a;b", "a.csv"), shared.upload(picture(), "a.png", "confidential")
    shared.link(422, text)  # cannot be shown on screen
    link = shared.link(document=text, can_download=True)
    assert guest("open", link).json()["pages"] == 0 and guest("download", link).content == b"a;b"
    shared.link(422, secret)
    shared.link(422, days=31)
    shared.admin("PUT", "/settings/sharing.confidential", {"value": True}, 204)
    photo = shared.link(document=secret)
    assert guest("page", photo, page=1).status_code == 200
    shared.admin("PUT", "/settings/sharing.code", {"value": True}, 204)
    shared.link(422)
    shared.admin("PUT", "/settings/sharing.download", {"value": False}, 204)
    guest("download", link, 403)
    shared.admin("PUT", "/settings/sharing.guests", {"value": False}, 204)
    guest("open", link, 404)
    shared.link(422, with_code=True)


def test_an_expired_or_archived_document_is_closed(shared, guest):
    link = shared.link()
    shared.admin("PUT", shared.path, {"title": "Contrat cadre", "classification": "internal", "archived": True}, 204)
    guest("open", link, 404)
    shared.admin("PUT", shared.path, {"title": "Contrat cadre", "classification": "internal", "archived": False}, 204)
    guest("open", link)
    execute("update documents.guest_links set expires_at = now() where id = %s", link["id"])
    guest("open", link, 404)


def test_the_guest_receives_the_link_by_email(shared, monkeypatch):
    if not (MAILPIT and SMTP_PORT):
        pytest.skip("TEST_MAILPIT_URL and TEST_SMTP_PORT are not set")
    monkeypatch.setattr(platform_settings, "load", lambda sb: {"mail.enabled": True, "mail.host": "127.0.0.1", "mail.port": int(SMTP_PORT), "mail.security": "none", "mail.user": "", "mail.from": "cng@example.fr"})
    address = f"{shared.ana.user}@example.fr"
    link = shared.link(email=address, with_code=True, send_email=True)
    opener = build_opener(ProxyHandler({}))
    found = json.load(opener.open(f"{MAILPIT}/api/v1/search?query=to:{address}"))["messages"]
    text = json.load(opener.open(f"{MAILPIT}/api/v1/message/{found[0]['ID']}"))["Text"]
    assert link["emailed"] and f"/shared#{link['token']}" in text and link["code"] not in text


def test_another_company_sees_nothing(shared, sign_up, platform):
    stranger = Api(sign_up()[1])
    stranger.base = shared.admin.base
    stranger("GET", f"{shared.path}/collaboration", status=403)
