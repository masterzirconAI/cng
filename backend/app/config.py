from functools import lru_cache
from typing import Literal

from pydantic import SecretStr
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", extra="ignore")

    supabase_url: str = ""
    supabase_service_role_key: str = ""
    cors_origins: str = "http://localhost:5173"
    storage_provider: Literal["supabase", "file_share"] = "supabase"
    storage_bucket: str = "cng-documents"
    storage_root: str = ""  # folder of the file_share provider
    app_url: str = "http://localhost:5173"  # address of the web application, in e-mails
    smtp_password: SecretStr = SecretStr("")  # the rest of the mail settings is on the Pilot's screen
    seal_certificate: str = ""  # path of a PKCS#12 file (.p12): seals the signed documents
    seal_password: SecretStr = SecretStr("")
    ai_keys: dict[str, SecretStr] = {}  # code of each AI provider and its key, as JSON

    @property
    def configured(self) -> bool:
        return bool(self.supabase_url and self.supabase_service_role_key)


@lru_cache
def get_settings() -> Settings:
    return Settings()
