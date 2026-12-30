from fastapi import FastAPI, Response
from fastapi.middleware.cors import CORSMiddleware

from .config import get_settings
from .modules.accounts.router import router as accounts_router
from .modules.platform.router import router as platform_router

app = FastAPI(title="CNG Mini ERP", version="0.3.0")
app.add_middleware(
    CORSMiddleware,
    allow_origins=[o.strip() for o in get_settings().cors_origins.split(",") if o.strip()],
    allow_methods=["GET", "POST", "PATCH", "DELETE"],
    allow_headers=["Authorization", "Content-Type"],
)
app.include_router(accounts_router)
app.include_router(platform_router)


@app.get("/health")
def health():
    return {"status": "ok"}


@app.get("/ready")
def ready(response: Response):
    if get_settings().configured:
        return {"status": "ready"}
    response.status_code = 503
    return {"status": "not_configured"}
