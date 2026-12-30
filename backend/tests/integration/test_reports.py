"""Reports on the other modules."""
from datetime import date

import pytest

from .conftest import COMPANY, HT, LINES, TTC, execute
from .test_crm import desk, opportunity  # noqa: F401

TODAY = date.today().isoformat()
YEAR = f"start={TODAY[:4]}-01-01&end={TODAY}"


def report(api, code, query=YEAR, **kw):
    return api("GET", f"/reports/{code}?{query}", **kw)


@pytest.fixture
def sold(desk):  # noqa: F811
    desk.admin("PUT", f"/billing/profile?entity_id={desk.entity}", COMPANY)
    desk.admin("PUT", f"/billing/customers/{desk.customer}", {"name": "=Martin", "siren": "552100554", "address": "1 rue", "postal_code": "75001", "city": "Paris"})
    desk.invoice = desk.admin("POST", "/billing/documents", {"entity_id": desk.entity, "kind": "invoice", "customer_id": desk.customer, "lines": LINES})["id"]
    desk.admin("POST", f"/billing/documents/{desk.invoice}/issue", status=200)
    return desk


def test_each_role_has_its_reports(desk):  # noqa: F811
    codes = {name: {r["code"] for r in getattr(desk, name)("GET", "/reports")["items"]} for name in ("admin", "accountant", "employee")}
    assert len(codes["admin"]) == 11 and codes["employee"] == set()
    assert "purchases_by_supplier" in codes["accountant"] and "headcount" not in codes["accountant"]
    for code in codes["admin"]:
        assert report(desk.admin, code)["code"] == code
        report(desk.employee, code, status=403)
        report(desk.accountant, code, status=200 if code in codes["accountant"] else 403)
    report(desk.admin, "unknown", status=404)
    report(desk.admin, "absences", "start=2026-02-01&end=2026-01-01", status=422)
    report(desk.admin, "absences", "start=2000-01-01&end=2026-01-01", status=422)


def test_finance_reports(sold):
    desk = sold
    desk.admin("POST", f"/billing/documents/{desk.invoice}/payments", {"amount": "468.45", "paid_on": TODAY, "method": "transfer"})
    found = report(desk.accountant, "activity_by_month")
    assert len(found["rows"]) == date.today().month and found["rows"][-1]["month"] == TODAY[:7]
    assert (found["rows"][-1]["invoiced_ht"], found["rows"][-1]["collected"], found["totals"]["invoiced_ht"]) == (HT, 468.45, HT)
    found = report(desk.accountant, "sales_by_customer")["rows"]
    assert found == [{"customer": "=Martin", "invoices": 1, "invoiced_ht": HT, "invoiced_ttc": TTC}]
    assert report(desk.accountant, "receivables")["rows"][0]["not_due"] == 1000
    csv = desk.accountant("GET", f"/reports/sales_by_customer/csv?{YEAR}").decode("utf-8")
    assert csv == "\ufeffClient;Factures;Facturé HT;Facturé TTC\r\n'=Martin;1;1226,97;1468,45\r\n"


def test_reports_stop_at_the_entity(sold):
    lyon = sold.admin("POST", "/entities", {"code": "LYON", "name": "Lyon"})["id"]
    local = sold.account("accountant", lyon)
    assert report(local, "sales_by_customer")["rows"] == []
    report(local, "sales_by_customer", f"{YEAR}&entity_id={sold.entity}", status=403)
    assert report(sold.accountant, "sales_by_customer", f"{YEAR}&entity_id={lyon}")["rows"] == []


def test_people_crm_and_projects(desk):  # noqa: F811
    person = desk.admin("POST", "/employees", {"entity_id": desk.entity, "employee_number": "1", "first_name": "Léa", "last_name": "Noir", "user_id": desk.manager.user, "weekly_hours": 28})["id"]
    assert report(desk.admin, "headcount")["rows"] == [{"department": None, "employees": 1, "weekly_hours": 28, "full_time": 0.8}]
    kind = next(t["id"] for t in desk.admin("GET", "/leave")["types"] if t["code"] == "CSS")
    leave = desk.admin("POST", "/leave/requests", {"employee_id": person, "type_id": kind, "start_date": "2026-01-05", "end_date": "2026-01-06"})["id"]
    period = "start=2026-01-01&end=2026-01-31"
    assert report(desk.admin, "absences", period)["rows"] == []
    execute("update hr.leave_requests set status = 'approved' where id = %s", leave)
    assert report(desk.admin, "absences", period)["rows"] == [{"employee": "Léa Noir", "type": "Congé sans solde", "requests": 1, "days": 2}]

    project = desk.manager("POST", "/projects", {"entity_id": desk.entity, "code": "web", "name": "Site", "status": "active", "manager_user_id": desk.manager.user, "budget_hours": 10})["id"]
    entries = [{"work_date": "2026-01-07", "hours": 3, "project_id": project}, {"work_date": "2026-01-07", "hours": "1.5"}]
    sheet = desk.manager("PUT", "/timesheets/2026-01-07", {"entries": entries, "submit": True})["id"]
    desk.admin("POST", f"/timesheets/{sheet}/decision", {"approved": True}, status=204)
    assert report(desk.admin, "hours_by_employee", period)["rows"] == [{"employee": "Léa Noir", "hours": 4.5, "project_hours": 3}]
    found = report(desk.manager, "project_tracking")["rows"][0]
    assert (found["project"], found["hours"], found["budget_hours"]) == ("WEB Site", 3, 10)

    opportunity(desk, owner_user_id=desk.manager.user, probability=50)
    opportunity(desk, owner_user_id=desk.manager.user, stage="won", expected_value=100)
    found = report(desk.manager, "sales_pipeline")["rows"][0]
    assert (found["open_deals"], found["open_ht"], found["probable_ht"], found["won_ht"], found["lost_ht"]) == (1, 5000, 2500, 100, 0)
