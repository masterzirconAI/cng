from functools import lru_cache
from typing import Literal

from pydantic import SecretStr
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", extra="ignore")

    supabase_url: str = ""
    supabase_service_role_key: str = ""
    cors_origins: str = "http://localhost:5173"
    storage_provider: Literal["supabase", "file_share", "s3", "azure"] = "supabase"
    storage_bucket: str = "cng-documents"
    storage_root: str = ""  # folder of the file_share provider
    s3_bucket: str = ""
    s3_endpoint: str = ""  # empty for Amazon; the address of any other S3 service
    s3_region: str = ""
    s3_access_key: str = ""  # empty: the role of the machine
    s3_secret_key: SecretStr = SecretStr("")
    azure_connection_string: SecretStr = SecretStr("")
    azure_container: str = "cng-documents"
    requests_per_address: int = 300  # per minute and per API process, for visitors without an account and for refused sessions
    ai_workers: int = 3  # requests to agents that one worker answers at the same time
    clamav_host: str = ""  # host or host:port of clamd; files are not scanned without it
    backup_root: str = ""  # folder of the copies, on another disk than the files
    backup_database_url: SecretStr = SecretStr("")  # direct connection to PostgreSQL, used by pg_dump only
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
