"""Leave credited every month."""
import pytest

from .conftest import execute
from .test_people import leave_type, people, team  # noqa: F401


@pytest.fixture
def setup(team):  # noqa: F811
    execute("update hr.employees set hire_date = '2024-01-01' where id = %s", team.worker_id)
    return team


def rule(api, code="CP", status=204, **values):
    current = next(t for t in api("GET", "/leave")["types"] if t["code"] == code)
    id = current.pop("id")
    return api("PUT", f"/leave/types/{id}", current | values, status=status)


def run(day):
    """The worker, on another day."""
    return execute("select hr.run_accruals(%s)", day)


def credits(team, code="CP"):  # noqa: F811
    history = team.hr("GET", f"/leave/history?employee_id={team.worker_id}&type_id={leave_type(team.hr, code)}")["items"]
    return [m["days"] for m in history if m["automatic"]]


def absence(team, code, start, end):  # noqa: F811
    team.hr("POST", "/leave/requests", {"employee_id": team.worker_id, "type_id": leave_type(team.hr, code), "start_date": start, "end_date": end})


def test_a_full_year_gives_whole_days(setup):
    run("2025-08-01")
    assert credits(setup) == []  # off until a rule says so
    rule(setup.hr, accrual_per_year=25, accrual_from="2025-06-15")
    run("2025-06-30")
    assert credits(setup) == []  # June is not over
    run("2025-07-01")
    run("2025-07-01")
    run("2025-07-02")
    assert credits(setup) == [2.08]
    run("2025-08-03")  # the 1st was missed
    assert sum(credits(setup)) == 4.17
    run("2026-05-31")
    assert sum(credits(setup)) == 22.92
    run("2026-06-01")
    assert round(sum(credits(setup)), 2) == 25
    run("2026-07-01")
    assert round(sum(credits(setup)), 2) == 27.08


def test_absences_and_dates_of_the_contract(setup):
    rule(setup.hr, accrual_per_year=24, accrual_from="2025-06-01")
    run("2025-07-01")
    absence(setup, "MAL", "2025-06-01", "2025-06-30")  # entered late
    run("2025-07-02")
    assert credits(setup) == [2, -0.4] or credits(setup) == [-0.4, 2]
    absence(setup, "AT", "2025-07-01", "2025-07-31")
    run("2025-08-01")
    assert round(sum(credits(setup)), 2) == 3.6
    absence(setup, "CSS", "2025-08-01", "2025-08-31")
    setup.admin("POST", f"/leave/requests/{setup.admin('GET', '/leave')['requests'][0]['id']}/decision", {"approved": True}, status=204)
    run("2025-09-01")
    assert round(sum(credits(setup)), 2) == 3.6
    # Gone in the middle of September, 11 working days out of 22.
    execute("update hr.employees set status = 'terminated', termination_date = '2025-09-15' where id = %s", setup.worker_id)
    run("2025-10-01")
    run("2025-11-01")
    assert round(sum(credits(setup)), 2) == 4.6


def test_rules_are_checked_and_history_is_private(setup, company):
    rule(setup.hr, accrual_per_year=25, status=422)
    rule(setup.hr, "MAL", accrual_per_year=25, accrual_from="2025-06-01", status=422)
    path = f"/leave/history?employee_id={setup.worker_id}&type_id={leave_type(setup.hr)}"
    for allowed in (setup.worker, setup.boss, setup.hr):
        assert allowed("GET", path) == {"items": []}
    setup.accountant("GET", path, status=404)
