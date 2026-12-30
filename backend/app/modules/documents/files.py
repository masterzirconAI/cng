"""Accepted files. The type comes from the content, never from what the browser declares."""
from fastapi import HTTPException

MAX_SIZE = 25 * 1024 * 1024

SIGNATURES = {
    "pdf": (b"%PDF-", "application/pdf"),
    "png": (b"\x89PNG\r\n\x1a\n", "image/png"),
    "jpg": (b"\xff\xd8\xff", "image/jpeg"),
    "docx": (b"PK\x03\x04", "application/vnd.openxmlformats-officedocument.wordprocessingml.document"),
    "xlsx": (b"PK\x03\x04", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"),
    "pptx": (b"PK\x03\x04", "application/vnd.openxmlformats-officedocument.presentationml.presentation"),
}
TEXT = {"txt": "text/plain", "csv": "text/csv", "xml": "application/xml"}


def identify(file_name: str, content: bytes) -> tuple[str, str]:
    """Returns the extension and MIME type, or refuses the file."""
    if not content:
        raise HTTPException(422, "Le fichier est vide.")
    if len(content) > MAX_SIZE:
        raise HTTPException(413, f"Le fichier dépasse {MAX_SIZE // 1024 // 1024} Mo.")
    stem, _, extension = file_name.rpartition(".")
    extension = extension.lower().replace("jpeg", "jpg")
    if not stem:
        extension = ""
    if extension in SIGNATURES:
        signature, mime_type = SIGNATURES[extension]
        if content.startswith(signature):
            return extension, mime_type
    elif extension in TEXT and b"\x00" not in content:
        return extension, TEXT[extension]
    raise HTTPException(422, "Type de fichier refusé, ou contenu différent de l'extension. Formats acceptés : PDF, PNG, JPG, DOCX, XLSX, PPTX, TXT, CSV, XML.")
