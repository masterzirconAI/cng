"""Bank statements in the formats of the banks."""
from datetime import date
from decimal import Decimal

import pytest

from app.modules.accounting.bank_files import UnreadableStatement, parse

OFX = """OFXHEADER:100
DATA:OFXSGML
<OFX><BANKMSGSRSV1><STMTTRNRS><STMTRS><CURDEF>EUR
<BANKACCTFROM><BANKID>30004<ACCTID>00012345678<ACCTTYPE>CHECKING</BANKACCTFROM>
<BANKTRANLIST><DTSTART>20260101
<STMTTRN><TRNTYPE>DEBIT<DTPOSTED>20260105120000<TRNAMT>-12,50<FITID>A1<NAME>FRAIS &amp; COMMISSIONS<MEMO>JANVIER</STMTTRN>
<STMTTRN><TRNTYPE>CREDIT<DTPOSTED>20260106<TRNAMT>+1200.00<FITID>A2<NAME>VIR CLIENT</STMTTRN>
</BANKTRANLIST><LEDGERBAL><BALAMT>1187.50<DTASOF>20260131</LEDGERBAL><AVAILBAL><BALAMT>1<DTASOF>20260131</AVAILBAL></STMTRS></STMTTRNRS></BANKMSGSRSV1></OFX>"""

CAMT = """<?xml version="1.0" encoding="UTF-8"?><Document xmlns="urn:iso:std:iso:20022:tech:xsd:camt.053.001.02"><BkToCstmrStmt><Stmt>
<Acct><Id><IBAN>FR7630006000011234567890189</IBAN></Id></Acct>
<Bal><Tp><CdOrPrtry><Cd>OPBD</Cd></CdOrPrtry></Tp><Amt Ccy="EUR">5</Amt><CdtDbtInd>CRDT</CdtDbtInd><Dt><Dt>2026-01-01</Dt></Dt></Bal>
<Bal><Tp><CdOrPrtry><Cd>CLBD</Cd></CdOrPrtry></Tp><Amt Ccy="EUR">95.10</Amt><CdtDbtInd>DBIT</CdtDbtInd><Dt><Dt>2026-01-31</Dt></Dt></Bal>
<Ntry><Amt Ccy="EUR">100.10</Amt><CdtDbtInd>DBIT</CdtDbtInd><Sts>BOOK</Sts><BookgDt><Dt>2026-01-10</Dt></BookgDt><AcctSvcrRef>R1</AcctSvcrRef>
<NtryDtls><TxDtls><RltdPties><Cdtr><Nm>EDF</Nm></Cdtr></RltdPties><RmtInf><Ustrd>Facture 77</Ustrd></RmtInf></TxDtls></NtryDtls></Ntry>
<Ntry><Amt Ccy="EUR">9</Amt><CdtDbtInd>CRDT</CdtDbtInd><Sts>PDNG</Sts><BookgDt><Dt>2026-01-11</Dt></BookgDt></Ntry>
</Stmt></BkToCstmrStmt></Document>"""


def lines(text, encoding="utf-8"):
    return [(x["date"], x["label"], x["amount"]) for x in parse(text.encode(encoding)).lines]


def test_ofx():
    found = parse(OFX.encode("cp1252"))
    assert [(x["date"], x["label"], x["amount"]) for x in found.lines] == [
        (date(2026, 1, 5), "FRAIS & COMMISSIONS JANVIER", Decimal("-12.50")), (date(2026, 1, 6), "VIR CLIENT", Decimal(1200))]
    assert (found.iban, found.balance, found.balance_on) == ("00012345678", Decimal("1187.50"), date(2026, 1, 31))
    with pytest.raises(UnreadableStatement, match="plusieurs comptes"):
        parse((OFX + OFX).encode())


def test_camt():
    found = parse(CAMT.encode())
    assert [(x["date"], x["label"], x["amount"]) for x in found.lines] == [(date(2026, 1, 10), "EDF Facture 77", Decimal("-100.10"))]
    assert (found.iban, found.balance, found.balance_on) == ("FR7630006000011234567890189", Decimal("-95.10"), date(2026, 1, 31))
    entity = '<!DOCTYPE x [<!ENTITY e SYSTEM "file:///etc/passwd">]>'
    assert "root:" not in str(parse(CAMT.replace("?><Doc", f"?>{entity}<Doc").replace("Facture 77", "&e;").encode()).lines)


def test_csv_of_several_banks():
    amounts = [(date(2026, 1, 5), "Loyer", Decimal("-1234.56")), (date(2026, 1, 6), "Virement", Decimal("20.5"))]
    assert lines("Date;Libellé;Montant\n05/01/2026;Loyer;-1 234,56\n06/01/2026;Virement;20,5\n", "cp1252") == amounts
    assert lines('Compte 123;Solde 5\n\nDate opération;Date valeur;Libellé;Débit;Crédit\n05/01/26;05/01/26;Loyer;1.234,56;\n06/01/26;;Virement;;20,50\n;;Total;1;2\n') == amounts
    assert lines('"Date","Description","Amount"\n"2026-01-05","Loyer","-1,234.56"\n"2026-01-06","Virement","20.50"\n') == amounts
    assert lines("Date\tLibellé simplifié\tLibellé opération\tMontant\n05/01/2026\tLoyer\tJanvier\t-3\n") == [(date(2026, 1, 5), "Loyer Janvier", Decimal(-3))]


def test_equal_operations_are_kept_and_recognised():
    text = b"Date;Libelle;Montant\n05/01/2026;Cafe;-2\n05/01/2026;Cafe;-2\n"
    first, again = ([x["fingerprint"] for x in parse(text).lines] for _ in range(2))
    assert len(set(first)) == 2 and first == again


@pytest.mark.parametrize(("content", "message"), [
    (b"", "Format non reconnu"), (b"%PDF-1.7", "Format non reconnu"), (b"Date;Libelle;Montant\n", "Aucune"), (b"Date;Libelle;Montant\n05/01/2026;x;douze\n", "Ligne 2"),
    (b"Date;Libelle;Montant\n\n32/01/2026;x;1\n", "Ligne 3"), (b'<?xml version="1.0"?><Document xmlns="camt.053">', "illisible"),
])
def test_unreadable(content, message):
    with pytest.raises(UnreadableStatement, match=message):
        parse(content)
