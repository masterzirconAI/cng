"""Copies of the database and of the files, and their restoration on an empty project.

    python -m app.backup now              makes one, whatever the settings say
    python -m app.backup list
    python -m app.backup check NAME       reads everything again and compares the fingerprints
    python -m app.backup restore NAME     fills an empty project: BACKUP_DATABASE_URL and the storage settings are those of the new one

A backup is a folder with two PostgreSQL dumps and the list of the files. The files never change, so all backups share one copy.
"""
import hashlib
import json
import logging
import os
import shutil
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import SplitResult, parse_qs, unquote, urlsplit

from . import mail, platform_settings
from .config import get_settings
from .modules.documents.storage import FileShare, MissingFile, open_storage

log = logging.getLogger("cng.backup")
SCHEMAS = ("private", "platform", "iam", "licensing", "core", "hr", "time_tracking", "finance", "procurement", "documents", "workflow", "ai", "audit", "payroll", "crm",
           "inventory", "projects", "billing", "reports", "supabase_migrations")
ACCOUNTS = ("auth.users", "auth.identities", "auth.mfa_factors")  # the rest of this schema belongs to Supabase
# The only object of CNG outside of its own schemas.
AFTER = """create trigger cng_activate_invited_memberships after update of email_confirmed_at on auth.users
  for each row execute function private.activate_invited_memberships()"""


class BackupError(Exception):
    pass


def database() -> tuple[SplitResult, str]:
    url = urlsplit(get_settings().backup_database_url.get_secret_value())
    if not url.hostname:
        raise BackupError("BACKUP_DATABASE_URL n'est pas rempli.")
    return url, unquote(url.path.lstrip("/")) or "postgres"


def tool(name: str, *arguments: str) -> str:
    """Runs a PostgreSQL command. The password goes through the environment: the list of processes is public."""
    url, base = database()
    environment = os.environ | {"PGHOST": url.hostname, "PGPORT": str(url.port or 5432), "PGUSER": unquote(url.username or "postgres"), "PGPASSWORD": unquote(url.password or ""),
                                "PGDATABASE": base, "PGSSLMODE": parse_qs(url.query).get("sslmode", ["prefer" if url.hostname in ("localhost", "127.0.0.1", "::1") else "require"])[0]}
    try:
        done = subprocess.run([name, *arguments], env=environment, capture_output=True, text=True)
    except FileNotFoundError as exc:
        raise BackupError(f"Le programme {name} manque sur le serveur.") from exc
    if done.returncode:
        raise BackupError(f"{name} : {done.stderr.strip()[-400:]}")
    return done.stdout


def root() -> Path:
    if not get_settings().backup_root:
        raise BackupError("BACKUP_ROOT n'est pas rempli.")
    path = Path(get_settings().backup_root).resolve()
    path.mkdir(parents=True, exist_ok=True)
    return path


def fingerprint(path: Path) -> str:
    with open(path, "rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def finished(folder: Path) -> list[Path]:
    return sorted(p for p in folder.glob("20*") if (p / "backup.json").exists())


def make(sb, keep: int) -> dict:
    """Creates a backup and removes the oldest ones. A folder without backup.json was interrupted."""
    folder = root()
    name = datetime.now(timezone.utc).strftime("%Y-%m-%d-%H%M%S")
    target, copies = folder / name, FileShare(str(folder / "files"))
    target.mkdir(mode=0o700)
    # The files are listed after the database: each one that the dump knows is in the copy.
    tool("pg_dump", "--format=custom", "--no-owner", f"--file={target / 'cng.dump'}", *(f"--schema={s}" for s in SCHEMAS))
    tool("pg_dump", "--format=custom", "--no-owner", "--data-only", f"--file={target / 'accounts.dump'}", *(f"--table={t}" for t in ACCOUNTS))
    kept, added, problems, after = [], 0, [], None
    while rows := sb.schema("documents").rpc("all_files", {"p_after": after, "p_limit": 500}).execute().data:
        after = rows[-1]["id"]
        for row in rows:
            key = row["storage_key"]
            if row["status"] == "deleted":
                kept.append(row)  # its copy goes with the last backup made before its destruction
                continue
            if not copies.path(key).exists():
                try:
                    content = open_storage(row["provider"], sb).get(key)
                except MissingFile:
                    problems.append(key)
                    continue
                if hashlib.sha256(content).hexdigest() != row["checksum"]:
                    problems.append(key)
                    continue
                copies.put(key, content, row["mime_type"])
                added += 1
            kept.append(row)
    files = [{k: r[k] for k in ("storage_key", "checksum", "mime_type")} for r in kept if r["status"] == "stored"]
    size = sum((target / d).stat().st_size for d in ("cng.dump", "accounts.dump"))
    description = {"name": name, "database_bytes": size, "dumps": {d: fingerprint(target / d) for d in ("cng.dump", "accounts.dump")}, "files": files, "problems": problems}
    (target / "backup.json").write_text(json.dumps(description))
    done = finished(folder)
    for old in done[:-keep]:
        shutil.rmtree(old)
    oldest = datetime.strptime(finished(folder)[0].name, "%Y-%m-%d-%H%M%S").replace(tzinfo=timezone.utc)
    for row in kept:
        if row["status"] == "deleted" and datetime.fromisoformat(row["deleted_at"]) < oldest:
            copies.delete(row["storage_key"])
    if problems:
        raise BackupError(f"Sauvegarde {name} faite, mais {len(problems)} fichier(s) manquent ou sont altérés, dont {problems[0]}")
    return {"p_name": name, "p_database_bytes": size, "p_files": len(files), "p_files_added": added}


def check(name: str) -> dict:
    folder = root()
    description = json.loads((folder / name / "backup.json").read_text())
    copies, wrong = FileShare(str(folder / "files")), []
    for dump, expected in description["dumps"].items():
        if fingerprint(folder / name / dump) != expected:
            wrong.append(dump)
    for file in description["files"]:
        path = copies.path(file["storage_key"])
        if not path.exists() or fingerprint(path) != file["checksum"]:
            wrong.append(file["storage_key"])
    if wrong:
        raise BackupError(f"{len(wrong)} élément(s) absents ou altérés, dont {wrong[0]}")
    return description


def restore(name: str, sb) -> int:
    """Only on a project where CNG was never installed: nothing is ever replaced."""
    description, folder, settings, (_, base) = check(name), root(), get_settings(), database()
    if tool("psql", "-Atc", "select to_regnamespace('platform') is not null or exists (select 1 from auth.users)").strip() != "f":
        raise BackupError("Cette base n'est pas vide : la restauration est refusée.")
    # The files first: if something stops, the same command can be run again.
    copies, storage = FileShare(str(folder / "files")), open_storage(settings.storage_provider, sb)
    for file in description["files"]:
        try:
            present = hashlib.sha256(storage.get(file["storage_key"])).hexdigest() == file["checksum"]
        except MissingFile:
            present = False
        if not present:
            storage.put(file["storage_key"], copies.get(file["storage_key"]), file["mime_type"])
    tool("pg_restore", "--exit-on-error", "--no-owner", "--data-only", "--single-transaction", f"--dbname={base}", str(folder / name / "accounts.dump"))
    tool("psql", "-v", "ON_ERROR_STOP=1", "-c", "create schema if not exists extensions", "-c", "create extension if not exists vector with schema extensions")
    tool("pg_restore", "--exit-on-error", "--no-owner", "--single-transaction", f"--dbname={base}", str(folder / name / "cng.dump"))
    tool("psql", "-v", "ON_ERROR_STOP=1", "-c", AFTER, "-c", "notify pgrst, 'reload schema'")
    # Every file is now in the storage of the new project, wherever it was before.
    tool("psql", "-v", "ON_ERROR_STOP=1", "-c", "begin", "-c", "alter table documents.document_versions disable trigger protect_version",
         "-c", f"update documents.document_versions set storage_provider = '{settings.storage_provider}' where status = 'stored'",
         "-c", "alter table documents.document_versions enable trigger protect_version", "-c", "commit")
    return len(description["files"])


def run_due(sb, force: bool = False) -> bool:
    """Makes the backup of the day, or the one asked by the Pilot. False when there is none to make."""
    db = sb.schema("core")
    job = db.rpc("claim_backup", {"p_force": force}).execute().data
    if not job:
        return False
    settings = platform_settings.load(sb)
    result, error = {"p_name": None, "p_database_bytes": None, "p_files": None, "p_files_added": None}, None
    try:
        result = make(sb, int(settings["backup.keep"]))
        log.info("Backup %s done, %s new file(s)", result["p_name"], result["p_files_added"])
    except Exception as exc:
        log.exception("The backup failed")
        error = str(exc) if isinstance(exc, BackupError) else f"Erreur inattendue : {type(exc).__name__}"
        if settings["backup.alert_to"] and settings["mail.enabled"]:
            try:
                mail.send(settings, settings["backup.alert_to"], "La sauvegarde de CNG a échoué", f"Bonjour,\n\n{error}\n\nCNG réessaiera dans une heure. Le détail est dans Administration, Activité.")
            except Exception:
                log.exception("The alert was not sent")
    db.rpc("finish_backup", {"p_id": job, "p_error": error, **result}).execute()
    if error and force:
        raise BackupError(error)
    return True


def main() -> None:
    from supabase import create_client
    logging.basicConfig(level=logging.INFO, format="%(message)s")
    logging.getLogger("httpx").setLevel(logging.WARNING)
    settings = get_settings()
    sb = create_client(settings.supabase_url, settings.supabase_service_role_key)
    match sys.argv[1:]:
        case ["now"]:
            print("Sauvegarde faite." if run_due(sb, True) else "Une sauvegarde est déjà en cours.")
        case ["list"]:
            print("\n".join(p.name for p in finished(root())) or "Aucune sauvegarde.")
        case ["check", name]:
            print(f"Sauvegarde intacte, {len(check(name)['files'])} fichier(s).")
        case ["restore", name]:
            print(f"Restauration faite, {restore(name, sb)} fichier(s). Vérifiez maintenant une connexion et un document.")
        case _:
            raise SystemExit(__doc__)


if __name__ == "__main__":
    try:
        main()
    except BackupError as exc:
        raise SystemExit(str(exc)) from exc
