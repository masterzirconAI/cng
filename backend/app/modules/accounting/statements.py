"""Balance sheet and income statement (bilan, compte de résultat), from the balances of the accounts.

The headings follow the base model of the French chart of accounts, as changed by ANC regulation 2022-06:
no more transferred charges (791), and disposals of assets in 657 and 757. An accountant must review the result.
"""
from decimal import Decimal
from io import BytesIO

from reportlab.lib.pagesizes import A4
from reportlab.lib.units import mm
from reportlab.platypus import PageBreak, Paragraph, SimpleDocTemplate, Spacer, Table, TableStyle

from ..billing.pdf import BODY, BOLD, FONT, GREY, RIGHT, RULE, SMALL, TITLE, block, day, number

ZERO = Decimal(0)

# (heading, prefixes of the accounts, prefixes of their depreciation). The longest prefix wins.
ASSETS = [
    ("Actif immobilisé", [
        ("Frais d'établissement", "201", "2801"),
        ("Frais de développement", "203", "2803 2903"),
        ("Concessions, brevets, licences, logiciels", "205", "2805 2905"),
        ("Fonds commercial", "206 207", "2806 2807 2906 2907"),
        ("Autres immobilisations incorporelles", "20 232 237", "280 290 2932"),
        ("Terrains", "211 212", "2811 2812 2911 2912"),
        ("Constructions", "213 214", "2813 2814 2913 2914"),
        ("Installations techniques, matériel et outillage", "215", "2815 2915"),
        ("Autres immobilisations corporelles", "21 22", "28 29"),
        ("Immobilisations corporelles en cours, avances et acomptes", "23", "293"),
        ("Participations et créances rattachées", "26", "296"),
        ("Autres immobilisations financières", "27", "297"),
    ]),
    ("Actif circulant", [
        ("Matières premières et approvisionnements", "31 32", "391 392"),
        ("En-cours de production", "33 34", "393 394"),
        ("Produits finis", "35 36", "395"),
        ("Marchandises", "37 38", "397 39"),
        ("Avances et acomptes versés sur commandes", "4091", ""),
        ("Clients et comptes rattachés", "41", "491"),
        ("Autres créances", "4", "49"),
        ("Capital appelé, non versé", "4562", ""),
        ("Valeurs mobilières de placement", "50", "59"),
        ("Disponibilités", "5", ""),
        ("Charges constatées d'avance", "486", ""),
    ]),
    ("Comptes de régularisation", [
        ("Frais d'émission d'emprunt à étaler", "481", ""),
        ("Primes de remboursement des emprunts", "169", ""),
        ("Écarts de conversion actif", "476", ""),
    ]),
]
LIABILITIES = [
    ("Capitaux propres", [
        ("Capital", "10"), ("Capital souscrit non appelé", "109"), ("Primes d'émission, de fusion, d'apport", "104"), ("Écarts de réévaluation", "105"),
        ("Réserve légale", "1061"), ("Réserves statutaires ou contractuelles", "1063"), ("Réserves réglementées", "1062 1064"), ("Autres réserves", "106"),
        ("Report à nouveau et résultats à affecter", "11 12"), ("Résultat de l'exercice", ""), ("Subventions d'investissement", "13"), ("Provisions réglementées", "14"),
    ]),
    ("Autres fonds propres", [("Titres participatifs et avances conditionnées", "1671 1674")]),
    ("Provisions", [("Provisions pour risques", "151"), ("Provisions pour charges", "15")]),
    ("Dettes", [
        ("Emprunts obligataires", "161 163"), ("Emprunts et dettes auprès des établissements de crédit", "164 5"),
        ("Emprunts et dettes financières divers", "16 17 18 45"), ("Avances et acomptes reçus sur commandes", "419"), ("Dettes fournisseurs et comptes rattachés", "40"),
        ("Dettes fiscales et sociales", "42 43 44"), ("Dettes sur immobilisations et comptes rattachés", "404 405"), ("Autres dettes", "4"), ("Produits constatés d'avance", "487"),
    ]),
    ("Comptes de régularisation", [("Écarts de conversion passif", "477")]),
]
INCOME = [
    ("Produits d'exploitation", 1, [
        ("Ventes de marchandises", "707 7097"), ("Production vendue de biens", "701 702 703 7091 7092 7093"), ("Production vendue de services", "70"),
        ("Production stockée", "71"), ("Production immobilisée", "72"), ("Subventions", "74"), ("Reprises sur amortissements, dépréciations et provisions", "781"),
        ("Produits des cessions d'immobilisations", "757"), ("Autres produits", "75"),
    ]),
    ("Charges d'exploitation", -1, [
        ("Achats de marchandises", "607 6097"), ("Variation de stock de marchandises", "6037"), ("Achats de matières premières et autres approvisionnements", "601 602 6091 6092"),
        ("Variation de stock de matières premières et approvisionnements", "603"), ("Autres achats et charges externes", "60 61 62"), ("Impôts, taxes et versements assimilés", "63"),
        ("Salaires", "64"), ("Cotisations sociales", "645 646 647"), ("Dotations aux amortissements, dépréciations et provisions", "681"),
        ("Valeurs comptables des immobilisations cédées", "657"), ("Autres charges", "65"),
    ]),
    ("Produits financiers", 1, [("Produits financiers", "76"), ("Reprises sur dépréciations et provisions financières", "786")]),
    ("Charges financières", -1, [("Intérêts et autres charges financières", "66"), ("Dotations financières", "686")]),
    ("Produits exceptionnels", 1, [("Produits exceptionnels", "77"), ("Reprises exceptionnelles", "787")]),
    ("Charges exceptionnelles", -1, [("Charges exceptionnelles", "67"), ("Dotations exceptionnelles", "687")]),
    ("Participation et impôts", -1, [("Participation des salariés", "691"), ("Impôts sur les bénéfices", "69")]),
]


def _index(*groups) -> dict[str, object]:
    return {prefix: target for target, prefixes in groups for prefix in prefixes.split()}


def _find(index: dict[str, object], code: str):
    return next((index[code[:n]] for n in range(len(code), 0, -1) if code[:n] in index), None)


_GROSS = _index(*(((label, 0), gross) for _, lines in ASSETS for label, gross, _ in lines))
_DEPRECIATION = _index(*(((label, 1), less) for _, lines in ASSETS for label, _, less in lines))
_OWED = _index(*((label, prefixes) for _, lines in LIABILITIES for label, prefixes in lines))
_RESULT = _index(*((label, prefixes) for _, _, lines in INCOME for label, prefixes in lines))


def _place(code: str, balance: Decimal):
    """Where a balance goes: ("asset" | "owed" | "result", heading). Third parties and banks depend on their side."""
    if code[0] in "67":
        heading = _find(_RESULT, code)
        return heading and ("result", heading)
    less = _find(_DEPRECIATION, code)
    if less:
        return "asset", less
    if code[0] in "23" or code.startswith("169") or (code[0] in "45" and balance > 0):
        heading = _find(_GROSS, code)
        return heading and ("asset", heading)
    heading = _find(_OWED, code)
    return heading and ("owed", heading)


def _totals(balances) -> tuple[dict, list[str]]:
    totals, unplaced = {}, []
    result = ZERO
    for code, value in balances:
        balance = Decimal(str(value))
        if code[0] in "67":
            result -= balance
        place = _place(code, balance)
        if place:
            totals[place] = totals.get(place, ZERO) + (balance if place[0] == "asset" else -balance)
        else:
            unplaced.append(code)
    totals["owed", "Résultat de l'exercice"] = result
    return totals, sorted(set(unplaced))


def build(data: dict) -> dict:
    now, unplaced = _totals(data["balances"])
    before = _totals(data["previous"])[0] if data["previous"] is not None else None

    def pick(totals, *key):
        return None if totals is None else totals.get(key, ZERO)

    def add(rows, *names):
        return {n: None if any(r[n] is None for r in rows) else sum((r[n] for r in rows), ZERO) for n in names}

    def section(rows, title, lines, names):
        """Headings without any amount are left out."""
        if any(r[n] for r in lines for n in names):
            rows += [{"kind": "section", "label": title}, *(r for r in lines if any(r[n] for n in names)), {"kind": "subtotal", "label": f"Total : {title[0].lower()}{title[1:]}", **add(lines, *names)}]

    assets, every = [], []
    for title, lines in ASSETS:
        found = []
        for label, *_ in lines:
            gross, less = pick(now, "asset", (label, 0)), -pick(now, "asset", (label, 1))
            old = None if before is None else pick(before, "asset", (label, 0)) + pick(before, "asset", (label, 1))
            found.append({"kind": "line", "label": label, "gross": gross, "depreciation": less, "amount": gross - less, "previous": old})
        section(assets, title, found, ("gross", "depreciation", "amount", "previous"))
        every += found
    assets.append({"kind": "total", "label": "Total de l'actif", **add(every, "gross", "depreciation", "amount", "previous")})

    owed, every = [], []
    for title, lines in LIABILITIES:
        found = [{"kind": "line", "label": label, "amount": pick(now, "owed", label), "previous": pick(before, "owed", label)} for label, _ in lines]
        section(owed, title, found, ("amount", "previous"))
        every += found
    owed.append({"kind": "total", "label": "Total du passif", **add(every, "amount", "previous")})

    income, sums = [], {}
    for title, sign, lines in INCOME:
        found = [{"kind": "line", "label": label, "amount": sign * pick(now, "result", label), "previous": before and sign * pick(before, "result", label)} for label, _ in lines]
        section(income, title, found, ("amount", "previous"))
        sums[title] = add(found, "amount", "previous")
        if title in STEPS:
            label, titles = STEPS[title]
            income.append({"kind": "total", "label": label, **{n: None if sums[titles[0]][n] is None else sum((s * sums[t][n] for t, s in zip(titles, SIGNS, strict=False)), ZERO) for n in ("amount", "previous")}})
    return {
        **{k: data[k] for k in ("code", "starts_on", "ends_on", "closed", "company", "siren", "drafts")}, "has_previous": before is not None,
        "assets": assets, "liabilities": owed, "income": income, "unplaced": unplaced, "balanced": assets[-1]["amount"] == owed[-1]["amount"],
        "waiting": sum((abs(Decimal(str(v))) for c, v in data["balances"] if c.startswith("47") and c[:3] not in ("476", "477")), ZERO),
    }


SIGNS = (1, -1, 1, -1, 1, -1, -1)
_ORDER = [title for title, _, _ in INCOME]
STEPS = {
    "Charges d'exploitation": ("Résultat d'exploitation", _ORDER[:2]), "Charges financières": ("Résultat courant avant impôts", _ORDER[:4]),
    "Charges exceptionnelles": ("Résultat avant participation et impôts", _ORDER[:6]), "Participation et impôts": ("Bénéfice ou perte", _ORDER),
}


def render(statements: dict) -> bytes:
    names = {"gross": "Brut", "depreciation": "Amort. et dépréc.", "amount": "Net", "previous": "Exercice précédent"}

    def table(rows, columns):
        columns = [c for c in columns if c != "previous" or statements["has_previous"]]
        cells = [[block("", style=SMALL), *(block(names[c] if len(columns) > 2 or c != "amount" else "Exercice", style=RIGHT) for c in columns)]]
        style = [("LINEBELOW", (0, 0), (-1, -1), 0.4, RULE), ("VALIGN", (0, 0), (-1, -1), "TOP"), ("TOPPADDING", (0, 0), (-1, -1), 3), ("BOTTOMPADDING", (0, 0), (-1, -1), 3)]
        for n, row in enumerate(rows, 1):
            strong = row["kind"] != "line"
            text = Paragraph(row["label"].replace("&", "&amp;"), BODY.clone("bold", fontName=BOLD) if strong else BODY)
            cells.append([text, *("" if row["kind"] == "section" else Paragraph(number(row[c]), RIGHT.clone("cell", fontName=BOLD if strong else FONT)) for c in columns)])
            if row["kind"] == "total":
                style.append(("BACKGROUND", (0, n), (-1, n), "#f1f4fa"))
        width = 27 * mm
        made = Table(cells, colWidths=[174 * mm - width * len(columns)] + [width] * len(columns), repeatRows=1)
        made.setStyle(TableStyle(style))
        return made

    period = f'Exercice du {day(statements["starts_on"])} au {day(statements["ends_on"])}, en euros'
    warning = [] if statements["closed"] and not statements["drafts"] else [block("Document provisoire : l'exercice n'est pas clos.", style=SMALL)]
    identity = [block(statements["company"] + (f' · SIREN {statements["siren"]}' if statements["siren"] else ""), period), *warning, Spacer(1, 4 * mm)]

    def footer(canvas, pdf):
        canvas.setFont(FONT, 8)
        canvas.setFillColor(GREY)
        canvas.drawRightString(A4[0] - pdf.rightMargin, 12 * mm, f'{statements["company"]} · {statements["code"]} · page {pdf.page}')

    story = []
    for title, rows, columns in (("Bilan : actif", statements["assets"], ("gross", "depreciation", "amount", "previous")),
                                 ("Bilan : passif", statements["liabilities"], ("amount", "previous")), ("Compte de résultat", statements["income"], ("amount", "previous"))):
        story += [Paragraph(title, TITLE), Spacer(1, 3 * mm), *identity, table(rows, columns), PageBreak()]
    output = BytesIO()
    SimpleDocTemplate(output, pagesize=A4, leftMargin=18 * mm, rightMargin=18 * mm, topMargin=16 * mm, bottomMargin=20 * mm,
                      title=f'Comptes annuels {statements["code"]}', author=statements["company"]).build(story[:-1], onFirstPage=footer, onLaterPages=footer)
    return output.getvalue()
