"""Mileage and VAT of expenses, calendar of absences, approvals handed over, contracts signed."""
from datetime import date, timedelta

import pytest

from .conftest import execute
from .test_accounting import books  # noqa: F401
from .test_invoice_mails import mails_on  # noqa: F401
from .test_notifications import titles
from .test_people import ask, people, team  # noqa: F401
from .test_purchasing import order, shop  # noqa: F401
from .test_sharing import pdf, shared  # noqa: F401
from .test_signatures import LEA, MAX, room  # noqa: F401
from .test_workflow import circuit, decide, person, waiting

TODAY = date.today()
CAR = {"name": "Clio", "kind": "car", "power": 5}
TRIP = {"expense_date": str(TODAY), "category": "mileage", "description": "Chantier", "distance_km": 100}
MEAL = {"expense_date": str(TODAY), "category": "meal", "description": "Repas", "amount": 30, "submit": True}


def enterprise(tenant):
    execute("update licensing.subscriptions set package_id = (select id from licensing.packages where code = 'ENTERPRISE') where tenant_id = %s", tenant)


@pytest.mark.parametrize("vehicle, distance, amount", [
    (CAR, 4000, 2544), (CAR, 6000, 3537), (CAR, 9000, 4608), ({"kind": "car", "power": 3}, 100, 52.9), ({"kind": "car", "power": 12}, 100, 69.7),
    ({"kind": "motorcycle", "power": 2}, 4000, 1287), ({"kind": "moped", "power": 1}, 7000, 1386), (CAR | {"is_electric": True}, 1000, 763.2)])
def test_the_official_scale(team, vehicle, distance, amount):  # noqa: F811
    car = team.worker("POST", "/expenses/vehicles", {"name": "V"} | vehicle)["id"]
    assert team.worker("GET", f"/expenses/mileage?vehicle_id={car}&expense_date=2026-03-02&distance_km={distance}")["amount"] == amount


def test_a_trip_counts_the_distance_of_the_year(team):  # noqa: F811
    worker = team.worker
    car = worker("POST", "/expenses/vehicles", CAR)["id"]
    first = worker("POST", "/expenses", TRIP | {"vehicle_id": car, "distance_km": 4900, "submit": True})["id"]
    second = worker("POST", "/expenses", TRIP | {"vehicle_id": car, "distance_km": 200, "submit": True, "amount": 9999})["id"]
    found = {x["id"]: x for x in worker("GET", "/expenses")["items"]}
    assert found[first]["amount"] == 3116.4 and found[second]["amount"] == 99.3  # (5100 x 0.357 + 1395) - 4900 x 0.636
    assert found[second]["vehicle"] == "Clio, 5 CV"
    other_year = worker("POST", "/expenses", TRIP | {"vehicle_id": car, "expense_date": f"{TODAY.year - 1}-12-31"})["id"]
    assert next(x for x in worker("GET", "/expenses")["items"] if x["id"] == other_year)["amount"] == 63.6
    # What was paid keeps its meaning.
    worker("PUT", f"/expenses/vehicles/{car}", CAR | {"power": 7}, 422)
    worker("PUT", f"/expenses/vehicles/{car}", CAR | {"is_active": False}, 204)
    for wrong in ({}, {"vehicle_id": car, "distance_km": 0}, {"vehicle_id": car, "distance_km": 10, "vat_amount": 1}):
        worker("POST", "/expenses", {k: v for k, v in TRIP.items() if k != "distance_km"} | wrong, 422)
    team.boss("POST", "/expenses", TRIP | {"vehicle_id": car}, 404)  # not theirs
    team.admin("PUT", "/settings/expenses.mileage_rate", {"value": 0.5}, 204)
    assert worker("GET", f"/expenses/mileage?vehicle_id={car}&expense_date=2026-03-02&distance_km=100")["amount"] == 50


def test_the_vat_of_expenses_reaches_the_ledger(books, staff):  # noqa: F811
    worker, boss = staff("employee"), staff("tenant_admin")
    boss("POST", "/employees", {"entity_id": books.entity, "employee_number": "1", "first_name": "Ana", "last_name": "B", "user_id": worker.user})
    worker("POST", "/expenses", MEAL | {"vat_amount": 6}, 422)
    for category in ("transport", "lodging"):
        worker("POST", "/expenses", MEAL | {"category": category, "vat_amount": 1}, 422)
    for values in ({"vat_amount": 3}, {"category": "fuel", "amount": 60, "vat_amount": 10}, {"category": "toll", "amount": 12, "vat_amount": 2}):
        id = worker("POST", "/expenses", MEAL | values)["id"]
        boss("POST", f"/expenses/{id}/decision", {"approved": True}, 204)
    assert sorted(x["recovered_vat"] for x in boss("GET", "/expenses")["items"]) == [2, 3, 8]
    year = books.year()
    assert books("POST", "/import", {"entity_id": books.entity}, status=200)["created"] == 3
    books.post(year)
    assert books.balance(year) == {"428600": -102, "445660": 13, "606000": 52, "625100": 10, "625700": 27}


def test_the_calendar_hides_the_reason_from_colleagues(team):  # noqa: F811
    other = team.account("employee")
    team.employee(other, manager_id=team.boss_id)
    stranger = team.account("employee")
    team.employee(stranger)
    accepted = ask(team.worker, "2027-07-05", "2027-07-09", code="CSS")
    team.boss("POST", f"/leave/requests/{accepted}/decision", {"approved": True}, 204)
    ask(team.worker, "2027-07-19", "2027-07-20", code="CSS")

    def seen(api, month="2027-07-15"):
        data = api("GET", f"/leave/calendar?month={month}")
        return next(([(a["status"], a["type"]) for a in p["absences"]] for p in data["people"] if p["id"] == team.worker_id), None)
    both = [("approved", "Congé sans solde"), ("submitted", "Congé sans solde")]
    assert seen(team.boss) == seen(team.worker) == seen(team.hr) == both
    assert seen(other) == [("approved", None)] and seen(stranger) is None and seen(team.boss, "2027-08-01") == []
    assert team.boss("GET", "/leave/calendar?month=2027-07-01")["holidays"] == ["2027-07-14"]
    team.admin("PUT", "/settings/leave.team_calendar", {"value": False}, 204)
    assert seen(other) is None and seen(team.boss) == both


def stand_in(api, to, status=201, days=(0, 7), **values):
    return api("POST", "/approvals/delegations", {"to_user_id": to.user, "starts_on": str(TODAY + timedelta(days[0])), "ends_on": str(TODAY + timedelta(days[1]))} | values, status).get("id")


def test_someone_decides_for_an_absent_manager(team):  # noqa: F811
    enterprise(team.company.tenant)
    other = team.account("employee")
    team.employee(other, manager_id=team.boss_id)
    expense = team.worker("POST", "/expenses", MEAL)["id"]
    path = f"/expenses/{expense}/decision"
    other("POST", path, {"approved": True}, 403)
    id = stand_in(team.boss, other)
    assert titles(other)[0].endswith("pour les validations")
    stand_in(team.boss, team.worker, 422)  # one at a time
    stand_in(team.worker, other, 403, from_user_id=team.boss.user)
    stand_in(team.boss, team.boss, 422, days=(20, 21))
    own = other("POST", "/expenses", MEAL)["id"]
    assert [x["can_decide"] for x in other("GET", "/expenses")["items"] if x["id"] in (own, expense)].count(True) == 1
    other("POST", f"/expenses/{own}/decision", {"approved": True}, 403)
    other("POST", path, {"approved": True}, 204)
    request = ask(team.worker, "2027-07-05", "2027-07-09", code="CSS")
    assert any(t.startswith("Congé") or "congé" in t.lower() for t in titles(other))
    team.worker("DELETE", f"/approvals/delegations/{id}", status=404)
    team.boss("DELETE", f"/approvals/delegations/{id}", status=204)
    assert other("GET", "/leave")["requests"] == []
    other("POST", f"/leave/requests/{request}/decision", {"approved": True}, 403)
    later = stand_in(team.admin, other, days=(3, 4), from_user_id=team.boss.user)
    other("POST", f"/leave/requests/{request}/decision", {"approved": True}, 403)
    assert [d["id"] for d in team.boss("GET", "/approvals/delegations")["items"]] == [later]


def test_a_circuit_reaches_the_replacement(shop):  # noqa: F811
    boss, helper = shop.account("tenant_admin"), shop.account("procurement_manager")
    circuit(shop.admin, person(boss))
    stand_in(boss, helper)
    order(shop, "submitted")
    assert len(waiting(helper)) == 1 and titles(helper)
    request = waiting(helper)[0]
    assert decide(helper, request)["status"] == "approved"
    decided = boss("GET", "/approvals")
    assert decided["waiting"] == []
    done = helper("GET", "/approvals")["decided"][0]["decisions"][0]
    assert done["for"] and done["for"] != done["person"]


def test_purchases_without_a_circuit(shop):  # noqa: F811
    helper, blind = shop.account("employee"), shop.account("employee")
    execute("""with r as (insert into iam.roles (tenant_id, code, name) values (%s, 'reader-' || gen_random_uuid(), 'Consultation des achats') returning id, tenant_id),
        p as (insert into iam.role_permissions (role_id, permission_id) select r.id, x.id from r, iam.permissions x where x.code = 'procurement.read')
        insert into iam.member_roles (tenant_id, membership_id, role_id) select r.tenant_id, m.id, r.id from r join iam.tenant_memberships m on m.tenant_id = r.tenant_id and m.user_id = %s""", shop.tenant, helper.user)
    id = order(shop, "submitted")
    helper("POST", f"/purchase-orders/{id}/decision", {"approved": True}, 403)
    stand_in(shop.admin, helper)
    helper("POST", f"/purchase-orders/{id}/decision", {"approved": True}, 204)
    second = order(shop, "submitted")
    stand_in(shop.manager, blind)
    blind("POST", f"/purchase-orders/{second}/decision", {"approved": True}, 403)


def test_a_contract_is_signed_with_its_file(room):  # noqa: F811
    admin = room.admin
    entity = admin("GET", "/entities")["items"][0]["id"]
    employee = admin("POST", "/employees", {"entity_id": entity, "employee_number": "1", "first_name": "Ana", "last_name": "B"})["id"]
    for status in ("active", "draft"):  # the second one overlaps the first
        contract = admin("POST", "/contracts", {"employee_id": employee, "contract_type": "permanent", "start_date": "2026-01-01", "job_title": "Menuisier"})["id"]
        assert admin.http.put(f"{admin.base}/contracts/{contract}/file", files={"file": ("contrat.pdf", pdf(), "application/pdf")}).status_code == 200
        room.path = f"/documents/{execute('select document_id from hr.employee_contracts where id = %s', contract)}/signatures"
        room.ask(LEA, MAX)
        room.work()
        room.sign(LEA)
        room.work()
        assert execute("select status from hr.employee_contracts where id = %s", contract) == "draft"
        room.sign(MAX)
        room.work()
        assert room.last()["status"] == "completed"
        assert execute("select status from hr.employee_contracts where id = %s", contract) == status
        assert ("à vérifier" in next(t for t in titles(admin) if t.startswith("Contrat signé"))) == (status == "draft")
