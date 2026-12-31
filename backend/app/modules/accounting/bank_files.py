"""Bank statements as banks export them: OFX, CAMT.053 and CSV."""
import csv
import hashlib
import html
import re
from collections import Counter
from dataclasses import dataclass, field
from datetime import date, datetime
from decimal import Decimal, InvalidOperation

from lxml import etree

MAX_LINES = 5000


class UnreadableStatement(ValueError):
    """The message is for the user."""


@dataclass
class Statement:
    lines: list[dict] = field(default_factory=list)
    iban: str = ""
    balance: Decimal | None = None
    balance_on: date | None = None

    def add(self, day: date, label: str, amount: Decimal, reference: str = "") -> None:
        if amount:
            self.lines.append({"date": day, "label": " ".join(label.split())[:300] or "Opération sans libellé", "amount": amount, "reference": reference})


def parse(content: bytes) -> Statement:
    text = _decode(content)
    if re.search(r"<OFX>", text, re.I):
        found = _ofx(text)
    elif b"camt.05" in content[:2000]:
        found = _camt(content)
    else:
        found = _csv(text)
    if not found.lines:
        raise UnreadableStatement("Aucune opération dans ce fichier.")
    if len(found.lines) > MAX_LINES:
        raise UnreadableStatement(f"Ce fichier dépasse {MAX_LINES} opérations. Exportez une période plus courte.")
    # Two equal operations on the same day are both kept; the same file read twice adds nothing.
    seen: Counter = Counter()
    for line in found.lines:
        reference = line.pop("reference")
        key = f"{line['date']}|{line['amount']:.2f}|" + (f"ref {reference}" if reference else line["label"].lower())
        seen[key] += 1
        line["fingerprint"] = hashlib.sha256(f"{key}|{seen[key]}".encode()).hexdigest()
    return found


def _decode(content: bytes) -> str:
    for encoding in ("utf-8-sig", "cp1252"):
        try:
            return content.decode(encoding)
        except UnicodeDecodeError:
            continue
    return content.decode("latin-1")


def amount(text: str) -> Decimal | None:
    """« 1 234,56 », « -12.50 », « 1.234,56 » and « +3 € » are amounts."""
    value = re.sub(r"[\s\u00a0\u202f€]|EUR", "", text).replace("\u2212", "-")
    if not value:
        return None
    if "," in value and "." in value:  # the last one is the decimal mark
        value = value.replace("." if value.rfind(",") > value.rfind(".") else ",", "")
    if not re.fullmatch(r"[+-]?\d+([.,]\d{1,2})?|[+-]?[.,]\d{1,2}", value):
        raise ValueError(text)
    return Decimal(value.replace(",", "."))


def _day(text: str) -> date:
    for pattern in ("%d/%m/%Y", "%Y-%m-%d", "%d-%m-%Y", "%d.%m.%Y", "%d/%m/%y", "%Y%m%d"):
        try:
            return datetime.strptime(text.strip(), pattern).date()
        except ValueError:
            continue
    raise ValueError(text)


def _ofx(text: str) -> Statement:
    """OFX 1 does not close its tags, OFX 2 does: reading up to the next tag suits both."""
    def tag(name: str, block: str) -> str:
        found = re.search(rf"<{name}>([^<\r\n]*)", block, re.I)
        return html.unescape(found[1]).strip() if found else ""

    if len(re.findall(r"<ACCTID>", text.split("<BANKTRANLIST>")[0], re.I)) > 1 or len(re.findall(r"<BANKTRANLIST>", text, re.I)) > 1:
        raise UnreadableStatement("Ce fichier contient plusieurs comptes. Exportez un compte à la fois.")
    found = Statement(iban=re.sub(r"\W", "", tag("ACCTID", text)).upper())
    try:
        for block in re.split(r"<STMTTRN>", text, flags=re.I)[1:]:
            block = re.split(r"</BANKTRANLIST>", block, flags=re.I)[0]
            name, memo = tag("NAME", block), tag("MEMO", block)
            found.add(_day(tag("DTPOSTED", block)[:8]), name if memo in name else f"{name} {memo}", amount(tag("TRNAMT", block)) or Decimal(0), tag("FITID", block))
        ledger = re.search(r"<LEDGERBAL>(.*?)(</LEDGERBAL>|<AVAILBAL>|$)", text, re.I | re.S)
        if ledger and tag("BALAMT", ledger[1]):
            found.balance, found.balance_on = amount(tag("BALAMT", ledger[1])), _day(tag("DTASOF", ledger[1])[:8])
    except ValueError as exc:
        raise UnreadableStatement(f"Une date ou un montant du fichier est illisible : « {str(exc)[:60]} ».") from exc
    return found


def _camt(content: bytes) -> Statement:
    try:
        root = etree.fromstring(content, etree.XMLParser(resolve_entities=False, no_network=True, load_dtd=False, huge_tree=False))
    except (etree.XMLSyntaxError, ValueError) as exc:
        raise UnreadableStatement("Ce fichier XML est illisible.") from exc

    def all_of(node, path):
        return node.xpath("/".join(f"*[local-name()='{part}']" for part in path.split("/")))

    def text(node, path):
        found = all_of(node, path)
        return (found[0].text or "").strip() if found else ""

    accounts = root.xpath("//*[local-name()='Stmt' or local-name()='Rpt' or local-name()='Ntfctn']")
    numbers = {text(a, "Acct/Id/IBAN") or text(a, "Acct/Id/Othr/Id") for a in accounts}
    if len(numbers) > 1:
        raise UnreadableStatement("Ce fichier contient plusieurs comptes. Exportez un compte à la fois.")
    found = Statement(iban=next(iter(numbers), "").upper())
    try:
        for account in accounts:
            for entry in all_of(account, "Ntry"):
                if (text(entry, "Sts/Cd") or text(entry, "Sts")) not in ("BOOK", ""):
                    continue
                sign = -1 if text(entry, "CdtDbtInd") == "DBIT" else 1
                details = all_of(entry, "NtryDtls/TxDtls")
                words = [text(entry, "AddtlNtryInf")]
                if len(details) == 1:
                    other = "RltdPties/Cdtr" if sign < 0 else "RltdPties/Dbtr"
                    words = [text(details[0], f"{other}/Nm") or text(details[0], f"{other}/Pty/Nm"), *(n.text or "" for n in all_of(details[0], "RmtInf/Ustrd")), *words]
                day = text(entry, "BookgDt/Dt") or text(entry, "BookgDt/DtTm")[:10] or text(entry, "ValDt/Dt")
                found.add(_day(day), " ".join(dict.fromkeys(w for w in words if w)), sign * (amount(text(entry, "Amt")) or 0), text(entry, "AcctSvcrRef") or text(entry, "NtryRef"))
            for balance in all_of(account, "Bal"):
                if text(balance, "Tp/CdOrPrtry/Cd") == "CLBD":
                    on = _day(text(balance, "Dt/Dt") or text(balance, "Dt/DtTm")[:10])
                    if found.balance_on is None or on >= found.balance_on:
                        found.balance, found.balance_on = (amount(text(balance, "Amt")) or Decimal(0)) * (-1 if text(balance, "CdtDbtInd") == "DBIT" else 1), on
    except (ValueError, InvalidOperation) as exc:
        raise UnreadableStatement(f"Une date ou un montant du fichier est illisible : « {str(exc)[:60]} ».") from exc
    return found


HEADINGS = {
    "date": r"^date( d.?op.ration| op.ration| comptable| de comptabilisation| op)?$", "label": r"^(libell|intitul|description|op.ration$|nature|label)", "amount": r"^(montant|amount|valeur en)",
    "debit": r"^d.bit", "credit": r"^cr.dit",
}


def _csv(text: str) -> Statement:
    lines = text.splitlines()
    for skipped, line in enumerate(lines[:40]):  # some banks write the account and the balance first
        for separator in ";\t,":
            cells = [c.strip().strip('"').lower() for c in line.split(separator)]
            columns = {name: next((i for i, c in enumerate(cells) if re.search(pattern, c)), None) for name, pattern in HEADINGS.items()}
            if columns["date"] is not None and columns["label"] is not None and (columns["amount"] is not None or None not in (columns["debit"], columns["credit"])):
                return _rows(lines, skipped, separator, columns, cells)
    raise UnreadableStatement("Format non reconnu. Exportez le relevé en OFX, en CAMT.053, ou en CSV avec les colonnes Date, Libellé et Montant (ou Débit et Crédit).")


def _rows(lines: list[str], skipped: int, separator: str, columns: dict, headings: list[str]) -> Statement:
    found = Statement()
    more = next((i for i, c in enumerate(headings) if i != columns["label"] and re.search(HEADINGS["label"], c)), None)
    reader = csv.reader(lines[skipped + 1:], delimiter=separator)
    for row in reader:
        if len(row) <= max(i for i in columns.values() if i is not None) or not row[columns["date"]].strip():
            continue  # an empty line or a total
        try:
            if columns["amount"] is not None:
                value = amount(row[columns["amount"]])
            else:
                debit, credit = amount(row[columns["debit"]]), amount(row[columns["credit"]])
                value = abs(credit) if credit else -abs(debit) if debit else None
            label = row[columns["label"]]
            if more is not None and more < len(row) and row[more].strip() not in label:
                label += " " + row[more]
            found.add(_day(row[columns["date"]]), label, value or Decimal(0))
        except ValueError as exc:
            raise UnreadableStatement(f"Ligne {skipped + 1 + reader.line_num} : date ou montant illisible (« {str(exc)[:60]} »).") from exc
    return found
