"""The French audit file (fichier des écritures comptables): 18 columns, tabs, dates as AAAAMMJJ and decimal commas."""

COLUMNS = ("JournalCode", "JournalLib", "EcritureNum", "EcritureDate", "CompteNum", "CompteLib", "CompAuxNum", "CompAuxLib", "PieceRef", "PieceDate",
           "EcritureLib", "Debit", "Credit", "EcritureLet", "DateLet", "ValidDate", "Montantdevise", "Idevise")
DATES = {3, 9, 14, 15}
AMOUNTS = {11, 12}


def _field(index: int, value) -> str:
    if value is None:
        return ""
    if index in DATES:
        return value.replace("-", "")
    if index in AMOUNTS:
        return value.replace(".", ",")
    return " ".join(str(value).split())  # no tab or line break inside a field


def render(lines: list[list]) -> str:
    rows = [COLUMNS] + [[_field(i, v) for i, v in enumerate([*line, None, None])] for line in lines]
    return "".join("\t".join(row) + "\r\n" for row in rows)
