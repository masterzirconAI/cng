"""Employment contracts and salary history."""
import pytest

from .conftest import execute
from .test_people import people, team  # noqa: F401

PDF = b"%PDF-1.7 contrat"


def body(employee, **change):
    return {"employee_id": employee, "contract_type": "permanent", "start_date": "2026-01-01", "job_title": "Menuisier"} | change


def signed(team, **change):
    contract = team.hr("POST", "/contracts", body(team.worker_id, **change))["id"]
    team.hr("POST", f"/contracts/{contract}/sign", status=204)
    return contract


def upload(api, contract, status=200):
    response = api.http.put(f"{api.base}/contracts/{contract}/file", files={"file": ("contrat.pdf", PDF, "application/pdf")})
    assert response.status_code == status, response.text


def test_only_hr_and_the_employee_see_a_contract_and_a_salary(team):
    draft = team.hr("POST", "/contracts", body(team.worker_id, notes="Négocié"))["id"]
    upload(team.hr, draft)
    assert team.worker("GET", "/contracts")["contracts"] == []
    team.worker("GET", f"/contracts/{draft}/file", status=404)
    team.hr("POST", f"/contracts/{draft}/sign", status=204)
    team.hr("POST", "/salaries", {"employee_id": team.worker_id, "effective_from": "2026-01-01", "monthly_gross": "2400"})
    team.hr("POST", "/salaries", {"employee_id": team.worker_id, "effective_from": "2099-01-01", "monthly_gross": "3000"})
    mine = team.worker("GET", "/contracts")
    assert [(c["id"], c["file"], "notes" in c) for c in mine["contracts"]] == [(draft, "contrat.pdf", False)]
    assert [s["monthly_gross"] for s in mine["salaries"]] == [2400]  # not the raise still to come
    assert team.worker("GET", f"/contracts/{draft}/file") == PDF
    for api in (team.boss, team.accountant):
        seen = api("GET", "/contracts")
        assert (seen["contracts"], seen["salaries"]) == ([], [])
        api("GET", f"/contracts/{draft}/file", status=404)
        api("POST", "/contracts", body(team.worker_id), 403)
    full = team.hr("GET", "/contracts")
    assert full["contracts"][0]["notes"] == "Négocié" and len(full["salaries"]) == 2
    events = team.admin("GET", "/audit")["items"]
    assert any(e["action"] == "salary.saved" for e in events) and "2400" not in str([e["metadata"] for e in events]) and "Négocié" not in str(events)


@pytest.mark.parametrize("change", [
    {"contract_type": "fixed_term", "fixed_term_reason": "Remplacement"}, {"contract_type": "fixed_term", "end_date": "2026-06-30"}, {"end_date": "2026-06-30"},
    {"contract_type": "internship", "end_date": "2025-01-01"}, {"trial_end_date": "2025-12-01"}, {"job_title": " "}, {"contract_type": "unknown"}, {"weekly_hours": 90},
])
def test_invalid_contracts_are_refused(team, change):
    team.hr("POST", "/contracts", body(team.worker_id, **change), 422)


def test_one_contract_at_a_time(team):
    first = signed(team, contract_type="fixed_term", fixed_term_reason="Accroissement d'activité", end_date="2026-06-30", trial_end_date="2026-01-31")
    second = team.hr("POST", "/contracts", body(team.worker_id, start_date="2026-06-01"))["id"]
    team.hr("POST", f"/contracts/{second}/sign", status=422)
    team.hr("POST", f"/contracts/{first}/end", {"date": "2026-08-01", "reason": "resignation"}, 422)
    team.hr("POST", f"/contracts/{first}/end", {"date": "2026-05-31", "reason": "mutual_agreement"}, 204)
    team.hr("POST", f"/contracts/{second}/sign", status=204)
    team.hr("PUT", f"/contracts/{second}", body(team.worker_id, start_date="2026-05-01"), 422)
    team.hr("PUT", f"/contracts/{second}", body(team.worker_id, start_date="2026-06-01", weekly_hours=28), 204)
    team.hr("PUT", f"/contracts/{first}", body(team.worker_id), 422)
    for contract in (first, second):
        team.hr("DELETE", f"/contracts/{contract}", status=422)
    assert [(c["status"], c["weekly_hours"]) for c in team.hr("GET", "/contracts")["contracts"]] == [("active", 28), ("ended", 35)]


def test_a_draft_can_be_deleted_and_a_salary_corrected(team):
    draft = team.hr("POST", "/contracts", body(team.worker_id))["id"]
    team.hr("PUT", f"/contracts/{draft}", body(team.boss_id), 422)
    team.hr("DELETE", f"/contracts/{draft}", status=204)
    team.hr("DELETE", f"/contracts/{draft}", status=404)
    for amount in ("2400", "2450.50"):
        team.hr("POST", "/salaries", {"employee_id": team.worker_id, "effective_from": "2026-01-01", "monthly_gross": amount})
    assert [s["monthly_gross"] for s in team.hr("GET", "/contracts")["salaries"]] == [2450.5]


def test_hr_of_one_entity_sees_only_its_contracts(team):
    other = execute("insert into core.entities (tenant_id, code, name, country_code, currency_code) values (%s, 'LYON', 'Lyon', 'FR', 'EUR') returning id", team.company.tenant)
    contract, local = signed(team), team.account("hr_manager", other)
    assert local("GET", "/contracts")["contracts"] == []
    local("GET", f"/contracts/{contract}/file", status=404)
    local("PUT", f"/contracts/{contract}", body(team.worker_id), 404)
    local("POST", "/salaries", {"employee_id": team.worker_id, "effective_from": "2026-01-01", "monthly_gross": 1}, 404)
