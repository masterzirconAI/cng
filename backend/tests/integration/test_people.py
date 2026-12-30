"""Employees, leave, timesheets and expenses."""
from datetime import date, timedelta

import pytest

from .conftest import Api, add_membership, execute

PNG = b"\x89PNG\r\n\x1a\n" + b"0" * 40


class People:
    """A company with an administrator, HR, an accountant, a manager and an employee."""

    def __init__(self, company, sign_up):
        self.company, self.sign_up, self.ids, self.users, self.count = company, sign_up, {}, {}, 0
        self.hr = self.account("hr_manager")
        self.admin, self.accountant = self.account("tenant_admin"), self.account("accountant")

    def account(self, role, entity=None):
        user, token = self.sign_up()
        add_membership(self.company.tenant, user, role, entity)
        api = Api(token)
        api.base, api.user = f"/api/v1/tenants/{self.company.tenant}", user
        return api

    def file(self, **values):
        self.count += 1
        return {"entity_id": self.company.entity, "employee_number": f"M{self.count}", "first_name": "Ana", "last_name": f"N{self.count}", **values}

    def employee(self, api=None, **values):
        return self.hr("POST", "/employees", self.file(user_id=api and api.user, **values))["id"]


@pytest.fixture
def people(company, sign_up):
    return People(company, sign_up)


@pytest.fixture
def team(people):
    """A manager and one of their reports, both with a plain employee role."""
    people.boss, people.worker = people.account("employee"), people.account("employee")
    people.boss_id = people.employee(people.boss)
    people.worker_id = people.employee(people.worker, manager_id=people.boss_id, hire_date="2020-01-01")
    return people


def leave_type(api, code="CP"):
    return next(t["id"] for t in api("GET", "/leave")["types"] if t["code"] == code)


def ask(api, start, end, status=201, code="CP", **values):
    return api("POST", "/leave/requests", {"type_id": leave_type(api, code), "start_date": start, "end_date": end, **values}, status=status).get("id")


def balance(api, code="Congés payés"):
    return next((b["balance"], b["available"]) for b in api("GET", "/leave")["balances"] if b["type"] == code and b["employee_id"] == api("GET", "/leave")["me"])


def test_who_sees_which_employees(team):
    outsider = team.account("employee")
    team.employee(outsider)

    def seen(api):
        return {e["employee_number"] for e in api("GET", "/employees")["items"] if "employee_number" in e}
    assert seen(team.hr) == {"M1", "M2", "M3"} and seen(team.boss) == {"M1", "M2"} and seen(team.worker) == {"M2"}
    assert team.hr("GET", "/employees")["accounts"] and team.boss("GET", "/employees")["accounts"] == []
    team.worker("POST", "/employees", team.file(), status=403)
    team.boss("PUT", f"/employees/{team.worker_id}", team.file(), status=403)


def test_employee_rules(team):
    def save(id, expected, **values):
        return team.hr("PUT", f"/employees/{id}", team.file(**values), status=expected)
    assert "propre responsable" in save(team.boss_id, 422, manager_id=team.worker_id)["detail"]
    save(team.boss_id, 422, manager_id=team.boss_id)
    save(team.boss_id, 422, employee_number="M2")
    save(team.boss_id, 422, user_id=team.worker.user)
    save(team.boss_id, 422, status="terminated")
    save(team.boss_id, 422, hire_date="2026-02-01", termination_date="2026-01-01")
    save(team.boss_id, 422, email="pas-un-email")
    save(team.boss_id, 204, email="", status="terminated", hire_date="2020-01-01", termination_date="2026-01-01")
    save("00000000-0000-0000-0000-000000000000", 404)
    dept = team.hr("POST", "/departments", {"code": "it", "name": "Informatique"})["id"]
    team.hr("POST", "/departments", {"code": "IT", "name": "Autre"}, status=422)
    save(team.boss_id, 204, department_id=dept)
    assert "Informatique" in [e["department"] for e in team.hr("GET", "/employees")["items"]]


def test_hr_of_one_entity(people):
    other = str(execute("insert into core.entities (tenant_id, code, name) values (%s, 'LYON', 'Lyon') returning id", people.company.tenant))
    local = people.account("hr_manager", other)
    paris = people.employee()
    lyon = local("POST", "/employees", people.file(entity_id=other))["id"]
    assert [e["id"] for e in local("GET", "/employees")["items"]] == [lyon]
    local("POST", "/employees", people.file(), status=403)
    local("PUT", f"/employees/{paris}", people.file(entity_id=other), status=403)  # cannot take someone from another entity
    local("PUT", f"/employees/{lyon}", people.file(), status=403)
    local("POST", "/departments", {"code": "X", "name": "X"}, status=403)
    credit = {"type_id": leave_type(local), "days": 5, "reason": "x"}
    local("POST", "/leave/credits", credit, status=403)
    local("POST", "/leave/credits", credit | {"employee_id": paris}, status=403)
    assert local("POST", "/leave/credits", credit | {"employee_id": lyon}) == {"employees": 1}


def test_companies_are_isolated(team, sign_up, platform):
    tenant = platform("POST", "/tenants", {"legal_name": "Autre", "slug": f"autre-{team.worker_id}", "package_code": "MEDIUM"})["id"]
    user, token = sign_up()
    add_membership(tenant, user, "tenant_admin")
    stranger = Api(token)
    for path in ("employees", "leave", "expenses", "timesheets?week=2026-01-05"):
        stranger("GET", f"/tenants/{team.company.tenant}/{path}", status=403)
    entity = str(execute("select id from core.entities where tenant_id = %s", tenant))
    stranger("PUT", f"/tenants/{tenant}/employees/{team.worker_id}", team.file(entity_id=entity), status=404)
    stranger("POST", f"/tenants/{tenant}/employees", team.file(entity_id=entity, manager_id=team.boss_id), status=404)


@pytest.mark.parametrize("start,end,half,days", [
    ("2027-05-03", "2027-05-07", {}, 4),  # Ascension on the 6th
    ("2027-05-14", "2027-05-18", {}, 2),  # Whit Monday on the 17th
    ("2027-03-26", "2027-03-29", {}, 1),  # Easter Monday; Good Friday is worked
    ("2027-07-05", "2027-07-16", {}, 9),  # 14 July
    ("2027-06-07", "2027-06-08", {"starts_at_noon": True}, 1.5),
    ("2027-06-07", "2027-06-07", {"ends_at_noon": True}, 0.5),
])
def test_leave_days(team, start, end, half, days):
    ask(team.worker, start, end, code="CSS", **half)
    assert team.worker("GET", "/leave")["requests"][0]["days"] == days


def test_leave_request_to_decision(team):
    ask(team.worker, "2027-06-07", "2027-06-11", status=422)  # no balance yet
    assert team.hr("POST", "/leave/credits", {"type_id": leave_type(team.hr), "days": 10, "reason": "Acquis"}) == {"employees": 2}
    request = ask(team.worker, "2027-06-07", "2027-06-11")
    assert balance(team.worker) == (10, 5)
    ask(team.worker, "2027-06-11", "2027-06-14", status=422)  # overlap
    ask(team.worker, "2027-06-14", "2027-06-21", status=422)  # 6 days, 5 left
    ask(team.worker, "2027-06-12", "2027-06-13", status=422)  # weekend
    ask(team.worker, "2019-06-10", "2019-06-11", status=422, code="CSS")  # before being hired
    ask(team.worker, "2027-06-11", "2027-06-10", status=422)

    decision = f"/leave/requests/{request}/decision"
    team.worker("POST", decision, {"approved": True}, status=403)
    team.accountant("POST", decision, {"approved": True}, status=403)
    team.boss("POST", decision, {"approved": False}, status=422)  # a refusal needs a reason
    assert team.boss("GET", "/leave")["requests"][0]["can_decide"]
    team.boss("POST", decision, {"approved": True}, status=204)
    team.hr("POST", decision, {"approved": True}, status=422)  # already decided
    assert balance(team.worker) == (5, 5)

    team.worker("POST", f"/leave/requests/{request}/cancel", status=204)
    assert balance(team.worker) == (10, 10)
    refused = ask(team.worker, "2027-06-07", "2027-06-07")
    team.hr("POST", f"/leave/requests/{refused}/decision", {"approved": False, "comment": "Période chargée"}, status=204)
    assert team.worker("GET", "/leave")["requests"][0]["decision_comment"] == "Période chargée"
    assert balance(team.worker) == (10, 10)


def test_two_half_days_share_a_date(team):
    ask(team.worker, "2027-06-07", "2027-06-07", code="CSS", ends_at_noon=True)
    ask(team.worker, "2027-06-07", "2027-06-07", code="CSS", ends_at_noon=True, status=422)
    ask(team.worker, "2027-06-07", "2027-06-07", code="CSS", starts_at_noon=True)


def test_leave_seen_by_others(team):
    ask(team.worker, "2027-06-07", "2027-06-07", code="CSS")
    outsider = team.account("employee")
    team.employee(outsider)
    assert outsider("GET", "/leave")["requests"] == team.accountant("GET", "/leave")["requests"] == []
    assert len(team.boss("GET", "/leave")["requests"]) == len(team.hr("GET", "/leave")["requests"]) == 1
    # Asking for someone else is for HR.
    team.boss("POST", "/leave/requests", {"employee_id": team.worker_id, "type_id": leave_type(team.boss, "CSS"), "start_date": "2027-07-05", "end_date": "2027-07-05"}, status=403)
    ask(team.hr, "2027-07-05", "2027-07-05", code="CSS", employee_id=team.worker_id)
    ask(team.hr, "2027-07-05", "2027-07-05", code="CSS", status=422)  # HR's account has no employee file


def test_nobody_approves_their_own_leave(people):
    people.employee(people.hr)
    request = ask(people.hr, "2027-06-07", "2027-06-07", code="CSS")
    people.hr("POST", f"/leave/requests/{request}/decision", {"approved": True}, status=403)
    people.admin("POST", f"/leave/requests/{request}/decision", {"approved": True}, status=204)
    # Except the administrator, when nobody is above them.
    mine = people.employee(people.admin)
    request = ask(people.admin, "2027-06-07", "2027-06-07", code="CSS")
    people.admin("POST", f"/leave/requests/{request}/decision", {"approved": True}, status=204)
    assert mine


def test_sick_leave_needs_no_approval(team):
    ask(team.worker, "2027-06-07", "2027-06-08", code="MAL")
    assert team.worker("GET", "/leave")["requests"][0]["status"] == "approved"


def test_leave_types(people):
    kind = {"code": "TT", "name": "Récupération"}
    id = people.hr("POST", "/leave/types", kind)["id"]
    people.hr("POST", "/leave/types", kind, status=422)
    people.accountant("POST", "/leave/types", kind | {"code": "ZZ"}, status=403)
    people.hr("PUT", f"/leave/types/{id}", kind | {"is_active": False}, status=204)
    api = people.account("employee")
    people.employee(api)
    ask(api, "2027-06-07", "2027-06-07", code="TT", status=404)


def test_timesheet(team):
    monday = date.today() - timedelta(days=date.today().weekday() + 7)
    week = f"/timesheets/{monday}"
    sheet = {"entries": [{"work_date": str(monday), "hours": "7.5", "description": "Atelier"}, {"work_date": str(monday), "hours": 1}]}
    team.worker("PUT", week, {"entries": [], "submit": True}, status=422)
    team.worker("PUT", week, {"entries": [{"work_date": str(monday), "hours": 13}] * 2}, status=422)
    team.worker("PUT", week, {"entries": [{"work_date": str(monday - timedelta(days=1)), "hours": 1}]}, status=422)
    team.worker("PUT", f"/timesheets/{monday + timedelta(days=2)}", sheet)  # any day of the week
    overview = f"/timesheets?week={monday}"
    assert team.worker("GET", overview)["sheet"]["total"] == 8.5
    assert team.boss("GET", overview)["to_decide"] == []
    id = team.worker("PUT", week, sheet | {"submit": True})["id"]
    team.worker("PUT", week, sheet, status=422)
    assert [s["id"] for s in team.boss("GET", overview)["to_decide"]] == [id]
    assert team.accountant("GET", overview)["to_decide"] == []
    team.accountant("POST", f"/timesheets/{id}/decision", {"approved": True}, status=403)
    team.worker("POST", f"/timesheets/{id}/decision", {"approved": True}, status=403)
    team.boss("POST", f"/timesheets/{id}/decision", {"approved": False, "comment": "Il manque mardi"}, status=204)
    team.worker("PUT", week, sheet | {"submit": True})  # corrected and sent again
    team.hr("POST", f"/timesheets/{id}/decision", {"approved": True}, status=204)
    assert team.worker("GET", overview)["sheet"]["status"] == "approved"
    future = date.today() + timedelta(days=14)
    team.worker("PUT", f"/timesheets/{future}", {"entries": [{"work_date": str(future), "hours": 1}], "submit": True}, status=422)
    team.hr("PUT", week, sheet, status=422)  # no employee file


def test_expense(team):
    expense = {"expense_date": "2026-01-05", "category": "meal", "description": "Déjeuner client", "amount": "42.50"}
    id = team.worker("POST", "/expenses", expense)["id"]
    path = f"/expenses/{id}"
    assert team.boss("GET", "/expenses")["items"] == []  # a draft is private
    team.boss("PUT", path, expense, status=404)
    team.worker("POST", "/expenses", expense | {"expense_date": "2099-01-01"}, status=422)
    team.worker("POST", "/expenses", expense | {"amount": 0}, status=422)

    def send(api, content, name="ticket.png", status=200):
        response = api.http.put(f"{api.base}{path}/receipt", files={"file": (name, content)})
        assert response.status_code == status, response.text
    send(team.boss, PNG, status=404)
    send(team.worker, b"<html>", status=422)
    assert not team.worker("GET", "/expenses")["items"][0]["receipt"]
    send(team.worker, PNG)
    send(team.worker, PNG + b"2")  # replaced

    team.worker("PUT", path, expense | {"submit": True}, status=204)
    send(team.worker, PNG + b"3", status=422)
    team.worker("DELETE", path, status=422)
    assert team.boss("GET", "/expenses")["items"][0]["receipt"]
    assert team.boss("GET", f"{path}/receipt") == team.accountant("GET", f"{path}/receipt") == PNG + b"2"
    team.hr("GET", f"{path}/receipt", status=404)
    assert team.accountant("GET", "/documents")["items"][0]["title"] == "Justificatif : Déjeuner client"
    assert team.worker("GET", "/documents")["items"] == []

    team.worker("POST", f"{path}/decision", {"approved": True}, status=403)
    team.accountant("POST", f"{path}/reimburse", status=422)
    team.boss("POST", f"{path}/decision", {"approved": True}, status=204)
    team.boss("POST", f"{path}/reimburse", status=403)
    team.accountant("POST", f"{path}/reimburse", status=204)
    team.accountant("POST", f"{path}/reimburse", status=422)
    assert team.worker("GET", "/expenses")["items"][0]["status"] == "reimbursed"


def test_deleting_a_draft_expense_archives_its_receipt(team):
    id = team.worker("POST", "/expenses", {"expense_date": "2026-01-05", "category": "other", "description": "x", "amount": 1})["id"]
    team.worker.http.put(f"{team.worker.base}/expenses/{id}/receipt", files={"file": ("t.png", PNG)})
    team.worker("DELETE", f"/expenses/{id}", status=204)
    assert team.accountant("GET", "/documents")["items"] == []
    assert len(team.accountant("GET", "/documents?archived=true")["items"]) == 1


def test_package_without_expenses(team):
    execute("update licensing.subscriptions set package_id = (select id from licensing.packages where code = 'STARTER') where tenant_id = %s", team.company.tenant)
    team.worker("POST", "/expenses", {"expense_date": "2026-01-05", "category": "other", "description": "x", "amount": 1}, status=403)
    ask(team.worker, "2027-06-07", "2027-06-07", code="CSS")


def test_former_employee_cannot_ask(team):
    execute("update hr.employees set status = 'inactive' where id = %s", team.worker_id)
    ask(team.worker, "2027-06-07", "2027-06-07", code="CSS", status=422)
