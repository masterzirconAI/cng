"""Settings of the platform chosen by the Pilot, read again every minute."""
import time
from threading import Lock

from supabase import Client

_lock = Lock()
_values: dict = {}
_until = 0.0


def load(sb: Client) -> dict:
    global _values, _until
    with _lock:
        if time.monotonic() >= _until:
            _values = sb.schema("core").rpc("platform_settings", {}).execute().data
            _until = time.monotonic() + 60
        return _values


def forget() -> None:
    global _until
    with _lock:
        _until = 0.0
