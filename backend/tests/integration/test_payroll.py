"""Payroll preparation and payslips."""
import pytest

from .conftest import execute
from .test_people import leave_type, people, team  # noqa: F401

PDF = b"%PDF-1.7 bulletin"


@pytest.fixture
def pay(team):
    """The worker is paid; the boss has no contract. December 2026."""
    execute("update licensing.subscriptions set package_id = (select id from licensing.packages where code = 'ENTERPRISE') where tenant_id = %s", team.company.tenant)
    contract = team.hr("POST", "/contracts", {"employee_id": team.worker_id, "contract_type": "permanent", "job_title": "Menuisier", "start_date": "2026-12-07"})["id"]
    team.hr("POST", f"/contracts/{contract}/sign", status=204)
    salary(team, "2400")
    team.month = team.hr("POST", "/payroll/periods", {"entity_id": team.company.entity, "month": "2026-12-15"})["id"]
    return team


def salary(team, amount, start="2026-12-07"):
    team.hr("POST", "/salaries", {"employee_id": team.worker_id, "effective_from": start, "monthly_gross": amount})


def period(pay, api=None):
    return (api or pay.hr)("GET", f"/payroll/periods/{pay.month}")


def upload(api, payslip, name="bulletin.pdf", content=PDF, status=200):
    response = api.http.put(f"{api.base}/payroll/payslips/{payslip}/file", files={"file": (name, content)})
    assert response.status_code == status, response.text


def elements(pay, status=204, **quantities):
    codes = {c["code"]: c["id"] for c in pay.hr("GET", "/payroll")["components"]}
    pay.hr("PUT", f"/payroll/periods/{pay.month}/employees/{pay.worker_id}", {"lines": [{"component_id": codes[k], "quantity": q} for k, q in quantities.items()], "note": "=1+1"}, status)


def test_the_month_gathers_what_the_other_modules_know(pay):
    pay.hr("POST", "/leave/credits", {"employee_id": pay.worker_id, "type_id": leave_type(pay.hr), "days": 10, "reason": "Solde"})
    # From December 30 to January 5: two working days in December.
    leave = pay.worker("POST", "/leave/requests", {"type_id": leave_type(pay.worker), "start_date": "2026-12-30", "end_date": "2027-01-05"})["id"]
    pay.worker("PUT", "/timesheets/2026-12-28", {"entries": [{"work_date": "2026-12-28", "hours": 7, "description": "Atelier"}, {"work_date": "2026-12-29", "hours": 5, "description": "Atelier"}], "submit": True})
    assert period(pay)["items"][0]["pending"] == 2
    pay.admin("POST", f"/payroll/periods/{pay.month}/approve", status=422)
    pay.boss("POST", f"/leave/requests/{leave}/decision", {"approved": True}, 204)
    sheet = pay.boss("GET", "/timesheets?week=2026-12-28")
    pending = next(v for v in sheet.values() if isinstance(v, list) and v and v[0].get("employee"))
    pay.boss("POST", f"/timesheets/{pending[0]['id']}/decision", {"approved": True}, 204)
    found = period(pay)
    line = found["items"][0]
    assert (line["monthly_gross"], line["entry"], line["hours"], line["pending"]) == (2400, "2026-12-07", 12, 0)
    assert [(a["days"], a["is_paid"]) for a in line["absences"]] == [(2, True)]
    assert len(found["items"]) == 1 and len(found["without_contract"]) == 1


def test_approval_freezes_the_month_and_needs_someone_else(pay):
    elements(pay, HS25="4.5", PRIME=100)
    pay.hr("POST", f"/payroll/periods/{pay.month}/approve", status=422)  # prepared by the same person
    pay.accountant("POST", f"/payroll/periods/{pay.month}/approve", status=204)
    salary(pay, "9000")
    assert period(pay)["items"][0]["monthly_gross"] == 2400
    elements(pay, 422, PRIME=1)
    pay.accountant("POST", f"/payroll/periods/{pay.month}/reopen", status=204)
    assert period(pay)["items"][0]["monthly_gross"] == 9000 and len(period(pay)["items"][0]["lines"]) == 2


def test_export_for_the_payroll_software(pay):
    elements(pay, HS25="4.5", ACOMPTE=200)
    response = pay.hr.http.get(f"{pay.hr.base}/payroll/periods/{pay.month}/csv")
    header, line = response.content.decode("utf-8-sig").split("\r\n")[:2]
    assert "paie-2026-12.csv" in response.headers["Content-Disposition"]
    assert "Heures supplémentaires à 25 % (h)" in header and "Acompte déjà versé (€, à déduire)" in header
    assert "CDI;07/12/2026;" in line and ";2400" in line and "4,5" in line and not any(c.startswith("=") for c in line.split(";"))


def test_a_payslip_is_for_its_employee_once_published(pay):
    pay.admin("POST", f"/payroll/periods/{pay.month}/approve", status=204)
    payslip = period(pay)["items"][0]["payslip_id"]
    path = f"/payroll/payslips/{payslip}"
    pay.hr("POST", f"{path}/publish", {"gross": 1900, "net": 1480}, 422)  # no file
    upload(pay.hr, payslip, "bulletin.png", b"\x89PNG\r\n\x1a\n" + b"0" * 40, 422)
    upload(pay.hr, payslip)
    assert pay.worker("GET", "/payroll")["mine"] == []
    pay.worker("GET", f"{path}/file", status=404)
    pay.hr("POST", f"{path}/publish", {"gross": 1900, "net": 1480.55}, 204)
    mine = pay.worker("GET", "/payroll")
    assert [(m["month"], m["net"]) for m in mine["mine"]] == [("2026-12-01", 1480.55)] and mine["periods"] == mine["components"] == []
    assert pay.worker("GET", f"{path}/file") == PDF
    assert pay.worker("GET", "/notifications")["items"][0]["title"] == "Votre bulletin de décembre 2026 est disponible"
    pay.boss("GET", f"{path}/file", status=404)
    pay.boss("GET", f"/payroll/periods/{pay.month}", status=403)
    pay.accountant("POST", f"/payroll/periods/{pay.month}/reopen", status=422)
    assert "1480" not in str([e["metadata"] for e in pay.admin("GET", "/audit")["items"]])


def test_limits_between_entities_and_packages(pay):
    other = execute("insert into core.entities (tenant_id, code, name, country_code, currency_code) values (%s, 'LYON', 'Lyon', 'FR', 'EUR') returning id", pay.company.tenant)
    local = pay.account("hr_manager", other)
    assert local("GET", "/payroll")["periods"] == []
    local("GET", f"/payroll/periods/{pay.month}", status=404)
    local("POST", "/payroll/periods", {"entity_id": pay.company.entity, "month": "2026-11-01"}, 403)
    local("POST", "/payroll/components", {"code": "X", "name": "X", "component_type": "earning", "unit": "amount"}, 403)
    pay.hr("POST", "/payroll/periods", {"entity_id": pay.company.entity, "month": "2026-12-01"}, 422)
    empty = local("POST", "/payroll/periods", {"entity_id": str(other), "month": "2026-12-01"})["id"]
    pay.admin("POST", f"/payroll/periods/{empty}/approve", status=422)
    execute("update licensing.subscriptions set package_id = (select id from licensing.packages where code = 'MEDIUM') where tenant_id = %s", pay.company.tenant)
    assert period(pay)["items"]  # still readable
    elements(pay, 403, PRIME=1)


def test_components_keep_their_unit_once_used(pay):
    elements(pay, PRIME=100)
    prime = next(c for c in pay.hr("GET", "/payroll")["components"] if c["code"] == "PRIME")
    body = {"code": "PRIME", "name": "Prime annuelle", "component_type": "earning", "unit": "amount"}
    pay.hr("PUT", f"/payroll/components/{prime['id']}", body, 204)
    pay.hr("PUT", f"/payroll/components/{prime['id']}", body | {"unit": "hours"}, 422)
    pay.hr("POST", "/payroll/components", body, 422)
