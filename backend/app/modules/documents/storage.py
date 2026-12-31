"""Where document files are kept. Only this module knows how to reach them.

Each version records the provider it was written with, so changing the default does not lose older files.
"""
import os
from functools import lru_cache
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

    def delete(self, key: str) -> None:
        """Does nothing when the file is already gone."""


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

    def delete(self, key: str) -> None:
        self.path(key).unlink(missing_ok=True)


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

    def delete(self, key: str) -> None:
        self.client.storage.from_(self.bucket).remove([key])


class S3Storage:
    """A private bucket of Amazon S3 or of any service that speaks the same language. The bucket must exist."""

    def __init__(self, client, bucket: str):
        self.client, self.bucket = client, bucket

    def put(self, key: str, content: bytes, mime_type: str) -> None:
        # Some services ignore IfNoneMatch, so this looks first.
        if self.client.list_objects_v2(Bucket=self.bucket, Prefix=key, MaxKeys=1).get("KeyCount"):
            raise FileExistsError(key)
        self.client.put_object(Bucket=self.bucket, Key=key, Body=content, ContentType=mime_type, IfNoneMatch="*")

    def get(self, key: str) -> bytes:
        try:
            return self.client.get_object(Bucket=self.bucket, Key=key)["Body"].read()
        except self.client.exceptions.NoSuchKey as exc:
            raise MissingFile(key) from exc

    def delete(self, key: str) -> None:
        try:
            self.client.delete_object(Bucket=self.bucket, Key=key)
        except self.client.exceptions.NoSuchKey:  # Amazon says nothing, others do
            pass


class AzureStorage:
    """A private container of Azure Blob Storage. It must exist."""

    def __init__(self, container):
        self.container = container

    def put(self, key: str, content: bytes, mime_type: str) -> None:
        from azure.storage.blob import ContentSettings
        self.container.upload_blob(key, content, overwrite=False, content_settings=ContentSettings(content_type=mime_type))

    def get(self, key: str) -> bytes:
        from azure.core.exceptions import ResourceNotFoundError
        try:
            return self.container.download_blob(key).readall()
        except ResourceNotFoundError as exc:
            raise MissingFile(key) from exc

    def delete(self, key: str) -> None:
        from azure.core.exceptions import ResourceNotFoundError
        try:
            self.container.delete_blob(key)
        except ResourceNotFoundError:
            pass


# Both libraries are only loaded when they are used. Their clients can be shared between threads.
@lru_cache
def s3_storage() -> S3Storage:
    import boto3
    s = get_settings()
    return S3Storage(boto3.client("s3", endpoint_url=s.s3_endpoint or None, region_name=s.s3_region or None, aws_access_key_id=s.s3_access_key or None,
                                  aws_secret_access_key=s.s3_secret_key.get_secret_value() or None), s.s3_bucket)


@lru_cache
def azure_storage() -> AzureStorage:
    from azure.storage.blob import ContainerClient
    s = get_settings()
    return AzureStorage(ContainerClient.from_connection_string(s.azure_connection_string.get_secret_value(), s.azure_container))


def open_storage(provider: str, client: Client) -> Storage:
    settings = get_settings()
    if provider == "supabase":
        return SupabaseStorage(client, settings.storage_bucket)
    if provider == "file_share" and settings.storage_root:
        return FileShare(settings.storage_root)
    if provider == "s3" and settings.s3_bucket:
        return s3_storage()
    if provider == "azure" and settings.azure_connection_string.get_secret_value():
        return azure_storage()
    raise HTTPException(503, "Le stockage des documents n'est pas configuré.")
