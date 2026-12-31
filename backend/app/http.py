"""Conventions shared by every endpoint: request id, access log and error format.

Errors are always {"detail": ..., "code": "...", "request_id": "..."}.
"""
import json
import logging
import re
import time
from uuid import uuid4

from fastapi import FastAPI, Request
from fastapi.encoders import jsonable_encoder
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from starlette.datastructures import Headers
from starlette.exceptions import HTTPException
from supabase import PostgrestAPIError

from . import usage

log = logging.getLogger("cng.access")
MAX_BODY = 1024 * 1024  # any request without a file
MAX_UPLOAD = 26 * 1024 * 1024  # a 25 MB document and its form
REQUEST_ID = re.compile(r"[A-Za-z0-9_-]{8,64}")

TOO_LARGE = "La requête est trop volumineuse."

CODES = {400: "bad_request", 401: "unauthenticated", 403: "forbidden", 404: "not_found", 405: "method_not_allowed", 409: "conflict", 413: "too_large",
         422: "invalid_request", 429: "rate_limited", 500: "internal_error", 502: "upstream_error", 503: "unavailable"}

DATABASE_ERRORS = {
    "42501": (403, "Accès refusé."),
    "P0002": (404, None),
    "P0001": (422, None),  # business rule: the database message is written for the user
    "23514": (422, "Une valeur n'est pas autorisée."),
}


def error(request: Request, status: int, detail, headers=None) -> JSONResponse:
    code = CODES.get(status, "error")
    return JSONResponse({"detail": detail, "code": code, "request_id": request.state.request_id}, status, headers)


def http_error(request: Request, exc: HTTPException):
    return error(request, exc.status_code, exc.detail, exc.headers)


def validation_error(request: Request, exc: RequestValidationError):
    # "input" is left out: it would send the submitted values back, and into logs.
    return error(request, 422, jsonable_encoder([{k: e[k] for k in ("loc", "msg", "type")} for e in exc.errors()]))


def database_error(request: Request, exc: PostgrestAPIError):
    if exc.code not in DATABASE_ERRORS:
        raise exc
    status, detail = DATABASE_ERRORS[exc.code]
    return error(request, status, detail or exc.message)


def allowed(headers) -> int:
    return MAX_UPLOAD if headers.get("content-type", "").lower().startswith("multipart/form-data") else MAX_BODY


class BodyLimit:
    """Counts what really arrives: a request sent by pieces does not declare its size."""

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            return await self.app(scope, receive, send)
        left = allowed(Headers(scope=scope))

        async def counted():
            nonlocal left
            message = await receive()
            left -= len(message.get("body", b""))
            if left < 0:
                raise HTTPException(413, TOO_LARGE)
            return message
        await self.app(scope, counted, send)


async def request_context(request: Request, call_next):
    given = request.headers.get("x-request-id", "")
    request.state.request_id = given if REQUEST_ID.fullmatch(given) else str(uuid4())
    start = time.perf_counter()
    length = request.headers.get("content-length", "")
    try:
        if length.isdigit() and int(length) > allowed(request.headers):
            response = error(request, 413, TOO_LARGE)
        else:
            response = await call_next(request)
    except Exception:
        log.exception("Unhandled error, request %s", request.state.request_id)
        response = error(request, 500, "Une erreur inattendue est survenue.")
    response.headers["X-Request-ID"] = request.state.request_id
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Referrer-Policy"] = "no-referrer"
    response.headers["X-Frame-Options"] = "DENY"
    if request.url.path.startswith("/api/"):  # not for the pages of the documentation
        response.headers.setdefault("Cache-Control", "no-store")
        response.headers["Content-Security-Policy"] = "default-src 'none'; frame-ancestors 'none'"
    route = getattr(request.scope.get("route"), "path", None)
    ms = round((time.perf_counter() - start) * 1000, 1)
    if route and (user_id := getattr(request.state, "user_id", None)):
        tenant_id = request.path_params.get("tenant_id")
        usage.count(user_id, tenant_id and str(tenant_id), request.method, route, response.status_code, ms)
    log.info(json.dumps({  # the route template, not the URL: no identifier or query in the logs
        "request_id": request.state.request_id, "method": request.method, "route": route,
        "status": response.status_code, "ms": ms,
    }))
    return response


def install(app: FastAPI) -> None:
    # uvicorn only configures its own loggers.
    if not log.handlers:
        log.addHandler(logging.StreamHandler())
    log.setLevel(logging.INFO)
    app.add_middleware(BodyLimit)  # inside the next one
    app.middleware("http")(request_context)
    app.add_exception_handler(HTTPException, http_error)
    app.add_exception_handler(RequestValidationError, validation_error)
    app.add_exception_handler(PostgrestAPIError, database_error)
