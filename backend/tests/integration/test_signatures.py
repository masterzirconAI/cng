"""Electronic signature: links, codes, evidence and sealed file."""
import hashlib
import io
import re

import pytest
from fastapi.testclient import TestClient
from pypdf import PdfReader

from app import mail
from app.config import Settings
from app.main import app
from app.modules.documents import signing
from app.modules.documents.evidence import signed_file

from .conftest import execute
from .test_invoice_mails import mails_on  # noqa: F401
from .test_notifications import titles
from .test_sharing import pdf, picture, shared  # noqa: F401

LEA, MAX = {"name": "Léa Martin", "email": "lea@example.fr"}, {"name": "Max Petit", "email": "max@example.fr"}


class Room:
    """The mailbox of every signer, the worker, and what a signer does on their page."""
    def __init__(self, shared, sb, monkeypatch):
        self.shared, self.admin, self.sb, self.box = shared, shared.admin, sb, []
        self.path, self.http = f"{shared.path}/signatures", TestClient(app, client=("203.0.113.9", 1))
        monkeypatch.setattr(mail, "send", lambda settings, to, subject, text, **kw: self.box.append((to, subject, text)))
        execute("delete from documents.signature_requests where true")

    def ask(self, *signers, status=201, **kw):
        return self.admin("POST", self.path, {"signers": list(signers)} | kw, status)

    def work(self):
        while signing.send_next_link(self.sb, {}) or signing.seal_next(self.sb):
            pass

    def token(self, person):
        return next(re.search(r"/sign#(\S+)", text)[1] for to, _, text in reversed(self.box) if to == person["email"] and "/sign#" in text)

    def do(self, action, person, status=200, **kw):
        response = self.http.post(f"/api/v1/signing/{action}", json={"token": self.token(person)} | kw)
        assert response.status_code == status, response.text
        return response

    def code(self, person):
        self.do("code", person, 204)
        return next(re.search(r"\d{6}", subject)[0] for to, subject, _ in reversed(self.box) if to == person["email"] and "code" in subject)

    def sign(self, person, status=204, **kw):
        return self.do("sign", person, status, **{"code": self.code(person), "name": person["name"], "consent": True} | kw)

    def last(self):
        return self.admin("GET", self.path)["items"][0]


@pytest.fixture
def room(shared, admin, mails_on, monkeypatch):  # noqa: F811
    return Room(shared, admin, monkeypatch)


def test_everyone_signs_and_the_file_carries_the_evidence(room):
    original = room.admin("GET", f"{room.shared.path}/content")
    room.ask(LEA, MAX, message="Merci de relire la page 2")
    room.work()
    assert sorted(to for to, *_ in room.box) == ["lea@example.fr", "max@example.fr"] and "Merci de relire" in room.box[0][2]
    seen = room.do("open", LEA).json()
    assert (seen["status"], seen["pages"], seen["title"], seen["name"]) == ("ready", 2, "Contrat cadre", "Léa Martin")
    assert "storage_key" not in seen and room.do("page", LEA, page=2).content[:2] == b"\xff\xd8" and room.do("download", LEA).content == original
    # What is being signed does not move.
    room.shared.upload(pdf(3), "b.pdf", path=f"/{room.shared.id}/versions", status=422)
    room.sign(LEA)
    room.do("sign", LEA, 409, code="123456", name="Léa Martin", consent=True)
    assert room.do("open", LEA).json()["status"] == "signed" and room.last()["status"] == "open"
    room.sign(MAX)
    room.work()
    done = room.last()
    assert (done["status"], done["version"], done["signed_version"], [s["status"] for s in done["signers"]]) == ("completed", 1, 2, ["signed", "signed"])
    assert titles(room.admin)[0] == "Document signé par tous : Contrat cadre"
    signed = room.admin("GET", f"{room.shared.path}/content")
    pages = PdfReader(io.BytesIO(signed)).pages
    proof = " ".join(p.extract_text() for p in pages[2:]).replace("\n", " ")
    for text in ("Léa Martin", "max@example.fr", "203.0.113.9", hashlib.sha256(original).hexdigest(), "Signature électronique simple"):
        assert text in proof, text
    assert room.do("download", MAX).content == signed and room.do("open", MAX).json()["status"] == "completed"
    assert room.admin("GET", f"{room.shared.path}/content?version=1") == original
    assert "déjà signée" in str(room.ask(LEA, status=422))


def test_one_after_the_other(room):
    room.ask(LEA, MAX, ordered=True)
    room.work()
    assert [to for to, *_ in room.box] == ["lea@example.fr"]
    room.sign(LEA)
    room.work()
    assert room.box[-1][0] == "max@example.fr" and room.do("open", MAX).json()["status"] == "ready"


def test_codes(room):
    room.ask(LEA)
    room.work()
    room.do("sign", LEA, 401, code="000000", name="Léa", consent=True)  # none was asked
    code = room.code(LEA)
    room.do("code", LEA, 429)
    wrong = f"{(int(code) + 1) % 10**6:06d}"
    room.do("sign", LEA, 422, code=code, name="Léa", consent=False)
    for _ in range(5):
        room.do("sign", LEA, 401, code=wrong, name="Léa", consent=True)
    assert "nouveau" in room.do("sign", LEA, 401, code=code, name="Léa", consent=True).text
    execute("update documents.signature_signers set code_sent_at = now() - interval '2 minutes' where true")
    late = room.code(LEA)
    execute("update documents.signature_signers set code_sent_at = now() - interval '11 minutes' where true")
    room.do("sign", LEA, 401, code=late, name="Léa", consent=True)
    execute("update documents.signature_signers set codes_sent = 10 where true")
    assert "demain" in room.do("code", LEA, 429).text


def test_refusal_cancellation_and_expiry(room):
    room.ask(LEA, MAX)
    room.work()
    room.do("decline", LEA, 204, reason="Le montant est faux")
    assert room.last()["signers"][0]["decline_reason"] == "Le montant est faux" and "refuse de signer" in titles(room.admin)[0]
    assert "refusée" in room.do("open", MAX, 410).text
    second = room.ask(LEA)["id"]
    room.ask(MAX, status=422)  # one at a time
    room.work()
    room.admin("POST", f"{room.path}/{second}/cancel", status=204)
    room.do("code", LEA, 410)
    room.shared.upload(pdf(3), "b.pdf", path=f"/{room.shared.id}/versions")
    room.ask(LEA)
    room.work()
    execute("update documents.signature_requests set expires_at = now() where status = 'open'")
    room.do("open", LEA, 410)
    room.sb.schema("documents").rpc("run_signatures", {}).execute()
    assert room.last()["status"] == "expired" and titles(room.admin)[0] == "Signature expirée : Contrat cadre"


def test_reminders(room):
    request = room.ask(LEA)["id"]
    signer = room.last()["signers"][0]["id"]
    remind = f"{room.path}/{request}/signers/{signer}/reminder"
    room.admin("POST", remind, status=422)  # the first message is still waiting
    room.work()
    first = room.token(LEA)
    room.admin("POST", remind, status=422)  # too soon
    execute("update documents.signature_signers set last_mail_at = now() - interval '8 days' where true")
    room.sb.schema("documents").rpc("run_signatures", {}).execute()
    room.work()
    assert [s.startswith("Rappel") for _, s, _ in room.box] == [False, True]
    assert room.token(LEA) != first and room.http.post("/api/v1/signing/open", json={"token": first}).status_code == 200


def test_who_can_ask_and_for_what(room):
    ana, shared = room.shared.ana, room.shared
    ana("POST", room.path, {"signers": [LEA]}, 403)
    assert ana("GET", room.path)["can_manage"] is False
    room.ask(LEA, LEA | {"email": "LEA@example.fr"}, status=422)
    room.ask(LEA | {"name": "Léa\r\nBcc: x"}, status=422)
    image = shared.upload(picture(), "photo.png")
    room.admin("POST", f"/documents/{image}/signatures", {"signers": [LEA]}, 422)
    room.admin("PUT", "/settings/signature.enabled", {"value": False}, 204)
    room.ask(LEA, status=422)
    assert room.http.post("/api/v1/signing/open", json={"token": "x" * 43}).status_code == 404


def test_a_failed_message_is_reported(room, monkeypatch):
    def broken(*a, **kw):
        raise OSError("down")
    room.ask(LEA)
    monkeypatch.setattr(mail, "send", broken)
    for _ in range(5):
        execute("update documents.signature_signers set mail_next_at = now() where true")
        room.work()
    assert room.last()["signers"][0]["mail"] == "failed" and "non reçu" in titles(room.admin)[0]


def test_the_seal(tmp_path):
    """With a certificate, a reader reports any change made after the last signature."""
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import rsa
    from datetime import datetime, timedelta, timezone
    from pyhanko.pdf_utils.reader import PdfFileReader
    from pyhanko.sign.validation import validate_pdf_signature
    from pyhanko_certvalidator import ValidationContext
    key, name = rsa.generate_private_key(65537, 2048), x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME, "CNG essai")])
    now = datetime.now(timezone.utc)
    usage = x509.KeyUsage(True, True, False, False, False, False, False, False, False)
    cert = x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key()).serial_number(1).not_valid_before(now - timedelta(1)).not_valid_after(now + timedelta(9)).add_extension(usage, True).sign(key, hashes.SHA256())
    path = tmp_path / "seal.p12"
    path.write_bytes(serialization.pkcs12.serialize_key_and_certificates(b"cng", key, cert, None, serialization.BestAvailableEncryption(b"secret")))
    signer = {"name": "Léa <b>", "email": "lea@example.fr", "typed_name": "Léa", "ip": "", "user_agent": "", "consent": "Oui"} | dict.fromkeys(("invited_at", "opened_at", "code_sent_at", "signed_at"), "2026-12-31T10:00:00+00:00")
    job = {"title": "T", "company": "C", "file_name": "t.pdf", "version": 1, "checksum": "0" * 64, "document_id": "d", "request_id": "r", "requested_by": "a@example.fr", "created_at": "2026-12-31T10:00:00+00:00", "signers": [signer]}
    sealed = signed_file(pdf(), job, Settings(seal_certificate=str(path), seal_password="secret"))
    embedded = PdfFileReader(io.BytesIO(sealed)).embedded_signatures[0]
    from asn1crypto.x509 import Certificate
    root = Certificate.load(cert.public_bytes(serialization.Encoding.DER))
    status = validate_pdf_signature(embedded, ValidationContext(trust_roots=[root]))
    assert status.intact and status.valid and status.trusted
