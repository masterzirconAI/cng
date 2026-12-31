"""The conversation with ClamAV. With TEST_CLAMAV_HOST, a real one also answers."""
import os
import socket
import struct
import threading

import pytest
from fastapi import HTTPException

from app.config import get_settings
from app.modules.documents.antivirus import ask, scan

EICAR = rb"X5O!P%@AP[4\PZX54(P^)7CC)7}$" + b"EICAR-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*"  # the harmless file that every antivirus must find


def receive(link, size):
    data = b""
    while len(data) < size:
        data += link.recv(size - len(data))
    return data


@pytest.fixture
def clamd(monkeypatch):
    server, received = socket.create_server(("127.0.0.1", 0)), []

    def serve():
        while True:
            try:
                link, _ = server.accept()
            except OSError:
                return
            with link:
                assert receive(link, 10) == b"zINSTREAM\0"
                content = b""
                while size := struct.unpack("!I", receive(link, 4))[0]:
                    content += receive(link, size)
                received.append(content)
                link.sendall(b"stream: Eicar-Test-Signature FOUND\0" if b"EICAR" in content else b"stream: OK\0")
    threading.Thread(target=serve, daemon=True).start()
    monkeypatch.setenv("CLAMAV_HOST", f"127.0.0.1:{server.getsockname()[1]}")
    get_settings.cache_clear()
    yield received
    server.close()
    get_settings.cache_clear()


def test_a_clean_file_passes_and_a_dangerous_one_does_not(clamd):
    large = b"a" * 200_000
    scan(large, required=True)
    assert clamd == [large]
    with pytest.raises(HTTPException) as refused:
        scan(EICAR, required=False)
    assert refused.value.status_code == 422


def test_no_answer(monkeypatch):
    monkeypatch.setenv("CLAMAV_HOST", "127.0.0.1:1")
    get_settings.cache_clear()
    scan(b"x", required=False)
    with pytest.raises(HTTPException) as refused:
        scan(b"x", required=True)
    assert refused.value.status_code == 503
    monkeypatch.delenv("CLAMAV_HOST")
    get_settings.cache_clear()
    scan(b"x", required=True)


@pytest.mark.skipif(not os.getenv("TEST_CLAMAV_HOST"), reason="TEST_CLAMAV_HOST is not set")
def test_a_real_antivirus():
    assert ask(os.environ["TEST_CLAMAV_HOST"], b"Bonjour" * 100_000) == "stream: OK"
    assert ask(os.environ["TEST_CLAMAV_HOST"], EICAR).endswith("FOUND")
