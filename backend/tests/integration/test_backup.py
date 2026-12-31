"""Backups, with a stand-in for the PostgreSQL programs. The real restoration is in docs/en/operations.md."""
import json

import pytest

from app import backup, mail, platform_settings, worker
from app.config import get_settings

from .conftest import execute
from .test_retention import archive, destroy, older, rules  # noqa: F401
from .test_sharing import shared  # noqa: F401


@pytest.fixture
def place(tmp_path, monkeypatch):
    monkeypatch.setenv("BACKUP_ROOT", str(tmp_path / "copies"))
    monkeypatch.setenv("BACKUP_DATABASE_URL", "postgresql://u:secret%21@localhost/postgres")
    get_settings.cache_clear()
    platform_settings.forget()
    calls = []

    def run(name, *arguments):
        calls.append((name, *arguments))
        for a in arguments:
            if a.startswith("--file="):
                open(a[7:], "w").write("dump")
        return ""
    monkeypatch.setattr(backup, "tool", run)
    execute("delete from core.backups where true")
    # Files that other runs left without their content would be reported, rightly.
    execute("alter table documents.document_versions disable trigger user")
    execute("update documents.document_versions set status = 'failed' where status = 'stored' and created_at < now() - interval '5 seconds' and true")
    execute("alter table documents.document_versions enable trigger user")
    yield tmp_path / "copies", calls
    execute("delete from core.setting_values where key like 'backup.%%'")
    get_settings.cache_clear()
    platform_settings.forget()


def last():
    return json.loads(execute("select to_jsonb(b)::text from core.backups b order by started_at desc limit 1"))


def test_the_dump_covers_every_schema():
    known = execute("""select string_agg(nspname, ',') from pg_namespace n where exists (select 1 from pg_class c where c.relnamespace = n.oid and c.relkind = 'r')
        and nspname not in ('auth', 'storage', 'vault', 'public', 'information_schema', 'extensions', 'realtime', '_realtime', 'supabase_functions', '_analytics', 'net', 'cron') and nspname not like 'pg\\_%%'""").split(",")
    assert set(known) <= set(backup.SCHEMAS)
    assert execute("select pg_get_triggerdef(oid) from pg_trigger where tgname = 'cng_activate_invited_memberships'").lower().split() == backup.AFTER.lower().split()


def test_a_backup_holds_each_file_once_and_is_checked(place, archive, admin):  # noqa: F811
    folder, calls = place
    assert backup.run_due(admin) is False  # nothing asked, nothing scheduled
    assert backup.run_due(admin, force=True)
    first = last()
    assert (first["status"], first["error"]) == ("done", None) and first["files_added"] >= 1
    assert "secret" not in str(calls)
    backup.check(first["name"])
    copy = next((folder / "files").rglob(f"*{archive.id}*/*.pdf"))
    copy.write_bytes(b"altered")
    with pytest.raises(backup.BackupError, match="altérés"):
        backup.check(first["name"])


def test_the_day_the_number_kept_and_what_was_destroyed(place, archive, admin, monkeypatch):  # noqa: F811
    folder, _ = place
    for key, value in (("enabled", "true"), ("hour", "0"), ("keep", "2")):
        execute("insert into core.setting_values (tenant_id, key, value) values (null, %s, %s::jsonb) on conflict (tenant_id, key) do update set value = excluded.value", f"backup.{key}", value)
    platform_settings.forget()
    assert backup.run_due(admin) is True and backup.run_due(admin) is False  # one a day
    rules(archive, GED=1)
    older(archive.id, 2)
    destroy(archive)
    while worker.delete_next(admin):
        pass
    assert list((folder / "files").rglob(f"*{archive.id}*/*.pdf"))
    names = iter(f"2090-01-0{n}-000000" for n in range(1, 9))

    class Clock(backup.datetime):
        @classmethod
        def now(cls, tz=None):
            return cls.strptime(next(names), "%Y-%m-%d-%H%M%S")
    monkeypatch.setattr(backup, "datetime", Clock)
    for _ in range(2):
        backup.run_due(admin, force=True)
    assert [p.name for p in backup.finished(folder)] == ["2090-01-01-000000", "2090-01-02-000000"]
    assert not list((folder / "files").rglob(f"*{archive.id}*/*.pdf"))  # no backup knows it any more


def test_a_failure_is_shown_and_sent(place, admin, platform, monkeypatch):
    def broken(*a):
        raise backup.BackupError("pg_dump : connexion refusée")
    sent = []
    monkeypatch.setattr(backup, "tool", broken)
    monkeypatch.setattr(mail, "send", lambda settings, to, subject, text: sent.append((to, text)))
    monkeypatch.setattr(platform_settings, "load", lambda sb: {"backup.keep": 3, "backup.alert_to": "alerte@example.fr", "mail.enabled": True})
    platform("POST", "/backups", status=202)
    platform("POST", "/backups", status=422)
    assert backup.run_due(admin) is True
    assert sent[0][0] == "alerte@example.fr" and "connexion refusée" in sent[0][1]
    found = platform("GET", "/backups")
    assert found["configured"] and (found["items"][0]["status"], found["items"][0]["error"]) == ("failed", "pg_dump : connexion refusée")
