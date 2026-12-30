from fastapi import FastAPI, Request, Response
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from supabase import PostgrestAPIError

from .config import get_settings
from .modules.accounts.router import router as accounts_router
from .modules.billing.router import router as billing_router
from .modules.entities.router import router as entities_router
from .modules.members.router import router as members_router
from .modules.platform.router import router as platform_router

app = FastAPI(title="CNG Mini ERP", version="0.4.0")
app.add_middleware(
    CORSMiddleware,
    allow_origins=[o.strip() for o in get_settings().cors_origins.split(",") if o.strip()],
    allow_methods=["GET", "POST", "PUT", "DELETE"],
    allow_headers=["Authorization", "Content-Type"],
)
app.include_router(accounts_router)
app.include_router(platform_router)
app.include_router(entities_router)
app.include_router(members_router)
app.include_router(billing_router)

DATABASE_ERRORS = {
    "42501": (403, "Accès refusé."),
    "P0002": (404, None),
    "P0001": (422, None),  # business rule: the database message is written for the user
    "23514": (422, "Une valeur n'est pas autorisée."),
}


@app.exception_handler(PostgrestAPIError)
def database_error(_: Request, exc: PostgrestAPIError):
    if exc.code not in DATABASE_ERRORS:
        raise exc
    status, detail = DATABASE_ERRORS[exc.code]
    return JSONResponse({"detail": detail or exc.message}, status)


@app.get("/health")
def health():
    return {"status": "ok"}


@app.get("/ready")
def ready(response: Response):
    if get_settings().configured:
        return {"status": "ready"}
    response.status_code = 503
    return {"status": "not_configured"}
