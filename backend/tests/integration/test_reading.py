"""Automatic reading of stored documents, with the real worker step."""
import io
import shutil

import pytest

from app import worker

from ..test_reading import FIELDS, LINES, pdf, scan
from .conftest import execute
from .test_purchasing import shop  # noqa: F401

pytestmark = pytest.mark.skipif(not shutil.which("tesseract"), reason="Tesseract is not installed")


@pytest.fixture
def drawer(company, staff, admin):
    execute("delete from documents.ocr_jobs")  # the jobs of other tests

    class Drawer:
        tenant, entity, owner, reader = company.tenant, company.entity, staff("tenant_admin"), staff("employee")

        @staticmethod
        def add(content, name="facture.pdf", id=None, **form):
            path = "/documents" + (f"/{id}/versions" if id else "")
            response = Drawer.owner.http.post(Drawer.owner.base + path, files={"file": (name, content)}, data={} if id else {"entity_id": company.entity, **form})
            assert response.status_code == 201, response.text
            return response.json()["id"]

        @staticmethod
        def work():
            count = 0
            while worker.read_next(admin):
                count += 1
            return count

        @staticmethod
        def reading(id, api=None):
            return (api or Drawer.owner)("GET", f"/documents/{id}/reading")
    return Drawer


def found(api, search="", **kw):
    query = "&".join(f"{k}={v}" for k, v in {"search": search, **kw}.items())
    return [d["id"] for d in api("GET", f"/documents?{query}")["items"]]


def test_a_document_is_read_then_found_by_its_text(drawer):
    id = drawer.add(pdf(LINES), title="Achat")
    assert drawer.reading(id)["status"] == "queued" and found(drawer.owner, "chêne") == []
    assert drawer.work() == 1
    reading = drawer.reading(id)
    assert (reading["status"], reading["document_type"], reading["confidence"], reading["review_status"]) == ("done", "invoice", 1, "none")
    assert {f["key"]: f["value"] for f in reading["fields"]} == FIELDS
    assert found(drawer.owner, "chêne") == [id] == found(drawer.reader, "Planche")
    # A new version replaces the text; a confidential one stays hidden, its text too.
    drawer.add(pdf(["Contrat de maintenance annuelle"]), id=id)
    assert found(drawer.owner, "chêne") == []
    assert drawer.work() == 1 and drawer.reading(id)["document_type"] == "contract"
    drawer.owner("PUT", f"/documents/{id}", {"title": "Achat", "classification": "confidential"}, status=204)
    assert found(drawer.reader, "maintenance") == [] and found(drawer.owner, "maintenance") == [id]
    drawer.reader("GET", f"/documents/{id}/reading", status=404)


def test_review(drawer):
    out = io.BytesIO()
    scan([line for line in LINES if "HT" not in line]).save(out, "PNG")
    id = drawer.add(out.getvalue(), "scan.png")
    drawer.owner("POST", f"/documents/{id}/reading/review", {"validated": True}, status=422)
    drawer.work()
    assert drawer.reading(id)["review_status"] == "to_review" and found(drawer.owner, to_review="true") == [id]
    fields = {f["key"]: f["value"] for f in drawer.reading(id)["fields"]}
    drawer.reader("POST", f"/documents/{id}/reading/review", {"validated": True, "fields": fields}, status=403)
    drawer.owner("POST", f"/documents/{id}/reading/review", {"validated": True, "fields": fields | {"total_ht": "1184.00", "number": "SL-205", "note": ""}}, status=204)
    reading = drawer.reading(id)
    assert reading["review_status"] == "validated" and found(drawer.owner, to_review="true") == []
    assert {f["key"]: (f["value"], f["read_value"]) for f in reading["fields"] if f["corrected"]} == {"total_ht": ("1184.00", None), "number": ("SL-205", "SL-2026-204")}
    assert execute("select metadata -> 'corrected' from audit.events where resource_id = %s and action = 'reading.validated'", id) == ["number", "total_ht"]
    drawer.owner("POST", f"/documents/{id}/reading/restart", status=202)
    drawer.owner("POST", f"/documents/{id}/reading/restart", status=422)
    assert drawer.work() == 1 and drawer.reading(id)["review_status"] == "to_review"
    drawer.owner("POST", f"/documents/{id}/reading/review", {"validated": False}, status=204)
    assert drawer.reading(id)["review_status"] == "rejected"


def test_failures(drawer, monkeypatch, admin):
    broken = drawer.add(b"%PDF-1.7 x")
    assert drawer.work() == 1  # damaged: no second attempt
    assert drawer.reading(broken)["status"] == "failed" and "endommagé" in drawer.reading(broken)["error"]

    id = drawer.add(pdf(LINES))
    with monkeypatch.context() as patch:
        patch.setattr(worker, "read", lambda *_: 1 / 0)
        for attempt in range(3):
            assert drawer.work() == 1
            assert drawer.reading(id)["status"] == ("failed" if attempt == 2 else "queued")
            execute("update documents.ocr_jobs set run_after = now() where status = 'queued'")
    drawer.owner("POST", f"/documents/{id}/reading/restart", status=202)
    # The answer of a worker that was replaced is ignored.
    db = admin.schema("documents")
    first = db.rpc("claim_reading", {}).execute().data
    assert db.rpc("claim_reading", {}).execute().data is None
    execute("update documents.ocr_jobs set started_at = now() - interval '1 hour' where status = 'running'")
    second = db.rpc("claim_reading", {}).execute().data
    assert (first["id"], second["attempt"]) == (second["id"], 2)
    answer = {"p_id": first["id"], "p_engine": "text", "p_pages": 1, "p_confidence": 1, "p_document_type": "other", "p_text": "x", "p_fields": {}}
    db.rpc("finish_reading", answer | {"p_attempt": 1}).execute()
    assert drawer.reading(id)["status"] == "running"
    db.rpc("finish_reading", answer | {"p_attempt": 2}).execute()
    assert drawer.reading(id)["text"] == "x"


def test_operators_set_and_watch(drawer, platform):
    assert drawer.owner.http.get("/api/v1/document-reading").status_code == 403
    monitor = platform("GET", "/document-reading")
    assert monitor["queued"] == 0
    try:
        platform("PUT", "/document-reading", monitor["settings"] | {"is_enabled": False}, status=204)
        id = drawer.add(pdf(LINES))
        assert drawer.reading(id) is None and drawer.work() == 0
        platform("PUT", "/document-reading", monitor["settings"] | {"languages": "fra; rm"}, status=422)
    finally:
        platform("PUT", "/document-reading", monitor["settings"], status=204)
    drawer.owner("POST", f"/documents/{id}/reading/restart", status=202)
    drawer.work()
    monitor = platform("GET", "/document-reading")
    assert (monitor["done"], monitor["worker_active"], monitor["average_confidence"]) == (1, True, 1)


def test_supplier_invoice_filled_from_its_file(shop):  # noqa: F811
    def send(api, content, name="f.pdf"):
        return api.http.post(f"{api.base}/supplier-invoices/read", files={"file": (name, content)})
    known = shop.buyer("POST", "/suppliers", {"code": "lac", "name": "Scierie du Lac", "siren": "732829320"})["id"]
    found = send(shop.buyer, pdf(LINES)).json()
    assert found["supplier_id"] == known and {k: f["value"] for k, f in found["fields"].items()} == FIELDS
    assert send(shop.buyer, pdf(["Bonjour, ceci est une lettre sans facture"])).json()["supplier_id"] is None
    assert send(shop.buyer, b"%PDF-1.7 x").status_code == 422 and send(shop.manager, pdf(LINES)).status_code == 403
    assert shop.buyer("GET", "/supplier-invoices")["items"] == []
