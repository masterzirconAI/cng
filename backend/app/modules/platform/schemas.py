from pydantic import BaseModel, EmailStr, Field


class TenantCreate(BaseModel):
    legal_name: str = Field(min_length=2, max_length=200)
    slug: str = Field(pattern=r"^[a-z0-9]+(?:-[a-z0-9]+)*$", max_length=80)
    package_code: str = Field(pattern=r"^(STARTER|MEDIUM|ENTERPRISE)$")
    country_code: str = Field(default="FR", pattern=r"^[A-Za-z]{2}$")


class AdminInvite(BaseModel):
    email: EmailStr
