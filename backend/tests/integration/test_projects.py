"""Projects, milestones, tasks and the time spent on them."""
import pytest

from .conftest import execute
from .test_crm import NONE, desk, opportunity  # noqa: F401

WEEK = "2026-01-05"


@pytest.fixture
def site(desk):  # noqa: F811
    """A project run by one member of its team, without any right on the other projects."""
    desk.lead, desk.worker = desk.account("employee"), desk.account("employee")
    desk.id = project(desk, team=[desk.worker.user], manager_user_id=desk.lead.user)
    desk.path = f"/projects/{desk.id}"
    return desk


def project(desk, api=None, status=201, **values):  # noqa: F811
    body = {"entity_id": desk.entity, "code": "site", "name": "Site web", "status": "active", "budget_hours": 40, "budget_amount": "5000", **values}
    return (api or desk.manager)("POST", "/projects", body, status=status).get("id")


def update(desk, status=204, **values):  # noqa: F811
    body = {"entity_id": desk.entity, "code": "SITE", "name": "Site web", "status": "active", "manager_user_id": desk.lead.user, "team": [desk.worker.user], **values}
    desk.manager("PUT", desk.path, body, status=status)


def employee(desk, api, number):  # noqa: F811
    return desk.admin("POST", "/employees", {"entity_id": desk.entity, "employee_number": number, "first_name": "A", "last_name": number, "user_id": api.user})["id"]


def test_who_sees_a_project(site):
    project(site, code="secret", name="Autre")
    assert len(site.manager("GET", "/projects")["items"]) == 2
    for api in (site.lead, site.worker):
        assert [p["code"] for p in api("GET", "/projects")["items"]] == ["SITE"]
    assert site.employee("GET", "/projects")["items"] == []
    site.employee("GET", site.path, status=404)
    assert site.worker("GET", site.path)["budget_amount"] is None and site.lead("GET", site.path)["budget_amount"] == 5000
    project(site, site.lead, 403, code="x")
    site.lead("GET", "/projects/choices", status=403)
    # Leaving the company closes the access
    execute("update iam.tenant_memberships set status = 'suspended' where user_id = %s", site.worker.user)
    site.worker("GET", site.path, status=403)
    update(site)  # may stay on the project
    project(site, status=422, code="y", team=[site.worker.user])


def test_tasks_and_milestones(site):
    milestone = site.lead("POST", f"{site.path}/milestones", {"name": "Maquette", "due_on": "2026-01-20"})["id"]
    body = {"title": "Dessiner", "due_on": "2026-01-10", "assignee_user_id": site.worker.user, "milestone_id": milestone}
    task = site.lead("POST", f"{site.path}/tasks", body)["id"]
    site.lead("POST", f"{site.path}/tasks", body | {"assignee_user_id": site.employee.user}, status=422)
    site.lead("POST", f"{site.path}/tasks", body | {"milestone_id": NONE}, status=404)
    site.worker("POST", f"{site.path}/tasks", body, status=403)
    other = site.lead("POST", f"{site.path}/tasks", {"title": "Coder", "assignee_user_id": site.lead.user})["id"]
    found = site.worker("GET", site.path)
    assert found["is_late"] and [(t["title"], t["is_late"], t["is_mine"]) for t in found["task_list"]] == [("Dessiner", True, True), ("Coder", False, False)]
    site.worker("PUT", f"{site.path}/tasks/{other}/status", {"status": "done"}, status=403)
    site.worker("PUT", f"{site.path}/tasks/{task}/status", {"status": "done"}, status=204)
    found = site.manager("GET", "/projects")["items"][0]
    assert (found["tasks"], found["tasks_done"], found["is_late"]) == (2, 1, False)
    site.worker("DELETE", f"{site.path}/milestones/{milestone}", status=403)
    site.lead("PUT", f"{site.path}/milestones/{milestone}", {"name": "Maquette", "due_on": "2026-01-20", "reached_on": "2099-01-01"}, status=422)
    site.lead("DELETE", f"{site.path}/milestones/{milestone}", status=204)
    found = site.lead("GET", site.path)
    assert found["milestones"] == [] and len(found["task_list"]) == 2
    site.lead("DELETE", f"{site.path}/tasks/{other}", status=204)
    site.lead("DELETE", f"{site.path}/tasks/{other}", status=404)


def test_a_closed_project_no_longer_changes(site):
    task = site.lead("POST", f"{site.path}/tasks", {"title": "x", "assignee_user_id": site.worker.user})["id"]
    site.manager("PUT", site.path, {"entity_id": site.entity, "code": "SITE", "name": "Site web", "status": "completed", "team": [site.worker.user]}, status=204)
    site.manager("POST", f"{site.path}/tasks", {"title": "y"}, status=422)
    site.worker("PUT", f"{site.path}/tasks/{task}/status", {"status": "done"}, status=422)
    assert site.manager("GET", site.path)["can_run"] is False


def test_time_spent(site):
    for api, number in ((site.worker, "1"), (site.lead, "2"), (site.employee, "3")):
        employee(site, api, number)
    entry = {"work_date": WEEK, "hours": 5, "project_id": site.id}
    site.employee("PUT", f"/timesheets/{WEEK}", {"entries": [entry]}, status=422)
    assert site.employee("GET", f"/timesheets?week={WEEK}")["projects"] == []
    assert [p["name"] for p in site.worker("GET", f"/timesheets?week={WEEK}")["projects"]] == ["SITE Site web"]
    entries = [entry, {"work_date": WEEK, "hours": 2}]
    site.worker("PUT", f"/timesheets/{WEEK}", {"entries": entries})
    assert site.lead("GET", site.path)["pending_hours"] == 0  # a draft is private
    sheet = site.worker("PUT", f"/timesheets/{WEEK}", {"entries": entries, "submit": True})["id"]
    found = site.lead("GET", site.path)
    assert (found["hours"], found["pending_hours"]) == (0, 5)
    site.admin("POST", f"/timesheets/{sheet}/decision", {"approved": True}, status=204)
    found = site.lead("GET", site.path)
    assert (found["hours"], found["pending_hours"], found["people"]) == (5, 0, [{"name": "A 1", "hours": 5, "pending_hours": 0}])
    assert site.worker("GET", site.path)["people"] == []
    sheet = site.worker("GET", f"/timesheets?week={WEEK}")["sheet"]
    assert sorted(e["project"] or "" for e in sheet["entries"]) == ["", "SITE Site web"]


def test_project_of_an_opportunity(site):
    deal = opportunity(site)
    update(site, 422, opportunity_id=deal, customer_id=site.customer)  # not won yet
    execute("update crm.opportunities set stage = 'won', closed_at = now() where id = %s", deal)
    update(site, 422, opportunity_id=deal)  # not the same customer
    update(site, opportunity_id=deal, customer_id=site.customer)
    found = site.lead("GET", site.path)
    assert (found["customer"], found["opportunity"]) == ("Boulangerie Martin", "Site web")


def test_rights_on_projects(site):
    project(site, status=422)  # same code
    project(site, status=422, code="z", start_date="2026-02-01", end_date="2026-01-01")
    lyon = site.admin("POST", "/entities", {"code": "LYON", "name": "Lyon"})["id"]
    local = site.account("manager", lyon)
    assert local("GET", "/projects")["items"] == []
    local("GET", site.path, status=404)
    project(site, local, 403, code="z")
    project(site, local, code="z", entity_id=lyon)
    update(site, 422, entity_id=lyon)
    execute("update licensing.subscriptions set package_id = (select id from licensing.packages where code = 'MEDIUM') where tenant_id = %s", site.tenant)
    assert site.worker("GET", site.path)["name"] == "Site web"
    site.lead("POST", f"{site.path}/tasks", {"title": "x"}, status=403)
