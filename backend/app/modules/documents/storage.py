"""Where document files are kept. Only this module knows how to reach them.

Each version records the provider it was written with, so changing the default does not lose older files.
"""
import os
from pathlib import Path
from typing import Protocol

from fastapi import HTTPException
from storage3.exceptions import StorageApiError
from supabase import Client

from ...config import get_settings


class MissingFile(Exception):
    pass


class Storage(Protocol):
    def put(self, key: str, content: bytes, mime_type: str) -> None:
        """Writes a new file. Never replaces an existing one."""

    def get(self, key: str) -> bytes:
        """Raises MissingFile."""


class FileShare:
    """A folder of the server: local disk, or a mounted share (SMB, Azure Files, EFS)."""

    def __init__(self, root: str):
        self.root = Path(root).resolve()

    def path(self, key: str) -> Path:
        path = (self.root / key).resolve()
        if not path.is_relative_to(self.root):
            raise ValueError("Storage key outside of the root folder")
        return path

    def put(self, key: str, content: bytes, mime_type: str) -> None:
        path = self.path(key)
        path.parent.mkdir(parents=True, exist_ok=True)
        temporary = path.with_name(path.name + ".part")
        try:
            with open(temporary, "wb") as file:
                file.write(content)
                file.flush()
                os.fsync(file.fileno())
            if path.exists():
                raise FileExistsError(key)
            temporary.replace(path)
        finally:
            temporary.unlink(missing_ok=True)

    def get(self, key: str) -> bytes:
        try:
            return self.path(key).read_bytes()
        except FileNotFoundError as exc:
            raise MissingFile(key) from exc


class SupabaseStorage:
    """A private bucket of the Supabase project, created on first use."""

    def __init__(self, client: Client, bucket: str):
        self.client, self.bucket = client, bucket

    def put(self, key: str, content: bytes, mime_type: str) -> None:
        try:
            self._upload(key, content, mime_type)
        except StorageApiError as exc:
            if "bucket not found" not in exc.message.lower():
                raise
            try:
                self.client.storage.create_bucket(self.bucket, options={"public": False})
            except StorageApiError as creation:  # another request has just created it
                if "already exists" not in creation.message.lower():
                    raise
            self._upload(key, content, mime_type)

    def _upload(self, key: str, content: bytes, mime_type: str) -> None:
        self.client.storage.from_(self.bucket).upload(key, content, {"content-type": mime_type, "upsert": "false"})

    def get(self, key: str) -> bytes:
        try:
            return self.client.storage.from_(self.bucket).download(key)
        except StorageApiError as exc:
            if "not found" in exc.message.lower():
                raise MissingFile(key) from exc
            raise


def open_storage(provider: str, client: Client) -> Storage:
    settings = get_settings()
    if provider == "supabase":
        return SupabaseStorage(client, settings.storage_bucket)
    if provider == "file_share" and settings.storage_root:
        return FileShare(settings.storage_root)
    raise HTTPException(503, "Le stockage des documents n'est pas configuré.")
