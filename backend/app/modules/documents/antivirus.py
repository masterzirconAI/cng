"""Files are checked by ClamAV before they are stored."""
import logging
import socket
import struct

from fastapi import HTTPException

from ...config import get_settings

log = logging.getLogger("cng.antivirus")
CHUNK = 1 << 16


def ask(address: str, content: bytes) -> str:
    """The answer of clamd: `stream: OK`, or the name of what it found followed by FOUND."""
    host, _, port = address.partition(":")
    with socket.create_connection((host, int(port or 3310)), timeout=60) as link:
        link.sendall(b"zINSTREAM\0")
        for start in range(0, len(content), CHUNK):
            part = content[start:start + CHUNK]
            link.sendall(struct.pack("!I", len(part)) + part)
        link.sendall(struct.pack("!I", 0))
        answer = b""
        while part := link.recv(4096):
            answer += part
    return answer.rstrip(b"\0").decode(errors="replace").strip()


def scan(content: bytes, required: bool) -> None:
    """Refuses a dangerous file. `required`: also refuses every file while the antivirus does not answer."""
    address = get_settings().clamav_host
    if not address:
        return
    try:
        answer = ask(address, content)
    except OSError as exc:
        answer = f"no answer: {exc}"
    if answer.endswith("FOUND"):
        log.warning("A file was refused: %s", answer)
        raise HTTPException(422, "Ce fichier est refusé : l'antivirus y a trouvé un contenu dangereux.")
    if answer != "stream: OK":
        log.error("Antivirus: %s", answer)
        if required:
            raise HTTPException(503, "Le contrôle antivirus ne répond pas. Réessayez dans quelques minutes.")
