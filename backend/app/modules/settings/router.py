"""Everything that can be changed from the screens: the platform by the Pilot, a company by its administrators."""
from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, EmailStr, Field, StrictBool, StrictFloat, StrictInt, StringConstraints
from supabase import Client

from ... import limits, mail, platform_settings
from ...auth import CurrentUser, Operator, Supabase
from ...tenants import Access, call, require

router = APIRouter(prefix="/api/v1", tags=["settings"])
Admin = Annotated[Access, Depends(require("tenant.manage", everywhere=True))]
Reader = Annotated[Access, Depends(require("users.read", everywhere=True))]
MemberAdmin = Annotated[Access, Depends(require("users.manage", everywhere=True))]
Code = Annotated[str, StringConstraints(pattern=r"^[a-z_]{1,60}$")]


class SettingValue(BaseModel):
    value: StrictBool | StrictInt | StrictFloat | Annotated[str, StringConstraints(strip_whitespace=True, max_length=500)] | None = Field(description="Null: back to the default")


class PackageInput(BaseModel):
    code: Annotated[str, StringConstraints(strip_whitespace=True, to_upper=True, pattern=r"^[A-Za-z0-9_-]{2,30}$")]
    name: Annotated[str, StringConstraints(strip_whitespace=True, min_length=2, max_length=60)]
    max_users: Annotated[int, Field(ge=1, le=1_000_000)]
    features: Annotated[list[str], Field(max_length=50)]
    is_active: bool = True


class Seats(BaseModel):
    seats: Annotated[int, Field(ge=0, le=1_000_000)]


class Assignment(BaseModel):
    assigned: bool


class MailTest(BaseModel):
    to: EmailStr


def save(sb: Client, tenant_id: UUID | None, actor: CurrentUser, key: str, value) -> None:
    sb.schema("core").rpc("save_setting", {"p_tenant": tenant_id and str(tenant_id), "p_actor": actor.id, "p_key": key, "p_value": value}).execute()


@router.get("/legal", dependencies=[Depends(limits.visitor)])
def legal_notice(sb: Supabase) -> dict[str, str]:
    """Who publishes and hosts this service. Public, as the law requires."""
    return {k.removeprefix("legal."): v for k, v in platform_settings.load(sb).items() if k.startswith("legal.")}


@router.get("/settings")
def list_platform_settings(admin: Operator, sb: Supabase):
    """The defaults of the platform. A company can change those of scope `tenant` for itself."""
    return {"items": sb.schema("core").rpc("list_settings", {"p_tenant": None, "p_actor": admin.id}).execute().data}


@router.put("/settings/{key}", status_code=204)
def save_platform_setting(key: str, payload: SettingValue, admin: Operator, sb: Supabase):
    save(sb, None, admin, key, payload.value)
    platform_settings.forget()


@router.post("/settings/mail-test", status_code=204)
def test_mail(payload: MailTest, admin: Operator, sb: Supabase):
    """Sends a short message with the settings in place."""
    platform_settings.forget()
    try:
        mail.send(platform_settings.load(sb), payload.to, "Essai d'envoi de CNG", "Ce message confirme que l'envoi d'e-mails fonctionne.")
    except Exception as exc:
        raise HTTPException(502, f"L'envoi a échoué : {type(exc).__name__}. Vérifiez le serveur, l'identifiant et le mot de passe.") from exc


@router.get("/tenants/{tenant_id}/settings")
def list_company_settings(tenant_id: UUID, admin: Admin, sb: Supabase):
    return {"items": call(sb, "core", "list_settings", tenant_id, admin.user)}


@router.put("/tenants/{tenant_id}/settings/{key}", status_code=204)
def save_company_setting(tenant_id: UUID, key: str, payload: SettingValue, admin: Admin, sb: Supabase):
    save(sb, tenant_id, admin.user, key, payload.value)


@router.get("/package-settings")
def list_all_packages(admin: Operator, sb: Supabase):
    """Every package, with its modules and the number of companies that have it."""
    return {"items": sb.schema("licensing").rpc("list_packages", {"p_actor": admin.id}).execute().data}


def save_package(sb: Client, admin: CurrentUser, id: UUID | None, payload: PackageInput) -> dict:
    data = {f"p_{k}": v for k, v in payload.model_dump().items()}
    return {"id": sb.schema("licensing").rpc("save_package", {"p_actor": admin.id, "p_id": id and str(id)} | data).execute().data}


@router.post("/package-settings", status_code=201)
def create_package(payload: PackageInput, admin: Operator, sb: Supabase):
    return save_package(sb, admin, None, payload)


@router.put("/package-settings/{package_id}")
def update_package(package_id: UUID, payload: PackageInput, admin: Operator, sb: Supabase):
    """Applies at once to every company that has this package."""
    return save_package(sb, admin, package_id, payload)


# Licences given person by person, on top of the package.

@router.get("/tenant-licences/{tenant_id}")
def list_company_licences(tenant_id: UUID, admin: Operator, sb: Supabase):
    return {"items": call(sb, "licensing", "list_addons", tenant_id, admin)}


@router.put("/tenant-licences/{tenant_id}/{code}", status_code=204)
def set_seats(tenant_id: UUID, code: Code, payload: Seats, admin: Operator, sb: Supabase):
    call(sb, "licensing", "set_seats", tenant_id, admin, code=code, seats=payload.seats)


@router.get("/tenants/{tenant_id}/licences")
def list_licences(tenant_id: UUID, reader: Reader, sb: Supabase):
    return {"items": call(sb, "licensing", "list_addons", tenant_id, reader.user)}


@router.put("/tenants/{tenant_id}/licences/{code}/{user_id}", status_code=204)
def assign_licence(tenant_id: UUID, code: Code, user_id: UUID, payload: Assignment, admin: MemberAdmin, sb: Supabase):
    call(sb, "licensing", "assign_addon", tenant_id, admin.user, code=code, user=str(user_id), assigned=payload.assigned)
