"""Files that companies bring: check, load, correct and load again. Names, telephone and the search across the data."""
import io
import json
from types import SimpleNamespace

import pytest
from openpyxl import Workbook, load_workbook

from .conftest import CUSTOMER, Api, execute
from .test_crm import enterprise


@pytest.fixture
def office(company, staff):
    """A company with every module, and its administrator on the root and on the billing API."""
    enterprise(company.tenant)
    root = staff("tenant_admin")
    billing = Api(root.http.headers["Authorization"].removeprefix("Bearer "), company.tenant, company.entity)
    return SimpleNamespace(root=root, billing=billing, entity=company.entity, staff=staff)


def send(api, kind, content, name="fichier.csv", status=200, **form):
    data = {k: json.dumps(v) if isinstance(v, (dict, bool)) else v for k, v in form.items()}
    response = api.http.post(f"{api.base}/imports/{kind}", files={"file": (name, content)}, data=data)
    assert response.status_code == status, response.text
    return response.json()


def excel(*rows):
    book, out = Workbook(), io.BytesIO()
    for row in rows:
        book.active.append(row)
    book.save(out)
    return out.getvalue()


def counts(answer):
    return tuple(answer[k] for k in ("created", "updated", "known", "wrong"))


def test_customers_from_a_french_csv(office):
    api = office.root
    content = ("Raison sociale;SIRET;CP;Ville;Pays;Délai de paiement;Inconnue\r\n"
               "Café Zoé;552 100 554 00013;69006;Lyon;France;30 jours;x\r\n"
               "Sans ville;;;;;;\r\n"
               ";;75001;Paris;;;\r\n"
               "Faux SIREN;123456789;;;;;\r\n"
               "Délai trop long;;;;;90;\r\n").encode("cp1252")
    checked = send(api, "customers", content)
    assert counts(checked) == (2, 0, 0, 3)
    assert checked["columns"] == {"name": 0, "siren": 1, "postal_code": 2, "city": 3, "country_code": 4, "payment_terms_days": 5}
    assert [e["line"] for e in checked["errors"]] == [4, 5, 6] and "SIREN" in checked["errors"][1]["message"] and "60 au plus" in checked["errors"][2]["message"]
    assert not office.billing("GET", "/customers")["items"]  # checking keeps nothing

    assert counts(send(api, "customers", content, confirm=True)) == (2, 0, 0, 3)
    zoe = next(c for c in office.billing("GET", "/customers")["items"] if c["name"] == "Café Zoé")
    assert (zoe["siren"], zoe["postal_code"], zoe["country_code"], zoe["payment_terms_days"]) == ("552100554", "69006", "FR", 30)
    assert counts(send(api, "customers", content, confirm=True)) == (0, 0, 2, 3)  # the same file again adds nothing

    change = "Nom;SIREN;Ville;E-mail\nCafé Zoé Lyon;552100554;;zoe@exemple.fr\n".encode()
    assert counts(send(api, "customers", change, confirm=True, update=True)) == (0, 1, 0, 0)
    zoe = next(c for c in office.billing("GET", "/customers")["items"] if c["id"] == zoe["id"])
    assert (zoe["name"], zoe["city"], zoe["email"]) == ("Café Zoé Lyon", "Lyon", "zoe@exemple.fr")  # the empty cell changed nothing
    actions = [e["action"] for e in api("GET", "/audit")["items"]]
    assert "customer.saved" in actions and "data.imported" in actions


def test_excel_numbers_percent_and_columns_chosen_by_hand(office):
    content = excel(["Truc", "Combien", "TVA", "Type"], ["Vis", 12.5, 0.2, "Bien"], ["Conseil", "1 234,50 €", "5,5 %", None], ["Gratuit ?", "beaucoup", 20, "Autre"])
    book = load_workbook(io.BytesIO(content))
    book.active["C2"].number_format = "0%"
    out = io.BytesIO()
    book.save(out)
    content = out.getvalue()
    asked = send(office.root, "products", content, "prix.xlsx")
    assert asked["missing"] == ["Désignation", "Prix unitaire HT"] and asked["sample"][0][:2] == ["Vis", "12.5"]
    send(office.root, "products", content, "prix.xlsx", status=422, confirm=True)
    columns = {"name": 0, "unit_price": 1, "vat_rate": 2, "item_kind": 3}
    done = send(office.root, "products", content, "prix.xlsx", columns=columns, confirm=True)
    assert counts(done) == (2, 0, 0, 1) and "Prix unitaire HT" in done["errors"][0]["message"] and "Nature" in done["errors"][0]["message"]
    assert {(p["name"], p["unit_price"], p["vat_rate"], p["item_kind"]) for p in office.billing("GET", "/products")["items"]} == {("Vis", 12.5, 20, "goods"), ("Conseil", 1234.5, 5.5, "service")}
    send(office.root, "products", content, "prix.xlsx", status=422, columns={"name": 9})
    send(office.root, "products", content, "prix.xlsx", status=422, columns={"id": 0})


def test_suppliers_items_employees_and_leads(office):
    api = office.root
    done = send(api, "suppliers", b"Code;Nom;IBAN;TVA sur paiement\nf1;Durand;FR7630006000011234567890189;oui\nf2;Faux;FR00;non\n", confirm=True)
    assert counts(done) == (1, 0, 0, 1)
    supplier = api("GET", "/suppliers")["items"][0]
    assert supplier["code"] == "F1" and supplier["vat_on_payment"] is True
    assert counts(send(api, "stock_items", "Référence;Désignation;Stock minimum\nVIS;Vis;10\nVIS;Encore;5\n".encode(), confirm=True)) == (1, 0, 1, 0)
    staff = excel(["Matricule", "Prénom", "Nom", "Date d'embauche", "Responsable", "Service"], [1, "Ana", "Un", "01/09/2025", None, None], [2, "Bo", "Deux", None, 1, None], [3, "Cy", "Trois", None, 99, None], [4, "Di", "Quatre", None, None, "Lune"])
    send(api, "employees", staff, "e.xlsx", status=422)  # the entity is missing
    done = send(api, "employees", staff, "e.xlsx", entity_id=office.entity, confirm=True)
    assert counts(done) == (2, 0, 0, 2) and "99" in done["errors"][0]["message"] and "Lune" in done["errors"][1]["message"]
    people = {e["employee_number"]: e for e in api("GET", "/employees")["items"]}
    assert people["1"]["hire_date"] == "2025-09-01" and people["2"]["manager_id"] == people["1"]["id"]
    assert counts(send(api, "leads", b"Societe;Contact;Email\nGarage;Do;do@exemple.fr\nGarage;Do;pas-un-mail\n", confirm=True)) == (1, 0, 0, 1)


def test_out_to_excel_and_back(office):
    api = office.root
    office.billing("POST", "/customers", {**CUSTOMER, "name": "=1+1"})
    for kind in ("customers", "suppliers", "employees"):
        template = load_workbook(io.BytesIO(api("GET", f"/imports/{kind}/template")))
        assert template.sheetnames == ["Données", "Aide"] and template.active.max_row == 2
    content = api("GET", "/imports/customers/xlsx")
    book = load_workbook(io.BytesIO(content))
    assert book.active["A2"].value == "=1+1" and book.active["A2"].data_type in ("s", "inlineStr")  # a text, not a formula
    titles = [c.value for c in book.active[1]]
    book.active.cell(2, titles.index("Ville") + 1).value = "Brest"
    out = io.BytesIO()
    book.save(out)
    # openpyxl writes the name as a formula again: the record is found by its SIREN and keeps its name
    done = send(api, "customers", out.getvalue(), "c.xlsx", columns={"name": titles.index("Ville"), "siren": titles.index("SIREN"), "city": titles.index("Ville")}, update=True, confirm=True)
    assert counts(done) == (0, 1, 0, 0) and office.billing("GET", "/customers")["items"][0]["city"] == "Brest"


def test_refused_files_and_rights(office):
    reader = office.staff("tenant_user")
    for name, content in (("vide.csv", b"Nom\n"), ("abime.xlsx", b"PK\x03\x04abc"), ("ancien.xls", b"\xd0\xcf\x11\xe0" + b"\0" * 50)):
        send(office.root, "customers", content, name, status=422)
    send(office.root, "customers", b"Nom\n" + b"a\n" * 2001, status=422)
    send(reader, "customers", b"Nom\nx\n", status=403)
    reader("GET", "/imports/customers/xlsx", status=403)
    assert reader("GET", "/imports")["items"] == []
    assert {k["code"] for k in office.root("GET", "/imports")["items"]} == {"customers", "products", "suppliers", "stock_items", "employees", "leads"}


def test_two_thousand_lines_in_one_go(office):
    content = "Nom;Ville\n" + "".join(f"Client {i};Lyon\n" for i in range(2000))
    assert counts(send(office.root, "customers", content.encode(), confirm=True)) == (2000, 0, 0, 0)
    assert counts(send(office.root, "customers", content.replace("Lyon", "Brest").encode(), confirm=True, update=True)) == (0, 2000, 0, 0)


def test_profile_and_search(office):
    api = office.root
    me = Api("")
    me.http = api.http
    reader = office.staff("tenant_user")
    me("PUT", "/me/profile", {"full_name": " Ana Lopez ", "phone": "+33 6 12"}, status=204)
    assert me("GET", "/me")["user"]["full_name"] == "Ana Lopez"
    me("PUT", "/me/profile", {"full_name": "Ana", "phone": "<b>"}, status=422)
    assert "Ana Lopez" in {m["name"] for m in api("GET", "/members")["items"]}
    office.billing("POST", "/customers", {**CUSTOMER, "name": "Zébulon"})
    send(api, "employees", "Matricule;Prénom;Nom\n7;Zébu;Martin\n".encode(), entity_id=office.entity, confirm=True)
    assert {f["tab"] for f in api("GET", "/search?q=zébu")["items"]} == {"customers", "employees"}
    assert [f["name"] for f in api("GET", "/search?q=552 100 554")["items"]] == ["Zébulon"]
    assert "employees" not in {f["tab"] for f in reader("GET", "/search?q=zébu")["items"]}
    assert execute("select count(*) from iam.profiles where full_name = 'Ana Lopez'") >= 1
