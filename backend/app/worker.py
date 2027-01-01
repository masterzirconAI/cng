"""Background work, in its own process: `python -m app.worker`. Several can run at the same time."""
import logging
import signal
import subprocess
import threading
import time

from . import mail, platform_settings
from .backup import run_due
from .config import get_settings
from .modules.ai.embeddings import index_next
from .modules.ai.runner import run_next
from .modules.billing.router import document_pdf
from .modules.documents.reading import Unreadable, read
from .modules.documents.service import fetch
from .modules.documents.signing import seal_next, send_next_link
from .modules.documents.storage import open_storage
from .modules.procurement.pdf import render_order
from .modules.reports.mailing import send_next_report

log = logging.getLogger("cng.worker")
REMINDERS = 3600  # seconds between two looks at the dates
SCHEDULES = 60
AGENTS_PAUSE = 2
BACKUPS_PAUSE = 60
PAUSE = 5  # seconds between two looks at an empty queue


def read_next(sb) -> bool:
    """Reads one waiting document. False when there is none."""
    db = sb.schema("documents")
    job = db.rpc("claim_reading", {}).execute().data
    if not job:
        return False
    target = {"p_id": job["id"], "p_attempt": job["attempt"]}
    try:
        found = read(fetch(sb, job), job["mime_type"], job["languages"], job["max_pages"], job["page_timeout"])
    except Exception as exc:
        final = isinstance(exc, Unreadable)
        if not final:
            log.exception("Reading %s failed", job["id"])
        message = str(exc) if final else "La lecture a pris trop de temps." if isinstance(exc, subprocess.TimeoutExpired) else "La lecture a échoué."
        db.rpc("fail_reading", target | {"p_message": message, "p_final": final}).execute()
    else:
        db.rpc("finish_reading", target | {"p_engine": found.engine, "p_pages": found.pages, "p_confidence": found.confidence, "p_document_type": found.document_type,
                                           "p_text": found.text, "p_fields": found.fields}).execute()
        log.info("Read %s: %s, %s page(s)", job["id"], found.document_type, found.pages)
    return True


def send_next(sb, settings: dict) -> bool:
    """Sends one person what they have not read. False when there is nothing to send."""
    db = sb.schema("core")
    found = db.rpc("claim_email", {"p_delay_minutes": settings["mail.delay_minutes"]}).execute().data
    if not found:
        return False
    try:
        mail.send(settings, found["email"], *mail.notification(found["items"], get_settings().app_url))
        sent = True
    except Exception:  # tried again later, five times
        log.exception("An e-mail was not sent")
        sent = False
    db.rpc("finish_email", {"p_ids": found["ids"], "p_sent": sent}).execute()
    return True


def send_next_document(sb, settings: dict) -> bool:
    """Sends one quote, invoice or reminder to a customer, or one order to a supplier. False when there is nothing to send."""
    db = sb.schema("billing")
    job = db.rpc("claim_mailing", {}).execute().data
    if not job:
        return False
    try:
        if job.get("order_id"):
            order = sb.schema("procurement").rpc("order_document", {"p_tenant": job["tenant_id"], "p_actor": None, "p_id": job["order_id"]}).execute().data
            number, content = order["number"], render_order(order)
        else:
            number, content = document_pdf(sb, job["tenant_id"], job["document_id"])
        mail.send(settings, job["recipient"], job["subject"], job["body"], sender=job["sender"], reply_to=job["reply_to"] or "",
                  copy=job["reply_to"] if job["copy"] else "", pdf=(f"{number}.pdf", content))
    except Exception:  # tried again later, five times
        log.exception("Mailing %s was not sent", job["id"])
    else:
        db.rpc("finish_mailing", {"p_id": job["id"], "p_attempt": job["attempt"]}).execute()
    return True


def run_agents(url: str, key: str, stop: threading.Event, plans: bool = True) -> None:
    """In its own thread and with its own connection: an answer can take minutes, and nobody must wait for it. Only one thread `plans` the scheduled requests."""
    from supabase import create_client
    sb, next_schedules = create_client(url, key), 0.0
    while not stop.is_set():
        try:
            if plans and time.monotonic() >= next_schedules:
                next_schedules = time.monotonic() + SCHEDULES
                sb.schema("ai").rpc("run_schedules", {}).execute()
            busy = run_next(sb) or index_next(sb)
        except Exception:
            log.exception("Agents error")
            busy = False
        if not busy:
            stop.wait(AGENTS_PAUSE)


def run_backups(url: str, key: str, stop: threading.Event) -> None:
    """Also apart: copying the database and the files can take long."""
    from supabase import create_client
    sb = create_client(url, key)
    while not stop.wait(BACKUPS_PAUSE):
        try:
            run_due(sb)
        except Exception:
            log.exception("Backup error")


def delete_next(sb) -> bool:
    """Removes one file of a destroyed document. False when there is none."""
    db = sb.schema("documents")
    job = db.rpc("claim_deletion", {}).execute().data
    if not job:
        return False
    try:
        open_storage(job["provider"], sb).delete(job["storage_key"])
    except Exception:  # tried again in an hour
        log.exception("File %s was not deleted", job["id"])
    else:
        db.rpc("finish_deletion", {"p_id": job["id"]}).execute()
    return True


def main() -> None:
    from supabase import create_client
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(levelname)s %(message)s")
    logging.getLogger("httpx").setLevel(logging.WARNING)
    settings = get_settings()
    if not settings.configured:
        raise SystemExit("SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are required.")
    sb = create_client(settings.supabase_url, settings.supabase_service_role_key)
    stop = threading.Event()
    for name in (signal.SIGTERM, signal.SIGINT):
        signal.signal(name, lambda *_: stop.set())  # the current document is finished first
    for n in range(max(1, settings.ai_workers)):
        threading.Thread(target=run_agents, args=(settings.supabase_url, settings.supabase_service_role_key, stop, n == 0)).start()
    if settings.backup_root:
        threading.Thread(target=run_backups, args=(settings.supabase_url, settings.supabase_service_role_key, stop)).start()
    log.info("Worker started")
    next_reminders = 0.0
    while not stop.is_set():
        try:
            if time.monotonic() >= next_reminders:
                next_reminders = time.monotonic() + REMINDERS
                sb.schema("core").rpc("run_reminders", {}).execute()
                sb.schema("workflow").rpc("run_reminders", {}).execute()
                sb.schema("billing").rpc("run_reminders", {}).execute()
                sb.schema("hr").rpc("run_accruals", {}).execute()
                sb.schema("documents").rpc("run_signatures", {}).execute()
                sb.schema("documents").rpc("run_retention", {}).execute()
            chosen = platform_settings.load(sb)
            busy = chosen["mail.enabled"] and (send_next_document(sb, chosen) or send_next_link(sb, chosen) or send_next(sb, chosen) or send_next_report(sb, chosen))
            busy = seal_next(sb) or delete_next(sb) or read_next(sb) or busy
        except Exception:  # database unreachable: the job will be taken again
            log.exception("Worker error")
            busy = False
        if not busy:
            stop.wait(PAUSE)


if __name__ == "__main__":
    main()
