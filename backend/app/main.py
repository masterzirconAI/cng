from contextlib import asynccontextmanager

import yaml
from fastapi import FastAPI, Response
from fastapi.middleware.cors import CORSMiddleware

from . import contract, http, usage
from .config import get_settings
from .modules.ai.router import mine as agents_router
from .modules.ai.router import router as ai_router
from .modules.accounting.router import router as accounting_router
from .modules.accounts.router import router as accounts_router
from .modules.billing.router import router as billing_router
from .modules.crm.router import router as crm_router
from .modules.documents.router import router as documents_router
from .modules.documents.sharing import guests as guests_router
from .modules.documents.sharing import router as sharing_router
from .modules.documents.signing import router as signing_router
from .modules.documents.signing import signers as signers_router
from .modules.entities.router import router as entities_router
from .modules.exports.router import router as exports_router
from .modules.imports.router import router as imports_router
from .modules.integrations.router import router as integrations_router
from .modules.inventory.router import router as inventory_router
from .modules.members.router import router as members_router
from .modules.notifications.router import router as notifications_router
from .modules.payroll.router import router as payroll_router
from .modules.people.router import router as people_router
from .modules.platform.router import router as platform_router
from .modules.procurement.router import router as procurement_router
from .modules.projects.router import router as projects_router
from .modules.reports.router import router as reports_router
from .modules.settings.router import router as settings_router
from .modules.workflow.router import router as workflow_router
from .modules.workflow.structures import router as structures_router


@asynccontextmanager
async def lifespan(_: FastAPI):
    yield
    usage.flush()


app = FastAPI(title="CNG API", version="0.30.0", lifespan=lifespan)
http.install(app)
app.add_middleware(
    CORSMiddleware,
    allow_origins=[o.strip() for o in get_settings().cors_origins.split(",") if o.strip()],
    allow_methods=["GET", "POST", "PUT", "DELETE"],
    allow_headers=["Authorization", "Content-Type", "X-Request-ID"],
    expose_headers=["X-Request-ID", "Content-Disposition", "Retry-After", "X-Next"],
)
app.include_router(accounts_router)
app.include_router(platform_router)
app.include_router(entities_router)
app.include_router(settings_router)
app.include_router(members_router)
app.include_router(exports_router)
app.include_router(imports_router)
app.include_router(notifications_router)
app.include_router(integrations_router)
app.include_router(billing_router)
app.include_router(ai_router)
app.include_router(agents_router)
app.include_router(workflow_router)
app.include_router(structures_router)
app.include_router(documents_router)
app.include_router(sharing_router)
app.include_router(guests_router)
app.include_router(signing_router)
app.include_router(signers_router)
app.include_router(people_router)
app.include_router(payroll_router)
app.include_router(procurement_router)
app.include_router(inventory_router)
app.include_router(accounting_router)
app.include_router(crm_router)
app.include_router(projects_router)
app.include_router(reports_router)

contract.install(app)


@app.get("/openapi.yaml", include_in_schema=False)
def openapi_yaml():
    return Response(yaml.safe_dump(app.openapi(), sort_keys=False, allow_unicode=True), media_type="application/yaml")


@app.get("/health", tags=["health"])
def health():
    return {"status": "ok"}


@app.get("/ready", tags=["health"])
def ready(response: Response):
    if get_settings().configured:
        return {"status": "ready"}
    response.status_code = 503
    return {"status": "not_configured"}
