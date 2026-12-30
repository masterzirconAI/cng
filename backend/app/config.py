from functools import lru_cache
from typing import Literal

from pydantic import SecretStr
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", extra="ignore")

    supabase_url: str = ""
    supabase_service_role_key: str = ""
    cors_origins: str = "http://localhost:5173"
    requests_per_minute: int = 600  # per caller and per API process
    storage_provider: Literal["supabase", "file_share"] = "supabase"
    storage_bucket: str = "cng-documents"
    storage_root: str = ""  # folder of the file_share provider
    app_url: str = "http://localhost:5173"  # address of the web application, in e-mails
    smtp_host: str = ""  # empty: no e-mail is sent
    smtp_port: int = 587
    smtp_security: Literal["starttls", "tls", "none"] = "starttls"
    smtp_user: str = ""
    smtp_password: SecretStr = SecretStr("")
    smtp_from: str = ""

    @property
    def configured(self) -> bool:
        return bool(self.supabase_url and self.supabase_service_role_key)


@lru_cache
def get_settings() -> Settings:
    return Settings()
