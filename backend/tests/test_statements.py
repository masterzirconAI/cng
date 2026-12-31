"""Balance sheet and income statement: every account has its heading, and both sides always agree."""
import random
from decimal import Decimal

from app.modules.accounting.statements import build, render

YEAR = {"code": "2026", "starts_on": "2026-01-01", "ends_on": "2026-12-31", "closed": True, "company": "Bois & Fils", "siren": "732829320", "drafts": 0, "previous": None}
BOOKS = [["101000", -10000], ["106100", -500], ["120000", -300], ["164000", -4000], ["205000", 1000], ["280500", -200], ["215000", 6000], ["281500", -1500], ["370000", 800], ["397000", -100],
         ["411000", 2400], ["411000", -100], ["491000", -400], ["401000", -1200], ["401000", 150], ["404000", -600], ["445660", 90], ["445710", -400], ["421000", -700], ["455000", -900],
         ["486000", 60], ["512000", 11000], ["512100", -250], ["707000", -5000], ["706000", -3000], ["607000", 2000], ["603700", -100], ["613000", 900], ["641000", 3000], ["645000", 1100],
         ["681000", 500], ["661000", 90], ["695000", 60], ["671000", 200], ["771000", -100]]


def amounts(rows, key="amount"):
    return {r["label"]: r[key] for r in rows if r["kind"] != "section"}


def test_headings_and_totals():
    assert sum(b for _, b in BOOKS) == 0
    made = build(YEAR | {"balances": BOOKS})
    assets, owed, income = (amounts(made[k]) for k in ("assets", "liabilities", "income"))
    assert made["balanced"] and made["unplaced"] == [] and assets["Total de l'actif"] == owed["Total du passif"]
    assert assets["Concessions, brevets, licences, logiciels"] == 800 and assets["Installations techniques, matériel et outillage"] == 4500
    assert assets["Marchandises"] == 700 and assets["Clients et comptes rattachés"] == 2000 and assets["Autres créances"] == 240 and assets["Disponibilités"] == 11000
    # A customer in credit, a supplier in debit and an overdraft change side.
    assert owed["Autres dettes"] == 100 and owed["Emprunts et dettes auprès des établissements de crédit"] == 4250 and owed["Emprunts et dettes financières divers"] == 900
    assert owed["Dettes fiscales et sociales"] == 1100 and owed["Dettes sur immobilisations et comptes rattachés"] == 600 and owed["Report à nouveau et résultats à affecter"] == 300
    assert income["Résultat d'exploitation"] == 600 and income["Résultat courant avant impôts"] == 510 and income["Résultat avant participation et impôts"] == 410
    assert income["Bénéfice ou perte"] == 350 == owed["Résultat de l'exercice"]


def test_any_books_balance():
    prefixes = ["101", "104", "106", "108", "109", "110", "119", "131", "145", "151", "158", "161", "164", "168", "169", "171", "201", "203", "207", "208", "211", "213", "218", "231", "238", "261",
                "275", "280", "281", "291", "296", "311", "355", "371", "391", "401", "404", "409", "411", "419", "421", "431", "445", "451", "456", "462", "467", "471", "476", "477", "481", "486", "487",
                "495", "503", "512", "519", "531", "590", "601", "603", "609", "621", "635", "641", "649", "651", "657", "666", "675", "686", "687", "691", "695", "701", "709", "713", "721", "741", "757", "758",
                "768", "775", "781", "786", "787"]
    rng = random.Random(4)
    for _ in range(200):
        balances = [[p + "000", str(Decimal(rng.randint(-10**7, 10**7)) / 100)] for p in rng.sample(prefixes, 40)]
        balances.append(["512900", str(-sum(Decimal(b) for _, b in balances))])
        made = build(YEAR | {"balances": balances, "previous": balances})
        assert made["balanced"] and made["unplaced"] == [], balances
        for key in ("assets", "liabilities", "income"):
            assert all(r.get("amount") == r.get("previous") for r in made[key])
        assert made["income"][-1]["amount"] == amounts(made["liabilities"]).get("Résultat de l'exercice", 0)


def test_pdf_and_waiting_accounts():
    made = build(YEAR | {"balances": [["471000", 12], ["512000", -12]], "closed": False})
    assert made["waiting"] == 12 and made["balanced"]
    assert render(made).startswith(b"%PDF") and render(build(YEAR | {"balances": BOOKS, "previous": BOOKS})).startswith(b"%PDF")
    assert render(build(YEAR | {"balances": []})).startswith(b"%PDF")
