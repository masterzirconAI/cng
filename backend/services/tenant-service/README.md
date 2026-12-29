# Tenant service

Owns tenant lifecycle and tenant metadata. Provisioning must be performed by a trusted server-side identity with audit logging; never accept tenant IDs as authorization proof from a browser.

Run: `uvicorn app.main:app --reload --port 8001`
