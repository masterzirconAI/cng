from fastapi.testclient import TestClient
from app.main import app
client=TestClient(app)
def test_health():
    response=client.get("/health")
    assert response.status_code==200
    assert response.json()["service"]=="tenant-service"

from pydantic import ValidationError
from app.schemas import TenantProvisionRequest, InviteTenantAdminRequest

def test_tenant_request_rejects_invalid_slug():
    try:
        TenantProvisionRequest(legal_name="Example SAS", slug="Invalid Slug", package_code="starter")
        assert False, "invalid slug should fail validation"
    except ValidationError:
        assert True

def test_tenant_request_accepts_supported_package():
    request = TenantProvisionRequest(legal_name="Example SAS", slug="example-sas", package_code="starter")
    assert request.country_code == "FR"

def test_invitation_requires_valid_email():
    try:
        InviteTenantAdminRequest(email="not-an-email")
        assert False, "invalid email should fail validation"
    except ValidationError:
        assert True
