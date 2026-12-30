from typing import Literal

from pydantic import BaseModel, EmailStr, Field


class TenantCreate(BaseModel):
    legal_name: str = Field(min_length=2, max_length=200)
    slug: str = Field(pattern=r"^[a-z0-9]+(?:-[a-z0-9]+)*$", max_length=80)
    package_code: str = Field(min_length=1, max_length=50)
    country_code: str = Field(default="FR", pattern=r"^[A-Za-z]{2}$")


class TenantUpdate(BaseModel):
    status: Literal["trial", "active", "suspended", "closed"]
    package_code: str = Field(min_length=1, max_length=50)


class AdminInvite(BaseModel):
    email: EmailStr


class ReadingSettings(BaseModel):
    is_enabled: bool
    languages: str = Field(pattern=r"^[a-z_]{3,}(\+[a-z_]{3,}){0,4}$", max_length=60)  # Tesseract codes, installed on the worker
    max_pages: int = Field(ge=1, le=200)
    page_timeout: int = Field(ge=5, le=600)  # seconds
    max_attempts: int = Field(ge=1, le=10)
    review_threshold: float = Field(ge=0, le=1)  # below this confidence, a person must check
