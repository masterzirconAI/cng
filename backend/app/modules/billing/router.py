from datetime import datetime
from typing import Annotated, Literal
from uuid import UUID
from zoneinfo import ZoneInfo

from fastapi import APIRouter, Depends, HTTPException, Query, Response

from ...auth import OPEN_TENANT, CurrentUser, Supabase, User, UserDb
from .pdf import render_document
from .schemas import (
    CompanyProfile, Customer, DocumentCreate, DocumentUpdate, Payment, Product, QuoteAnswer,
)

router = APIRouter(prefix="/v1/tenants/{tenant_id}/billing", tags=["billing"])


# Reads use the caller's own rights (RLS). Writes use the service role, after these checks.
def _role(tenant_id: UUID, user: User, sb: Supabase) -> str | None:
    rows = (
        sb.schema("iam").table("tenant_memberships").select("role_code")
        .eq("tenant_id", str(tenant_id)).eq("user_id", user.id).eq("status", "active").limit(1).execute().data
    )
    active = sb.schema("platform").table("tenants").select("id").eq("id", str(tenant_id)).in_("status", OPEN_TENANT).execute().data
    return rows[0]["role_code"] if rows and active else None


def require_reader(role: Annotated[str | None, Depends(_role)]) -> None:
    if role not in ("tenant_admin", "platform_admin", "accountant", "manager"):
        raise HTTPException(403, "Accès refusé.")


def require_writer(role: Annotated[str | None, Depends(_role)], user: User) -> CurrentUser:
    if role not in ("tenant_admin", "platform_admin", "accountant"):
        raise HTTPException(403, "Accès refusé.")
    return user


Writer = Annotated[CurrentUser, Depends(require_writer)]
Reader = Depends(require_reader)


def call(sb, function: str, tenant_id: UUID, actor: CurrentUser, **params):
    args = {"p_tenant": str(tenant_id), "p_actor": actor.id} | {f"p_{k}": v for k, v in params.items()}
    return sb.schema("billing").rpc(function, args).execute().data


# Company profile, customers and products

@router.get("/profile", dependencies=[Reader])
def get_profile(tenant_id: UUID, db: UserDb):
    rows = db.schema("billing").table("company_profiles").select("*").eq("tenant_id", str(tenant_id)).execute().data
    return rows[0] if rows else None


@router.put("/profile")
def save_profile(tenant_id: UUID, payload: CompanyProfile, _: Writer, sb: Supabase):
    if not payload.vat_exempt and not payload.vat_number:
        raise HTTPException(422, "Indiquez votre numéro de TVA, ou cochez la franchise en base.")
    row = payload.model_dump(mode="json") | {"tenant_id": str(tenant_id), "updated_at": "now"}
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
    "id,kind,status,number,customer_name,source_number,issue_date,due_date,created_at,"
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


@router.get("/documents", dependencies=[Reader])
def list_documents(
    tenant_id: UUID, db: UserDb,
    kind: Annotated[list[Literal["quote", "invoice", "credit_note"]], Query()],
    offset: Annotated[int, Query(ge=0)] = 0, limit: Annotated[int, Query(ge=1, le=100)] = 50,
):
    rows = (
        db.schema("billing").table("document_overview").select(LIST_COLUMNS).eq("tenant_id", str(tenant_id))
        .in_("kind", kind).order("created_at", desc=True).order("id").range(offset, offset + limit).execute().data
    )
    return {"items": rows[:limit], "has_more": len(rows) > limit}


@router.get("/documents/{document_id}", dependencies=[Reader])
def get_document(tenant_id: UUID, document_id: UUID, db: UserDb):
    return load_document(db, tenant_id, document_id)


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
    document = load_document(db, tenant_id, document_id)
    if document["status"] == "draft":
        raise HTTPException(409, "Émettez le document avant de télécharger le PDF.")
    source = load_document(db, tenant_id, document["source_id"]) if document["kind"] == "credit_note" else None
    return Response(render_document(document, source), media_type="application/pdf", headers={
        "Content-Disposition": f'attachment; filename="{document["number"]}.pdf"',
    })


@router.get("/dashboard", dependencies=[Reader])
def dashboard(tenant_id: UUID, db: UserDb, year: Annotated[int | None, Query(ge=2000, le=2100)] = None):
    year = year or datetime.now(ZoneInfo("Europe/Paris")).year
    return db.schema("billing").rpc("dashboard", {"p_tenant": str(tenant_id), "p_year": year}).execute().data
