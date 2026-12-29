from pydantic import BaseModel, Field

class TenantProvisionRequest(BaseModel):
    legal_name: str = Field(min_length=2, max_length=200)
    slug: str = Field(pattern=r"^[a-z0-9]+(?:-[a-z0-9]+)*$", max_length=80)
    package_code: str = Field(pattern=r"^(starter|medium|enterprise)$")
    country_code: str = Field(default="FR", min_length=2, max_length=2)

class TenantProvisionResponse(BaseModel):
    status: str
    message: str
