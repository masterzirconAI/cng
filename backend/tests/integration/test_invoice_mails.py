"""Quotes, invoices and reminders sent to customers."""
import json
from datetime import date, datetime, timedelta, timezone
from urllib.request import ProxyHandler, build_opener
from uuid import uuid4

import pytest

from app import platform_settings, worker

from .conftest import CUSTOMER, execute
from .test_notifications import MAILPIT, smtp, titles  # noqa: F401

NOON = datetime(2027, 1, 5, 11, tzinfo=timezone.utc)  # a Tuesday


@pytest.fixture
def mails_on():
    execute("delete from billing.mailings where true")
    execute("delete from core.setting_values where key = 'billing.auto_reminders'")
    execute("insert into core.setting_values (tenant_id, key, value) values (null, 'mail.enabled', 'true') on conflict (tenant_id, key) do update set value = 'true'")
    platform_settings.forget()
    yield
    execute("delete from core.setting_values where key = 'mail.enabled'")
    platform_settings.forget()


@pytest.fixture
def buyer(api):
    address = f"{uuid4().hex}@example.fr"
    return api("POST", "/customers", CUSTOMER | {"email": address})["id"], address


def late(api, customer, days):
    """An invoice whose due date is `days` before NOON."""
    invoice = api.issued(customer)
    execute("alter table billing.documents disable trigger protect_document")
    execute("update billing.documents set issue_date = %s, due_date = %s where id = %s", date(2026, 1, 1), NOON.date() - timedelta(days), invoice)
    execute("alter table billing.documents enable trigger protect_document")
    return invoice


def remind(admin, when=NOON):
    return admin.schema("billing").rpc("run_reminders", {"p_now": when.isoformat()}).execute().data


def automatic(api, since=NOON - timedelta(60)):
    execute("insert into core.setting_values (tenant_id, key, value, updated_at) values (%s, 'billing.auto_reminders', 'true', %s)", api.tenant, since)


@pytest.fixture
def api(api, company):
    api.tenant = company.tenant
    return api


def levels(api, invoice):
    return [(m["level"], m["status"], m["automatic"]) for m in api("GET", f"/documents/{invoice}/mails")["items"]]


def test_an_invoice_leaves_with_its_pdf(api, buyer, admin, mails_on, smtp):
    settings, inbox = smtp
    customer, address = buyer
    api.save_profile({"legal_name": "Exemple", "legal_form": "SAS", "siren": "732829320", "vat_number": "FR44732829320", "address": "1 rue", "postal_code": "75002", "city": "Paris", "email": "compta@exemple.fr"})
    invoice = api.issued(customer)
    ready = api("GET", f"/documents/{invoice}/mails")
    assert ready["recipient"] == address and "{" not in ready["message"]["body"] and "1468,45 €" in ready["message"]["body"]
    body = {"recipient": address, **ready["message"]}
    api("POST", f"/documents/{invoice}/mails", body, 202)
    api("POST", f"/documents/{invoice}/mails", body, 422)  # already waiting
    assert worker.send_next_document(admin, settings) and not worker.send_next_document(admin, settings)
    message = json.load(build_opener(ProxyHandler({})).open(f"{MAILPIT}/api/v1/message/{inbox(address)[0]['ID']}"))
    assert (message["From"]["Name"], message["From"]["Address"], message["ReplyTo"][0]["Address"]) == ("Exemple", "cng@example.fr", "compta@exemple.fr")
    assert message["Attachments"][0]["ContentType"] == "application/pdf" and message["Attachments"][0]["Size"] > 2000
    assert levels(api, invoice) == [(0, "sent", False)]


def test_nothing_leaves_when_mail_is_off_or_the_document_is_a_draft(api, buyer):
    customer, address = buyer
    body = {"recipient": address, "subject": "Facture", "body": "Bonjour"}
    assert "activé" in api("POST", f"/documents/{api.issued(customer)}/mails", body, 422)["detail"]
    assert "Émettez" in api("POST", f"/documents/{api.document(customer)}/mails", body, 422)["detail"]
    api("POST", f"/documents/{api.issued(customer)}/mails", body | {"subject": "Facture\r\nBcc: autre@example.fr"}, 422)


def test_a_failure_is_tried_again_then_reported(api, buyer, admin, mails_on, smtp):
    settings, _ = smtp
    customer, address = buyer
    invoice = api.issued(customer)
    api("POST", f"/documents/{invoice}/mails", {"recipient": address, "subject": "Facture", "body": "Bonjour"}, 202)
    for _ in range(5):
        assert worker.send_next_document(admin, settings | {"mail.port": 1})
        assert not worker.send_next_document(admin, settings)  # not before its time
        execute("update billing.mailings set next_at = now() where true")
    assert not worker.send_next_document(admin, settings)
    assert levels(api, invoice) == [(0, "failed", False)]
    assert execute("select count(*) from core.notifications where tenant_id = %s and title like 'E-mail non envoyé%%'", api.tenant) == 1


def test_reminders_follow_each_other(api, buyer, admin, mails_on):
    customer, address = buyer
    invoice, old = late(api, customer, 7), late(api, customer, 200)
    assert remind(admin) == 0  # off by default
    automatic(api)
    assert remind(admin, NOON.replace(hour=22)) == 0 and remind(admin, NOON - timedelta(2)) == 0  # night, Sunday
    assert remind(admin) == 1 and remind(admin) == 0
    assert levels(api, invoice) == [(1, "queued", True)] and levels(api, old) == []  # already late when it was turned on
    execute("update billing.mailings set status = 'sent', sent_at = %s where tenant_id = %s", NOON, api.tenant)
    assert remind(admin, NOON + timedelta(13)) == 0 and remind(admin, NOON + timedelta(14)) == 1
    assert levels(api, invoice)[0] == (2, "queued", True)


def test_a_paid_or_held_invoice_is_left_alone(api, buyer, admin, mails_on, smtp):
    customer, address = buyer
    paid, held = late(api, customer, 8), late(api, customer, 8)
    automatic(api)
    api("PUT", f"/documents/{held}/reminders", {"held": True}, 204)
    assert remind(admin) == 1 and levels(api, held) == []
    execute("insert into billing.payments (tenant_id, invoice_id, amount, paid_on, method, created_by) values (%s, %s, 1468.45, '2026-02-01', 'transfer', gen_random_uuid())", api.tenant, paid)
    assert not worker.send_next_document(admin, smtp[0]) and levels(api, paid) == [(1, "cancelled", True)]


def test_a_missing_address_is_reported(api, customer, admin, mails_on):
    late(api, customer, 8)
    automatic(api)
    assert remind(admin) == 0
    assert execute("select count(*) from core.notifications where tenant_id = %s and title like 'Relance impossible%%'", api.tenant) == 1


def test_a_reminder_by_hand(api, buyer, mails_on):
    customer, address = buyer
    invoice = api.issued(customer)
    text = {"recipient": address, "subject": "Rappel", "body": "Bonjour", "level": 1}
    assert "retard" in api("POST", f"/documents/{invoice}/mails", text, 422)["detail"]
    execute("alter table billing.documents disable trigger protect_document")
    execute("update billing.documents set due_date = current_date - 3 where id = %s", invoice)
    execute("alter table billing.documents enable trigger protect_document")
    ready = api("GET", f"/documents/{invoice}/mails")["reminder"]
    assert ready["level"] == 1 and "{" not in ready["body"]
    api("POST", f"/documents/{invoice}/mails", text, 202)


def test_each_company_writes_its_texts(api, company, buyer):
    items = {t["code"]: t for t in api("GET", "/mail-templates")["items"]}
    assert len(items) == 6 and items["reminder_1"]["days"] == 7 and items["reminder_1"]["is_default"]
    text = {"subject": "Votre facture {numero}", "body": "Bonjour {client}"}
    api("PUT", "/mail-templates/invoice", text, 204)
    api("PUT", "/mail-templates/reminder_1", text | {"days": 21}, 422)  # not after the second
    api("PUT", "/mail-templates/reminder_2", text | {"days": None}, 204)  # not used
    invoice = api.issued(buyer[0])
    assert api("GET", f"/documents/{invoice}/mails")["message"]["body"] == f"Bonjour {CUSTOMER['name']}"
    api("DELETE", "/mail-templates/invoice", status=204)
    assert "pièce jointe" in api("GET", f"/documents/{invoice}/mails")["message"]["body"]


def test_rights(api, company, buyer, mails_on):
    invoice = api.issued(buyer[0])
    text = {"recipient": buyer[1], "subject": "Facture", "body": "Bonjour"}
    reader, stranger = company("manager"), company("employee")
    assert reader("GET", f"/documents/{invoice}/mails")["items"] == []
    reader("POST", f"/documents/{invoice}/mails", text, 403)
    reader("PUT", "/mail-templates/invoice", {"subject": "a", "body": "b"}, 403)
    stranger("GET", f"/documents/{invoice}/mails", status=403)
