from datetime import datetime
from typing import Annotated, Literal
from uuid import UUID
from zoneinfo import ZoneInfo

from fastapi import APIRouter, Depends, HTTPException, Query, Response

from ...auth import Supabase, UserDb
from ...tenants import Access, require
from ...tenants import call as call_database
from .einvoice import build_xml, embed, obstacle
from .pdf import render_document
from .schemas import (
    CompanyProfile, Customer, DocumentCreate, DocumentUpdate, Hold, Mailing, MailTemplate, Payment, Product, QuoteAnswer, TemplateCode,
)

router = APIRouter(prefix="/api/v1/tenants/{tenant_id}/billing", tags=["billing"])


# Reads use the caller's own rights (RLS) and stay open without the finance feature: invoices must remain available.
# Writes use the service role, after these checks.
# Rights on the entity of a document are checked by RLS (reads) and by the database functions (writes).
Writer = Annotated[Access, Depends(require("finance.manage", feature="finance"))]
Reader = Depends(require("finance.read"))


def call(sb, function: str, tenant_id: UUID, access: Access, **params):
    return call_database(sb, "billing", function, tenant_id, access.user, **params)


# Company profile, customers and products

@router.get("/profile", dependencies=[Reader])
def get_profile(tenant_id: UUID, entity_id: UUID, db: UserDb):
    rows = db.schema("billing").table("company_profiles").select("*").eq("tenant_id", str(tenant_id)).eq("entity_id", str(entity_id)).execute().data
    return rows[0] if rows else None


@router.put("/profile")
def save_profile(tenant_id: UUID, entity_id: UUID, payload: CompanyProfile, access: Writer, sb: Supabase):
    if not access.can("finance.manage", entity_id):
        raise HTTPException(403, "Accès refusé.")
    if not payload.vat_exempt and not payload.vat_number:
        raise HTTPException(422, "Indiquez votre numéro de TVA, ou cochez la franchise en base.")
    row = payload.model_dump(mode="json") | {"tenant_id": str(tenant_id), "entity_id": str(entity_id), "updated_at": "now"}
    return sb.schema("billing").table("company_profiles").upsert(row).execute().data[0]


Catalog = Literal["customers", "products"]


def _list(db, table: Catalog, tenant_id: UUID):
    return {"items": db.schema("billing").table(table).select("*").eq("tenant_id", str(tenant_id)).order("name").execute().data}


def _create(sb, table: Catalog, tenant_id: UUID, payload):
    row = payload.model_dump(mode="json") | {"tenant_id": str(tenant_id)}
    return sb.schema("billing").table(table).insert(row).execute().data[0]


def _update(sb, table: Catalog, tenant_id: UUID, item_id: UUID, payload):
    rows = (
        sb.schema("billing").table(table).update(payload.model_dump(mode="json") | {"updated_at": "now"})
        .eq("tenant_id", str(tenant_id)).eq("id", str(item_id)).execute().data
    )
    if not rows:
        raise HTTPException(404, "Élément introuvable.")
    return rows[0]


@router.get("/customers", dependencies=[Reader])
def list_customers(tenant_id: UUID, db: UserDb):
    return _list(db, "customers", tenant_id)


@router.post("/customers", status_code=201)
def create_customer(tenant_id: UUID, payload: Customer, _: Writer, sb: Supabase):
    return _create(sb, "customers", tenant_id, payload)


@router.put("/customers/{item_id}")
def update_customer(tenant_id: UUID, item_id: UUID, payload: Customer, _: Writer, sb: Supabase):
    return _update(sb, "customers", tenant_id, item_id, payload)


@router.get("/products", dependencies=[Reader])
def list_products(tenant_id: UUID, db: UserDb):
    return _list(db, "products", tenant_id)


@router.post("/products", status_code=201)
def create_product(tenant_id: UUID, payload: Product, _: Writer, sb: Supabase):
    return _create(sb, "products", tenant_id, payload)


@router.put("/products/{item_id}")
def update_product(tenant_id: UUID, item_id: UUID, payload: Product, _: Writer, sb: Supabase):
    return _update(sb, "products", tenant_id, item_id, payload)


# Quotes, invoices and credit notes

LIST_COLUMNS = (
    "id,entity_id,kind,status,number,customer_name,source_number,issue_date,due_date,created_at,"
    "total_ht,total_ttc,balance,payment_status"
)


def load_document(db, tenant_id: UUID, document_id: UUID) -> dict:
    billing = db.schema("billing")
    rows = billing.table("document_overview").select("*").eq("tenant_id", str(tenant_id)).eq("id", str(document_id)).execute().data
    if not rows:
        raise HTTPException(404, "Document introuvable.")
    document = rows[0]
    document["lines"] = billing.table("document_lines").select("*").eq("document_id", str(document_id)).order("position").execute().data
    document["payments"] = billing.table("payments").select("*").eq("invoice_id", str(document_id)).order("paid_on").execute().data
    document["related"] = billing.table("documents").select("id,kind,status,number,total_ttc").eq("source_id", str(document_id)).order("created_at").execute().data
    return document


def document_pdf(db, tenant_id: UUID | str, document_id: UUID | str) -> tuple[str, bytes]:
    """Number and PDF of an issued document."""
    document = load_document(db, tenant_id, document_id)
    if document["status"] == "draft":
        raise HTTPException(409, "Émettez le document avant de télécharger le PDF.")
    source = load_document(db, tenant_id, document["source_id"]) if document["kind"] == "credit_note" else None
    content = render_document(document, source)
    if not obstacle(document):
        content = embed(content, build_xml(document, source), document)
    return document["number"], content


@router.get("/documents", dependencies=[Reader])
def list_documents(
    tenant_id: UUID, db: UserDb,
    kind: Annotated[list[Literal["quote", "invoice", "credit_note"]], Query()],
    entity_id: UUID | None = None,
    offset: Annotated[int, Query(ge=0)] = 0, limit: Annotated[int, Query(ge=1, le=100)] = 50,
):
    query = db.schema("billing").table("document_overview").select(LIST_COLUMNS).eq("tenant_id", str(tenant_id))
    if entity_id:
        query = query.eq("entity_id", str(entity_id))
    rows = (
        query.in_("kind", kind).order("created_at", desc=True).order("id").range(offset, offset + limit).execute().data
    )
    return {"items": rows[:limit], "has_more": len(rows) > limit}


@router.get("/documents/{document_id}", dependencies=[Reader])
def get_document(tenant_id: UUID, document_id: UUID, db: UserDb):
    document = load_document(db, tenant_id, document_id)
    # Why the PDF has no electronic data (Factur-X), or null when it has.
    return document | {"einvoice_obstacle": None if document["status"] == "draft" else obstacle(document)}


@router.post("/documents", status_code=201)
def create_document(tenant_id: UUID, payload: DocumentCreate, user: Writer, sb: Supabase):
    return {"id": call(sb, "save_document", tenant_id, user, id=None, data=payload.model_dump(mode="json"))}


@router.put("/documents/{document_id}")
def update_document(tenant_id: UUID, document_id: UUID, payload: DocumentUpdate, user: Writer, sb: Supabase):
    return {"id": call(sb, "save_document", tenant_id, user, id=str(document_id), data=payload.model_dump(mode="json"))}


@router.delete("/documents/{document_id}", status_code=204)
def delete_draft(tenant_id: UUID, document_id: UUID, user: Writer, sb: Supabase):
    call(sb, "delete_draft", tenant_id, user, id=str(document_id))


@router.post("/documents/{document_id}/issue")
def issue_document(tenant_id: UUID, document_id: UUID, user: Writer, sb: Supabase):
    return {"number": call(sb, "issue_document", tenant_id, user, id=str(document_id))}


@router.post("/documents/{document_id}/answer", status_code=204)
def answer_quote(tenant_id: UUID, document_id: UUID, payload: QuoteAnswer, user: Writer, sb: Supabase):
    call(sb, "answer_quote", tenant_id, user, id=str(document_id), accepted=payload.accepted)


@router.post("/documents/{document_id}/invoice", status_code=201)
def invoice_quote(tenant_id: UUID, document_id: UUID, user: Writer, sb: Supabase):
    return {"id": call(sb, "invoice_quote", tenant_id, user, id=str(document_id))}


@router.post("/documents/{document_id}/credit-note", status_code=201)
def credit_invoice(tenant_id: UUID, document_id: UUID, user: Writer, sb: Supabase):
    return {"id": call(sb, "credit_invoice", tenant_id, user, id=str(document_id))}


@router.post("/documents/{document_id}/payments", status_code=201)
def add_payment(tenant_id: UUID, document_id: UUID, payload: Payment, user: Writer, sb: Supabase):
    return {"id": call(sb, "add_payment", tenant_id, user, id=str(document_id), **payload.model_dump(mode="json"))}


@router.delete("/payments/{payment_id}", status_code=204)
def void_payment(tenant_id: UUID, payment_id: UUID, user: Writer, sb: Supabase):
    call(sb, "void_payment", tenant_id, user, id=str(payment_id))


@router.get("/documents/{document_id}/pdf", dependencies=[Reader])
def download_pdf(tenant_id: UUID, document_id: UUID, db: UserDb):
    number, content = document_pdf(db, tenant_id, document_id)
    return Response(content, media_type="application/pdf", headers={"Content-Disposition": f'attachment; filename="{number}.pdf"'})


@router.get("/documents/{document_id}/xml", dependencies=[Reader])
def download_xml(tenant_id: UUID, document_id: UUID, db: UserDb):
    """The electronic data alone (EN 16931, CII syntax). The PDF of the same invoice contains it."""
    document = load_document(db, tenant_id, document_id)
    if reason := obstacle(document):
        raise HTTPException(409, reason)
    source = load_document(db, tenant_id, document["source_id"]) if document["kind"] == "credit_note" else None
    return Response(build_xml(document, source), media_type="application/xml", headers={"Content-Disposition": f'attachment; filename="{document["number"]}.xml"'})


# E-mails to customers

@router.get("/documents/{document_id}/mails")
def list_mails(tenant_id: UUID, document_id: UUID, reader: Annotated[Access, Reader], sb: Supabase):
    """What was sent, and the texts proposed for the document and for its next reminder."""
    return call(sb, "document_mails", tenant_id, reader, id=str(document_id))


@router.post("/documents/{document_id}/mails", status_code=202)
def send_mail(tenant_id: UUID, document_id: UUID, payload: Mailing, user: Writer, sb: Supabase):
    """Queues the document, with its PDF. Level 0 is the document itself, 1 to 3 a reminder."""
    return {"id": call(sb, "send_document", tenant_id, user, id=str(document_id), **payload.model_dump())}


@router.put("/documents/{document_id}/reminders", status_code=204)
def hold_reminders(tenant_id: UUID, document_id: UUID, payload: Hold, user: Writer, sb: Supabase):
    """Suspends the automatic reminders of an invoice, for example during a disagreement."""
    call(sb, "hold_reminders", tenant_id, user, id=str(document_id), held=payload.held)


@router.get("/mail-templates")
def list_mail_templates(tenant_id: UUID, reader: Annotated[Access, Reader], sb: Supabase):
    return {"items": call(sb, "list_mail_templates", tenant_id, reader)}


@router.put("/mail-templates/{code}", status_code=204)
def save_mail_template(tenant_id: UUID, code: TemplateCode, payload: MailTemplate, user: Writer, sb: Supabase):
    call(sb, "save_mail_template", tenant_id, user, code=code, **payload.model_dump())


@router.delete("/mail-templates/{code}", status_code=204)
def reset_mail_template(tenant_id: UUID, code: TemplateCode, user: Writer, sb: Supabase):
    """Back to the text of CNG."""
    call(sb, "save_mail_template", tenant_id, user, code=code, subject=None, body=None, days=None)


@router.get("/dashboard", dependencies=[Reader])
def dashboard(
    tenant_id: UUID, db: UserDb, entity_id: UUID | None = None, year: Annotated[int | None, Query(ge=2000, le=2100)] = None,
):
    year = year or datetime.now(ZoneInfo("Europe/Paris")).year
    return db.schema("billing").rpc("dashboard", {
        "p_tenant": str(tenant_id), "p_year": year, "p_entity": str(entity_id) if entity_id else None,
    }).execute().data
