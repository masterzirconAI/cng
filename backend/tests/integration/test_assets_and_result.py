"""Fixed assets, and what becomes of the result of a closed year."""
import pytest

from .conftest import execute
from .test_accounting import TODAY, Ledger

Y = TODAY.year - 1


@pytest.fixture
def books(company):
    return Ledger(company("accountant"), company.entity)


def asset(books, status=201, id=None, **kw):
    body = {"entity_id": books.entity, "name": "Camion", "account": "218200", "amount": 10000, "in_service_on": f"{Y}-07-01", "years": 3} | kw
    return books("PUT" if id else "POST", "/assets" + (f"/{id}" if id else ""), body, status=status)


def test_depreciation_of_a_year(books):
    year, after = books.year(Y), books.year(Y + 1)
    truck = asset(books)["id"]
    asset(books, name="Écran", account="218300", amount="999.99", in_service_on=f"{Y}-01-31", years="1.5")
    plan = books("GET", f"/assets/{truck}/plan")["items"]
    assert [p["charge"] for p in plan] == [1666.67, 3333.33, 3333.33, 1666.67] and plan[-1]["net"] == 0 and plan[-1]["ends_on"] == f"{Y + 3}-12-31"
    found = books("GET", f"/fiscal-years/{year}/assets")
    assert {i["name"]: (i["before"], i["charge"], i["net"]) for i in found["items"]} == {"Camion": (0, 1666.67, 8333.33), "Écran": (0, 612.96, 387.03)} and found["entry"] is None

    entry = books("POST", f"/fiscal-years/{year}/depreciation")["id"]
    assert books.balance(year, "with_drafts=true") == {"281820": -1666.67, "281830": -612.96, "681000": 2279.63}
    books("POST", f"/fiscal-years/{year}/depreciation", status=422)
    assert books("GET", f"/fiscal-years/{year}/assets")["entry"] == {"id": entry, "status": "draft"}
    asset(books, 422, truck, amount=12000)
    asset(books, 204, truck, name="Camion blanc")
    books("DELETE", f"/assets/{truck}", status=422)
    # Its draft is deleted: everything can change again. Once posted, it is cancelled instead.
    books("DELETE", f"/entries/{entry}", status=204)
    asset(books, 204, truck, name="Camion blanc", amount=12000)
    entry = books("POST", f"/fiscal-years/{year}/depreciation")["id"]
    books.post(year)
    books("POST", f"/entries/{entry}/reverse", {"date": f"{Y}-12-31"})
    assert books("GET", f"/fiscal-years/{year}/assets")["entry"] is None
    books("POST", f"/fiscal-years/{year}/depreciation")
    assert {i["name"]: i["charge"] for i in books("GET", f"/fiscal-years/{after}/assets")["items"]} == {"Camion blanc": 4000, "Écran": 387.03}


def test_an_asset_leaves(books):
    year = books.year(Y)
    truck = asset(books, in_service_on=f"{Y}-01-01", years=4)["id"]
    books("POST", f"/assets/{truck}/disposal", {"date": f"{Y - 1}-12-31"}, status=422)
    entry = books("POST", f"/assets/{truck}/disposal", {"date": f"{Y}-06-30"})["id"]
    assert books.balance(year, "with_drafts=true") == {"218200": -10000, "281820": 0, "657000": 8750, "681000": 1250}
    [seen] = books("GET", f"/fiscal-years/{year}/assets")["items"]
    assert seen["net"] == 0 and seen["charge"] == 1250 and seen["disposed_on"] == f"{Y}-06-30"
    books("POST", f"/fiscal-years/{year}/depreciation", status=422)  # nothing left
    books("POST", f"/assets/{truck}/disposal", {"date": f"{Y}-06-30"}, status=422)
    books("DELETE", f"/entries/{entry}", status=204)
    assert books("GET", f"/fiscal-years/{year}/assets")["items"][0]["disposed_on"] is None

    entry = books("POST", f"/assets/{truck}/disposal", {"date": f"{Y}-06-30"})["id"]
    books.post(year)
    undo = books("POST", f"/entries/{entry}/reverse", {"date": f"{Y}-12-31"})["id"]
    assert books("GET", f"/fiscal-years/{year}/assets")["items"][0]["disposed_on"] is None
    books("DELETE", f"/entries/{undo}", status=204)
    assert books("GET", f"/fiscal-years/{year}/assets")["items"][0]["disposed_on"] == f"{Y}-06-30"


@pytest.mark.parametrize("wrong", [{"account": "512000"}, {"account": "211000"}, {"account": "218900"}, {"years": 0}, {"amount": 0}])
def test_wrong_assets(books, wrong):
    asset(books, 422, **wrong)


def closed(books, *lines):
    year = books.year(Y)
    books.entry(lines, f"{Y}-03-01")
    books.post(year)
    return year, books("POST", f"/fiscal-years/{year}/close", status=200)["next_year_id"]


def test_a_profit_is_shared(books):
    year, after = closed(books, ("512000", 30000, 0), ("101000", 0, 15000), ("119000", 2000, 0), ("706000", 0, 17000))
    books("GET", f"/fiscal-years/{after}/result", status=422)  # still open
    found = books("GET", f"/fiscal-years/{year}/result")
    assert (found["result"], found["carried"], found["legal_minimum"], found["available"], found["entry"]) == (17000, -2000, 750, 15000, None)
    body = {"date": f"{Y + 1}-01-01", "legal_reserve": 750, "other_reserves": 250, "dividends": 4000}
    books("POST", f"/fiscal-years/{year}/result", body | {"dividends": 14000.01}, status=422)
    books("POST", f"/fiscal-years/{year}/result", body | {"date": f"{Y}-12-31"}, status=422)
    entry = books("POST", f"/fiscal-years/{year}/result", body)["id"]
    balance = books.balance(after, "with_drafts=true")
    assert {k: balance.get(k, 0) for k in ("106100", "106800", "110000", "119000", "120000", "457000")} == {"106100": -750, "106800": -250, "110000": -10000, "119000": 0, "120000": 0, "457000": -4000}
    assert books("GET", f"/fiscal-years/{year}/result")["entry"]["id"] == entry
    books("POST", f"/fiscal-years/{year}/result", body, status=422)


def test_a_loss_is_carried(books):
    year, after = closed(books, ("512000", 7000, 0), ("101000", 0, 9000), ("110000", 0, 500), ("622000" if "622000" in books.setup()[1] else "681000", 2500, 0))
    found = books("GET", f"/fiscal-years/{year}/result")
    assert (found["result"], found["carried"], found["legal_minimum"], found["available"]) == (-2500, 500, 0, 0)
    books("POST", f"/fiscal-years/{year}/result", {"date": f"{Y + 1}-01-01"})
    balance = books.balance(after, "with_drafts=true")
    assert balance["119000"] == 2000 and balance["110000"] == 0 and balance["129000"] == 0


def test_rights(books, company):
    year = books.year(Y)
    truck = asset(books)["id"]
    other = Ledger(company("employee"), company.entity)
    other("GET", f"/fiscal-years/{year}/assets", status=403)
    other("GET", f"/assets/{truck}/plan", status=403)
    other("POST", f"/assets/{truck}/disposal", {"date": f"{Y}-08-01"}, status=403)
    assert execute("select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname in ('finance', 'reports') and c.relkind = 'r' and not c.relrowsecurity") == 0
