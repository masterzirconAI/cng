"""Reading the files people bring (CSV, Excel) and writing Excel files."""
import csv
import io
import zipfile
from datetime import date, datetime

from fastapi import HTTPException, Response
from openpyxl import Workbook, load_workbook
from openpyxl.cell import WriteOnlyCell
from openpyxl.styles import Alignment, Font, PatternFill
from openpyxl.utils import get_column_letter

XLSX = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
FORMATS = {"money": "#,##0.00", "integer": "#,##0", "number": "#,##0.##", "date": "dd/mm/yyyy"}
MAX_ROWS, MAX_COLUMNS, MAX_UNZIPPED = 2000, 60, 60 * 1024 * 1024


def read_table(content: bytes) -> list[tuple[int, list]]:
    """The lines that hold something, with their number in the file. The first one names the columns."""
    rows = _excel(content) if content[:4] == b"PK\x03\x04" else _csv(content)
    table = []
    for number, row in enumerate(rows, 1):
        if any(v not in (None, "") for v in row):
            table.append((number, list(row[:MAX_COLUMNS])))
        if len(table) > MAX_ROWS + 1:
            raise HTTPException(422, f"Ce fichier dépasse {MAX_ROWS:,} lignes. Découpez-le en plusieurs fichiers.".replace(",", " "))
        if number > 100_000:  # a sheet of empty lines
            break
    if len(table) < 2:
        raise HTTPException(422, "Ce fichier ne contient pas de lignes sous ses titres de colonnes.")
    return table


def _csv(content: bytes):
    if b"\0" in content[:2000] or content[:4] == b"\xd0\xcf\x11\xe0":
        raise HTTPException(422, "Ce format n'est pas pris en charge. Enregistrez le fichier en .xlsx ou en .csv.")
    try:
        text = content.decode("utf-8-sig")
    except UnicodeDecodeError:
        text = content.decode("cp1252", "replace")  # the CSV of a French Excel
    first = text.split("\n", 1)[0]
    separator = max(";,\t", key=first.count)
    try:
        return [[c.strip() for c in row] for row in csv.reader(io.StringIO(text, newline=""), delimiter=separator)]
    except csv.Error as exc:
        raise HTTPException(422, "Ce fichier CSV est illisible.") from exc


def _excel(content: bytes):
    """The first sheet. openpyxl reads the XML with defusedxml, which refuses entity bombs."""
    try:
        with zipfile.ZipFile(io.BytesIO(content)) as archive:
            if sum(f.file_size for f in archive.infolist()) > MAX_UNZIPPED:
                raise HTTPException(422, "Ce fichier Excel est trop volumineux une fois ouvert.")
        book = load_workbook(io.BytesIO(content), read_only=True, data_only=True)
        for row in book.worksheets[0].iter_rows():
            yield [_value(c) for c in row]
    except HTTPException:
        raise
    except Exception as exc:  # openpyxl raises many kinds of errors on a damaged file
        raise HTTPException(422, "Ce fichier Excel est illisible. Enregistrez-le de nouveau en .xlsx.") from exc


def _value(cell):
    value = cell.value
    if isinstance(value, str):
        return value.strip()
    if isinstance(value, (int, float)) and not isinstance(value, bool) and "%" in (getattr(cell, "number_format", None) or ""):
        return round(value * 100, 6)
    return value


def workbook(name: str, columns: list[tuple[str, str]], rows, notes: list[list[str]] | None = None) -> Response:
    """An Excel file. Columns as title and type; a text is never read as a formula."""
    book = Workbook(write_only=True)
    sheet = book.create_sheet("Données")
    sheet.freeze_panes = "A2"
    for i, (title, _) in enumerate(columns, 1):
        sheet.column_dimensions[get_column_letter(i)].width = max(12, min(40, len(title) + 4))
    sheet.append([_heading(sheet, title) for title, _ in columns])
    for row in rows:
        sheet.append([_cell(sheet, v, kind) for v, (_, kind) in zip(row, columns)])
    if notes:
        help_sheet = book.create_sheet("Aide")
        for i, width in enumerate((34, 14, 90)):
            help_sheet.column_dimensions["ABC"[i]].width = width
        for n, line in enumerate(notes):
            help_sheet.append([_heading(help_sheet, v) if n == 0 else _cell(help_sheet, v, "text") for v in line])
    out = io.BytesIO()
    book.save(out)
    return Response(out.getvalue(), media_type=XLSX, headers={"Content-Disposition": f"attachment; filename={name}.xlsx"})


def _heading(sheet, title: str):
    cell = WriteOnlyCell(sheet, value=title)
    cell.font, cell.fill, cell.alignment = Font(bold=True), PatternFill("solid", fgColor="E8EDF5"), Alignment(vertical="center")
    return cell


def _cell(sheet, value, kind: str):
    if value is None or value == "":
        return None
    if kind == "date" and isinstance(value, str):
        value = datetime.strptime(value[:10], "%Y-%m-%d").date()
    elif kind in ("money", "number", "integer") and isinstance(value, str):
        value = float(value)
    elif kind not in FORMATS or not isinstance(value, (int, float, date)):
        value = "".join(c for c in str(value) if c >= " " or c in "\n\t")[:32_000]
    cell = WriteOnlyCell(sheet, value=value)
    if isinstance(value, str):
        cell.data_type = "s"
    elif kind in FORMATS:
        cell.number_format = FORMATS[kind]
    return cell
