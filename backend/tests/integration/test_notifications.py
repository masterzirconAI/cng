"""Notifications in the application, reminders and e-mail."""
import json
import os
from datetime import date, timedelta
from urllib.request import ProxyHandler, build_opener

import pytest

from app import mail, worker

from .conftest import execute
from .test_people import ask, leave_type, people, team  # noqa: F401
from .test_purchasing import order, shop  # noqa: F401

MAILPIT, SMTP_PORT = os.getenv("TEST_MAILPIT_URL"), os.getenv("TEST_SMTP_PORT")


def titles(api):
    return [n["title"] for n in api("GET", "/notifications")["items"]]


def test_a_request_reaches_the_manager_and_the_answer_the_employee(team):
    team.hr("POST", "/leave/credits", {"employee_id": team.worker_id, "type_id": leave_type(team.hr), "days": 10, "reason": "Solde"})
    request = ask(team.worker, "2027-07-12", "2027-07-16")
    assert len(titles(team.boss)) == 1 and titles(team.boss)[0].startswith("Congé à valider : Ana")
    assert titles(team.hr) == titles(team.admin) == titles(team.worker) == []  # the direct manager is enough
    team.boss("POST", f"/leave/requests/{request}/decision", {"approved": False, "comment": "Chantier"}, 204)
    refused = team.worker("GET", "/notifications")
    assert (refused["unread"], refused["items"][0]["title"], refused["items"][0]["tab"]) == (1, "Votre congé est refusé", "leave")
    assert "Chantier" in refused["items"][0]["detail"]


def test_without_a_manager_those_with_the_right_are_told(team):
    body = {"expense_date": "2026-12-01", "category": "meal", "description": "Repas", "amount": 20, "submit": True}
    expense = team.boss("POST", "/expenses", body)["id"]
    assert len(titles(team.accountant)) == len(titles(team.admin)) == 1 and titles(team.hr) == []
    team.accountant("POST", f"/expenses/{expense}/decision", {"approved": True, "comment": ""}, 204)
    team.accountant("POST", f"/expenses/{expense}/reimburse", status=204)
    assert titles(team.boss) == ["Votre dépense est remboursée", "Votre dépense est acceptée"]


def test_purchases_reach_approvers_but_not_their_author(shop):
    order(shop, "approved")
    shop.buyer("POST", "/supplier-invoices", {"entity_id": shop.entity, "supplier_id": shop.supplier, "number": "F1", "invoice_date": "2026-01-05", "total_ht": 100, "total": 120})
    assert titles(shop.manager) == titles(shop.admin) == ["Facture fournisseur à valider : F1", f"Commande à valider : BC-{date.today().year}-0001"]
    assert titles(shop.buyer) == [f"Commande BC-{date.today().year}-0001 validée"]


def test_each_person_only_reads_and_marks_their_own(team):
    execute("select private.notify(%s, %s, 'leave', 'Un', ''), private.notify(%s, %s, 'leave', 'Deux', '')", team.company.tenant, team.boss.user, team.company.tenant, team.boss.user)
    first = team.boss("GET", "/notifications")["items"][-1]["id"]
    team.worker("POST", "/notifications/read", {"ids": [first]}, 204)
    assert team.boss("GET", "/notifications")["unread"] == 2
    team.boss("POST", "/notifications/read", {"ids": [first]}, 204)
    assert [n["read"] for n in team.boss("GET", "/notifications")["items"]] == [False, True]
    team.boss("POST", "/notifications/read", {}, 204)
    assert team.boss("GET", "/notifications")["unread"] == 0


def test_reminders_are_given_once_and_not_for_old_dates(team, admin):
    soon = str(date.today() + timedelta(days=20))
    for employee, end in ((team.worker_id, soon), (team.boss_id, "2025-01-01")):
        contract = team.hr("POST", "/contracts", {"employee_id": employee, "contract_type": "internship", "job_title": "Stage", "start_date": "2024-01-01", "end_date": end})["id"]
        team.hr("POST", f"/contracts/{contract}/sign", status=204)
    for _ in range(2):
        admin.schema("core").rpc("run_reminders", {}).execute()
    assert len(titles(team.hr)) == 1 and titles(team.hr)[0].startswith("Contrat qui se termine : Ana")
    assert titles(team.boss) == titles(team.accountant) == []


@pytest.fixture
def smtp():
    """The local mail catcher of the test environment."""
    if not (MAILPIT and SMTP_PORT):
        pytest.skip("TEST_MAILPIT_URL and TEST_SMTP_PORT are not set")
    opener = build_opener(ProxyHandler({}))

    def inbox(address):
        return json.load(opener.open(f"{MAILPIT}/api/v1/search?query=to:{address}"))["messages"]
    execute("update core.notifications set email_status = 'off'")  # those of other tests
    return {"mail.host": "127.0.0.1", "mail.port": int(SMTP_PORT), "mail.security": "none", "mail.user": "", "mail.from": "CNG <cng@example.fr>", "mail.delay_minutes": 5}, inbox


def drain(sb, settings):
    count = 0
    while worker.send_next(sb, settings | {"mail.delay_minutes": 0}):
        count += 1
    return count


def test_unread_notifications_leave_in_one_email(team, admin, smtp):
    settings, inbox = smtp
    boss, worker_email = (execute("select email from auth.users where id = %s", api.user) for api in (team.boss, team.worker))
    team.worker("PUT", "/notifications/settings", {"email": False}, 204)
    for user, title in ((team.boss.user, "Un"), (team.boss.user, "Deux"), (team.worker.user, "Trois"), (team.hr.user, "Lu")):
        execute("select private.notify(%s, %s, 'leave', %s, 'Détail')", team.company.tenant, user, title)
    team.hr("POST", "/notifications/read", {}, 204)
    assert not worker.send_next(admin, settings)  # not before a few minutes
    assert drain(admin, settings) == 1
    assert [m["Subject"] for m in inbox(boss)] == ["2 notifications dans CNG"]
    assert inbox(worker_email) == []
    assert drain(admin, settings) == 0


def test_an_email_that_fails_is_tried_later(team, admin, smtp):
    settings, _ = smtp
    execute("select private.notify(%s, %s, 'leave', 'Un', '')", team.company.tenant, team.boss.user)
    broken = settings | {"mail.port": 1}
    state = "select email_status || email_attempts from core.notifications where user_id = %s"
    assert drain(admin, broken) == 1 and execute(state, team.boss.user) == "pending1"
    execute("update core.notifications set email_next_at = now(), email_attempts = 4 where user_id = %s", team.boss.user)
    assert drain(admin, broken) == 1 and execute(state, team.boss.user) == "failed5"


def test_the_message_groups_by_company_and_has_no_line_break_in_its_subject():
    items = [{"company": "A", "title": "Un\nBcc: x@example.fr", "detail": ""}]
    subject, text = mail.notification(items, "https://cng.example")
    assert "\n" not in subject and "https://cng.example" in text
