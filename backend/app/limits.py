"""Requests allowed per minute for each caller, counted by each API process."""
import time
from threading import Lock

from fastapi import HTTPException, Request

from .config import get_settings

_lock = Lock()
_minute = 0
_counts: dict[str, int] = {}


def _refuse(now: float) -> HTTPException:
    return HTTPException(429, "Trop de requêtes. Réessayez dans une minute.", {"Retry-After": str(60 - int(now % 60))})


def check(caller: str, limit: int) -> None:
    global _minute
    now = time.time()
    with _lock:
        if int(now // 60) != _minute:
            _minute = int(now // 60)
            _counts.clear()
        _counts[caller] = _counts.get(caller, 0) + 1
        if _counts[caller] > limit:
            raise _refuse(now)


def reached(caller: str, limit: int) -> None:
    """Refuses like `check`, without counting this request."""
    now = time.time()
    with _lock:
        if int(now // 60) == _minute and _counts.get(caller, 0) >= limit:
            raise _refuse(now)


def address(request: Request) -> str:
    return request.client.host if request.client else "unknown"


def visitor(request: Request) -> None:
    """For endpoints without an account. One address must not use up what all the others share."""
    check(f"visitor:{address(request)}", get_settings().requests_per_address)
