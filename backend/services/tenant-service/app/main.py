from fastapi import FastAPI
from pydantic import BaseModel, Field
app = FastAPI(title="CNG Tenant Service", version="0.1.0")
class TenantCreate(BaseModel):
    legal_name: str = Field(min_length=2, max_length=200)
    slug: str = Field(pattern=r"^[a-z0-9]+(?:-[a-z0-9]+)*$")
    country_code: str = Field(default="FR", min_length=2, max_length=2)
@app.get("/health")
def health(): return {"status":"ok","service":"tenant-service"}
@app.get("/ready")
def ready(): return {"status":"ready","service":"tenant-service"}
@app.post("/v1/tenants", status_code=501)
def create_tenant(payload: TenantCreate):
    # Provisioning stays disabled until trusted Pilot auth, persistence and audit are implemented.
    return {"status":"not_implemented","message":"Tenant provisioning is planned for Sprint 1."}
