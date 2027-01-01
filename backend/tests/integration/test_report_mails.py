"""Saved reports that leave by e-mail."""
import io
import json
from datetime import timedelta
from urllib.request import ProxyHandler, build_opener

import pytest
from openpyxl import load_workbook

from app import worker

from .conftest import execute
from .test_accounting import TODAY
from .test_crm import desk  # noqa: F401
from .test_invoice_mails import mails_on  # noqa: F401
from .test_notifications import MAILPIT, smtp  # noqa: F401
from .test_reports import sold  # noqa: F401

BODY = {"name": "Ventes / mois", "shared": True, "definition": {"source": "invoices", "columns": [{"field": "customer"}, {"field": "total_ht", "total": "sum"}]}}


@pytest.fixture
def report(sold):  # noqa: F811
    execute("delete from reports.schedules where true")
    return sold.accountant("POST", "/reports/custom", BODY)["id"]


def due(report):
    execute("update reports.schedules set next_on = current_date, next_at = now() where report_id = %s", report)


def get(url):
    return build_opener(ProxyHandler({})).open(f"{MAILPIT}{url}").read()


def test_a_report_leaves_with_the_rights_of_each_person(sold, report, admin, mails_on, smtp):  # noqa: F811
    settings, inbox = smtp
    lyon = sold.admin("POST", "/entities", {"code": "LYON", "name": "Lyon"})["id"]
    local = sold.account("accountant", lyon)
    path = f"/reports/custom/{report}/schedule"
    sold.accountant("PUT", path, {"frequency": "weekly"}, 204)
    found = sold.accountant("GET", path)
    monday = TODAY + timedelta(7 - TODAY.weekday())
    assert found["mine"]["next_on"] == monday.isoformat() and found["mail_ready"] and found["can_choose"]
    assert not worker.send_next_report(admin, settings)  # not its day
    assert local.user in {p["id"] for p in found["people"]} and sold.employee.user not in {p["id"] for p in found["people"]}
    sold.accountant("PUT", path, {"frequency": "monthly", "user_id": local.user}, 204)
    me, there = (execute("select email from auth.users where id = %s", u) for u in (sold.accountant.user, local.user))
    due(report)
    assert worker.send_next_report(admin, settings) and worker.send_next_report(admin, settings) and not worker.send_next_report(admin, settings)
    rows = {}
    for address in (me, there):
        message = json.loads(get(f"/api/v1/message/{inbox(address)[0]['ID']}"))
        [file] = message["Attachments"]
        assert file["FileName"] == "Ventes mois.xlsx" or file["FileName"] == "Ventes   mois.xlsx"
        rows[address] = [r for r in load_workbook(io.BytesIO(get(f"/api/v1/message/{message['ID']}/part/{file['PartID']}"))).active.iter_rows(min_row=2, values_only=True)]
    assert rows[me][0][0] == "=Martin" and rows[there] == []  # Lyon has sold nothing
    assert sold.accountant("GET", path)["mine"]["last_sent_at"]

    local("PUT", path, {"frequency": None}, 204)  # anyone can stop what they receive
    assert execute("select count(*) from reports.schedules where report_id = %s", report) == 1


def test_who_may_receive_it(sold, report):  # noqa: F811
    path = f"/reports/custom/{report}/schedule"
    sold.employee("GET", path, status=404)
    sold.employee("PUT", path, {"frequency": "daily"}, 404)
    sold.accountant("PUT", path, {"frequency": "daily", "user_id": sold.employee.user}, 404)
    sold.admin("PUT", path, {"frequency": "daily", "user_id": sold.accountant.user}, 403)  # only its author chooses for others
    sold.admin("PUT", path, {"frequency": "daily"}, 204)
    sold.admin("PUT", path, {"frequency": "hourly"}, 422)


def test_what_no_longer_leaves(sold, report, admin, mails_on, smtp):  # noqa: F811
    settings, _ = smtp
    path = f"/reports/custom/{report}/schedule"
    sold.admin("PUT", path, {"frequency": "daily"}, 204)
    sold.accountant("PUT", path, {"frequency": "daily"}, 204)
    sold.accountant("PUT", f"/reports/custom/{report}", BODY | {"shared": False}, 204)
    execute("update reports.schedules set next_at = now() where report_id = %s and user_id = %s", report, sold.admin.user)
    for _ in range(3):
        assert worker.send_next_report(admin, settings) and not worker.send_next_report(admin, settings)
        execute("update reports.schedules set next_at = now() where report_id = %s and attempts > 0", report)
    assert not worker.send_next_report(admin, settings)  # waits for the next day
    assert execute("select last_error from reports.schedules where report_id = %s and user_id = %s", report, sold.admin.user) == "Ce rapport n'est plus partagé."
    execute("update iam.tenant_memberships set status = 'suspended' where tenant_id = %s and user_id = %s", sold.tenant, sold.accountant.user)
    due(report)
    assert worker.send_next_report(admin, settings) and not worker.send_next_report(admin, settings)
    assert execute("select count(*) from reports.schedules where report_id = %s", report) == 1
