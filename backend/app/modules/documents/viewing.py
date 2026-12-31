"""Pages of a document as pictures, for guests who may read it but not keep the file."""
import io
from threading import Lock

import pypdfium2
from fastapi import HTTPException
from PIL import Image, ImageDraw, ImageFont, ImageOps

PDFIUM = Lock()  # PDFium handles one document at a time in a process
WIDTH, MAX_PAGES = 1400, 300


def count_pages(content: bytes, mime_type: str) -> int:
    if mime_type != "application/pdf":
        return 1
    with PDFIUM:
        try:
            pdf = pypdfium2.PdfDocument(content)
        except pypdfium2.PdfiumError as exc:
            raise HTTPException(422, "Ce document ne peut pas être affiché.") from exc
        try:
            return min(len(pdf), MAX_PAGES)
        finally:
            pdf.close()


def page_picture(content: bytes, mime_type: str, number: int, reader: str) -> bytes:
    """One page as a JPEG that carries the address of its reader, if one is given."""
    if number > count_pages(content, mime_type):
        raise HTTPException(404, "Page introuvable.")
    if mime_type == "application/pdf":
        with PDFIUM:
            pdf = pypdfium2.PdfDocument(content)
            try:
                page = pdf[number - 1]
                width, height = page.get_size()
                picture = page.render(scale=WIDTH / max(width, height / 2)).to_pil().convert("RGB")
            finally:
                pdf.close()
    else:
        with Image.open(io.BytesIO(content)) as image:
            picture = ImageOps.exif_transpose(image).convert("RGB")
            picture.thumbnail((WIDTH, WIDTH * 2))
    if not reader:
        out = io.BytesIO()
        picture.save(out, "JPEG", quality=85)
        return out.getvalue()
    mark = Image.new("RGBA", picture.size, (0, 0, 0, 0))
    draw, font = ImageDraw.Draw(mark), ImageFont.load_default(size=max(12, picture.width // 45))
    for y in range(picture.height // 8, picture.height, max(1, picture.height // 4)):
        draw.text((picture.width // 2, y), reader, font=font, fill=(60, 70, 90, 60), anchor="mm")
    out = io.BytesIO()
    Image.alpha_composite(picture.convert("RGBA"), mark).convert("RGB").save(out, "JPEG", quality=85)
    return out.getvalue()
