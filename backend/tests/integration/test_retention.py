"""How long documents are kept, and their permanent deletion."""
import pytest

from app import worker

from .conftest import execute
from .test_notifications import titles
from .test_sharing import pdf, picture, shared  # noqa: F401


@pytest.fixture
def archive(shared, admin):  # noqa: F811
    while worker.delete_next(admin):
        pass
    shared.sb = admin
    return shared


def rules(shared, **years):  # noqa: F811
    shared.admin("PUT", "/documents/retention", [{"module": m, "years": y} for m, y in years.items()], 204)


def destroy(shared, status=204, api=None, ids=None):  # noqa: F811
    return (api or shared.admin)("POST", "/documents/destroy", {"ids": ids or [shared.id]}, status)


def older(document, years):
    execute("alter table documents.document_versions disable trigger user")
    execute("update documents.document_versions set created_at = now() - make_interval(years => %s) where document_id = %s", years, document)
    execute("alter table documents.document_versions enable trigger user")


def test_a_document_past_its_date_is_proposed_then_deleted_by_a_person(archive):
    admin, sb = archive.admin, archive.sb
    assert "Archivez" in str(destroy(archive, 422))
    rules(archive, GED=10, FINANCE=10)
    assert "gardé jusqu" in str(destroy(archive, 422)) and admin("GET", "/documents/retention")["due"] == []
    older(archive.id, 11)
    assert [d["id"] for d in admin("GET", "/documents/retention")["due"]] == [archive.id]
    sb.schema("documents").rpc("run_retention", {}).execute()
    sb.schema("documents").rpc("run_retention", {}).execute()
    assert titles(admin) == ["Documents arrivés en fin de conservation"]
    assert admin("GET", archive.path)["title"] == "Contrat cadre"  # nothing goes by itself
    destroy(archive)
    admin("GET", archive.path, status=404)
    admin("GET", f"{archive.path}/content", status=404)
    key, checksum = execute("select storage_path || ' ' || checksum_sha256 from documents.document_versions where document_id = %s", archive.id).split()
    while worker.delete_next(sb):
        pass
    assert execute("select status from documents.document_versions where document_id = %s", archive.id) == "deleted" and len(checksum) == 64
    with pytest.raises(Exception):
        sb.storage.from_("cng-documents").download(key)
    assert admin("POST", "/documents/integrity-check", status=200)["problems"] == []
    assert execute("select metadata ->> 'name' from audit.events where action = 'document.destroyed' and resource_id = %s", archive.id) == "Contrat cadre"


def test_an_exception_for_one_document(archive):
    admin = archive.admin
    rules(archive, GED=1)
    older(archive.id, 2)
    keep = f"{archive.path}/retention"
    admin("PUT", keep, {"keep_until": "2090-01-01"}, 204)
    assert "2090" in str(destroy(archive, 422))
    admin("PUT", keep, {"keep_until": "2020-01-01", "hold_reason": "Litige en cours"}, 204)
    assert "Litige" in str(destroy(archive, 422))
    found = admin("GET", archive.path)
    assert (found["due_on"], found["hold_reason"], found["can_destroy"]) == ("2020-01-01", "Litige en cours", True)
    admin("PUT", keep, {"keep_until": None}, 204)
    destroy(archive)


def test_all_or_nothing_and_by_the_right_person(archive):
    admin, ana = archive.admin, archive.ana
    image = archive.upload(picture(), "photo.png")
    admin("PUT", f"/documents/{image}", {"title": "Photo", "classification": "internal", "archived": True}, 204)
    destroy(archive, 422, ids=[image, archive.id])
    admin("GET", f"/documents/{image}")
    destroy(archive, 403, api=ana, ids=[image])
    ana("GET", "/documents/retention", status=403)
    ana("PUT", f"/documents/{image}/retention", {"keep_until": None}, 403)
    destroy(archive, ids=[image])
    admin("PUT", "/documents/retention", [{"module": "GED", "years": 1}] * 2, 422)
