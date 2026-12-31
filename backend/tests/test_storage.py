"""Files on disk, S3 and Azure. The last two need a service: see TEST_S3_ENDPOINT and TEST_AZURE_CONNECTION."""
import os
from uuid import uuid4

import pytest

from app.config import get_settings
from app.modules.documents import storage


@pytest.fixture(params=["file_share", "s3", "azure"])
def place(request, tmp_path, monkeypatch):
    values = {"STORAGE_ROOT": str(tmp_path)}
    if request.param == "s3":
        if not os.getenv("TEST_S3_ENDPOINT"):
            pytest.skip("TEST_S3_ENDPOINT is not set")
        values = {"S3_ENDPOINT": os.environ["TEST_S3_ENDPOINT"], "S3_BUCKET": "essai", "S3_REGION": "stub", "S3_ACCESS_KEY": os.environ["TEST_S3_ACCESS_KEY"], "S3_SECRET_KEY": os.environ["TEST_S3_SECRET_KEY"]}
    if request.param == "azure":
        if not os.getenv("TEST_AZURE_CONNECTION"):
            pytest.skip("TEST_AZURE_CONNECTION is not set")
        values = {"AZURE_CONNECTION_STRING": os.environ["TEST_AZURE_CONNECTION"], "AZURE_CONTAINER": "essai"}
    for k, v in values.items():
        monkeypatch.setenv(k, v)
    for cached in (get_settings, storage.s3_storage, storage.azure_storage):
        cached.cache_clear()
    yield request.param, storage.open_storage(request.param, None)
    for cached in (get_settings, storage.s3_storage, storage.azure_storage):
        cached.cache_clear()


def test_a_file_is_written_once_read_and_deleted(place):
    name, where = place
    if name == "s3":
        try:
            where.client.create_bucket(Bucket="essai")
        except where.client.exceptions.ClientError:
            pass  # there since the last run
    if name == "azure" and not where.container.exists():
        where.container.create_container()
    key = f"entreprise/{uuid4()}/version-000001.pdf"
    with pytest.raises(storage.MissingFile):
        where.get(key)
    where.put(key, b"un", "application/pdf")
    with pytest.raises(Exception):
        where.put(key, b"deux", "application/pdf")
    assert where.get(key) == b"un"
    where.delete(key)
    where.delete(key)
    with pytest.raises(storage.MissingFile):
        where.get(key)


def test_a_provider_that_is_not_configured_is_refused(monkeypatch):
    for name in ("S3_BUCKET", "AZURE_CONNECTION_STRING", "STORAGE_ROOT"):
        monkeypatch.delenv(name, raising=False)
    get_settings.cache_clear()
    for name in ("s3", "azure", "file_share"):
        with pytest.raises(Exception, match="configuré"):
            storage.open_storage(name, None)
