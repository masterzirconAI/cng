"""How much the API is used: counted in memory, written to the database every 30 seconds.

A crash loses at most the last 30 seconds. These figures are for monitoring, not for invoicing.
"""
import logging
from datetime import datetime, timezone
from threading import Lock, Timer

from supabase import create_client

from .config import get_settings

log = logging.getLogger("cng.usage")
INTERVAL = 30
MAX_LINES = 20_000  # the database is down: stop counting rather than fill the memory
_lines: dict[tuple, list] = {}
_lock = Lock()
_timer: Timer | None = None


def count(user_id: str, tenant_id: str | None, method: str, route: str, status: int, ms: float) -> None:
    global _timer
    if not get_settings().configured:
        return
    hour = datetime.now(timezone.utc).replace(minute=0, second=0, microsecond=0).isoformat()
    key = (hour, tenant_id, user_id, method, route, status)
    with _lock:
        if key not in _lines and len(_lines) >= MAX_LINES:
            return
        line = _lines.setdefault(key, [0, 0.0])
        line[0] += 1
        line[1] += ms
        if _timer is None:
            _timer = Timer(INTERVAL, flush)
            _timer.daemon = True
            _timer.start()


def flush() -> None:
    global _timer
    with _lock:
        lines = dict(_lines)
        _lines.clear()
        if _timer:
            _timer.cancel()
        _timer = None
    if not lines:
        return
    names = ("at", "tenant_id", "user_id", "method", "route", "status")
    rows = [dict(zip(names, key)) | {"requests": n, "duration_ms": round(ms, 1)} for key, (n, ms) in lines.items()]
    settings = get_settings()
    try:
        sb = create_client(settings.supabase_url, settings.supabase_service_role_key)
        sb.schema("platform").rpc("record_usage", {"p_rows": rows}).execute()
    except Exception:  # monitoring must never break the API
        log.warning("Usage of %s lines was not recorded", len(rows), exc_info=True)
