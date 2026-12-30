"""Background work, in its own process: `python -m app.worker`. Several can run at the same time."""
import logging
import signal
import subprocess
import threading
import time

from . import mail
from .config import get_settings
from .modules.documents.reading import Unreadable, read
from .modules.documents.service import fetch

log = logging.getLogger("cng.worker")
REMINDERS = 3600  # seconds between two looks at the dates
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


def send_next(sb, settings, delay_minutes: int = 5) -> bool:
    """Sends one person what they have not read. False when there is nothing to send."""
    db = sb.schema("core")
    found = db.rpc("claim_email", {"p_delay_minutes": delay_minutes}).execute().data
    if not found:
        return False
    try:
        mail.send(settings, found["email"], *mail.notification(found["items"], settings.app_url))
        sent = True
    except Exception:  # tried again later, five times
        log.exception("An e-mail was not sent")
        sent = False
    db.rpc("finish_email", {"p_ids": found["ids"], "p_sent": sent}).execute()
    return True


def main() -> None:
    from supabase import create_client
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(levelname)s %(message)s")
    logging.getLogger("httpx").setLevel(logging.WARNING)
    settings = get_settings()
    if not settings.configured:
        raise SystemExit("SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are required.")
    if settings.smtp_host and not settings.smtp_from:
        raise SystemExit("SMTP_FROM is required with SMTP_HOST.")
    sb = create_client(settings.supabase_url, settings.supabase_service_role_key)
    stop = threading.Event()
    for name in (signal.SIGTERM, signal.SIGINT):
        signal.signal(name, lambda *_: stop.set())  # the current document is finished first
    log.info("Worker started%s", "" if settings.smtp_host else ", without e-mail: SMTP_HOST is empty")
    next_reminders = 0.0
    while not stop.is_set():
        try:
            if time.monotonic() >= next_reminders:
                next_reminders = time.monotonic() + REMINDERS
                sb.schema("core").rpc("run_reminders", {}).execute()
            busy = bool(settings.smtp_host) and send_next(sb, settings)
            busy = read_next(sb) or busy
        except Exception:  # database unreachable: the job will be taken again
            log.exception("Worker error")
            busy = False
        if not busy:
            stop.wait(PAUSE)


if __name__ == "__main__":
    main()
