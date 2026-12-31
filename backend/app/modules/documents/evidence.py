"""The signed file: the original pages, then a page that says who signed, when and how."""
import io
from datetime import datetime
from pathlib import Path
from xml.sax.saxutils import escape
from zoneinfo import ZoneInfo

from fastapi import HTTPException
from pypdf import PdfReader, PdfWriter
from pypdf.errors import PdfReadError
from reportlab.lib.pagesizes import A4
from reportlab.lib.units import mm
from reportlab.platypus import KeepTogether, Paragraph, SimpleDocTemplate, Spacer

from ...config import Settings
from ..billing.pdf import BODY, SMALL, TITLE

CONSENT = "J'ai lu le document et j'accepte de le signer électroniquement. Mon nom, mon adresse e-mail, l'heure et mon adresse IP sont gardés comme preuve."


def check_signable(content: bytes) -> None:
    """Pages cannot be added to a protected file, nor to one that already carries a digital signature: it would no longer be valid."""
    try:
        reader = PdfReader(io.BytesIO(content))
        if reader.is_encrypted:
            raise HTTPException(422, "Ce PDF est protégé par un mot de passe : il ne peut pas être signé ici.")
        if any(field.get("/FT") == "/Sig" and field.get("/V") for field in (reader.get_fields() or {}).values()):
            raise HTTPException(422, "Ce PDF porte déjà une signature numérique, qui serait perdue.")
        if not len(reader.pages):
            raise PdfReadError("No page")
    except HTTPException:
        raise
    except Exception as exc:  # whatever is wrong with the file
        raise HTTPException(422, "Ce PDF ne peut pas être lu : il ne peut pas être signé ici.") from exc


def moment(value: str | None) -> str:
    return datetime.fromisoformat(value).astimezone(ZoneInfo("Europe/Paris")).strftime("%d/%m/%Y à %H:%M:%S (heure de Paris, UTC%z)") if value else "non enregistré"


def evidence_pages(job: dict, sealed: bool) -> bytes:
    def line(label, value):
        return Paragraph(f"<b>{escape(label)}</b> : {escape(str(value))}", BODY)
    story = [
        Paragraph("Dossier de preuve", TITLE), Spacer(1, 4 * mm),
        line("Document", job["title"]), line("Société", job["company"]), line("Fichier", f"{job['file_name']}, version {job['version']}"),
        line("Empreinte SHA-256 du fichier signé par chacun", job["checksum"]), line("Identifiant du document", job["document_id"]), line("Identifiant de la demande", job["request_id"]),
        line("Demandé par", f"{job['requested_by']}, le {moment(job['created_at'])}"), Spacer(1, 5 * mm),
    ]
    for n, s in enumerate(job["signers"], 1):
        story.append(KeepTogether([
            Paragraph(f"<b>Signataire {n} : {escape(s['name'])}</b>", BODY), line("Adresse e-mail", s["email"]), line("Nom écrit pour signer", s["typed_name"]),
            line("Lien personnel envoyé", moment(s["invited_at"])), line("Document ouvert", moment(s["opened_at"])), line("Code envoyé à cette adresse", moment(s["code_sent_at"])),
            line("Code exact et signature", moment(s["signed_at"])), line("Adresse IP", s["ip"]), line("Navigateur", s["user_agent"] or "non communiqué"),
            line("Accord donné", s["consent"]), Spacer(1, 5 * mm)]))
    story.append(Paragraph(
        "Signature électronique simple au sens du règlement (UE) n° 910/2014 (eIDAS). L'identité est vérifiée par l'accès à l'adresse e-mail, sans contrôle d'une pièce d'identité. "
        + ("Ce fichier est scellé par un certificat : un lecteur PDF signale toute modification. " if sealed else "Ce fichier n'est pas scellé par un certificat : son intégrité se vérifie avec l'empreinte gardée dans CNG. ")
        + "Le fichier d'origine est conservé dans CNG, avec la même empreinte.", SMALL))
    out = io.BytesIO()
    SimpleDocTemplate(out, pagesize=A4, leftMargin=18 * mm, rightMargin=18 * mm, topMargin=18 * mm, bottomMargin=18 * mm, title="Dossier de preuve").build(story)
    return out.getvalue()


def seal(content: bytes, settings: Settings) -> bytes:
    """A digital seal (PAdES) with the certificate of the server."""
    from pyhanko.pdf_utils.incremental_writer import IncrementalPdfFileWriter
    from pyhanko.sign import signers
    from pyhanko.sign.fields import SigSeedSubFilter
    signer = signers.SimpleSigner.load_pkcs12(settings.seal_certificate, passphrase=settings.seal_password.get_secret_value().encode() or None)
    if signer is None:
        raise ValueError("The seal certificate cannot be opened")
    out = signers.sign_pdf(IncrementalPdfFileWriter(io.BytesIO(content)), signers.PdfSignatureMetadata(field_name="Sceau", subfilter=SigSeedSubFilter.PADES), signer=signer)
    return out.getvalue()


def signed_file(content: bytes, job: dict, settings: Settings) -> bytes:
    writer = PdfWriter(clone_from=io.BytesIO(content))
    for page in PdfReader(io.BytesIO(evidence_pages(job, bool(settings.seal_certificate)))).pages:
        writer.add_page(page)
    out = io.BytesIO()
    writer.write(out)
    return seal(out.getvalue(), settings) if settings.seal_certificate else out.getvalue()


def signed_name(name: str) -> str:
    return Path(name).stem[:180] + " (signé).pdf"
