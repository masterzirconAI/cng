"""Authentication boundary placeholder.

Production implementation must validate Supabase JWT signatures, issuer, audience,
expiry and trusted app_metadata. Never authorize from request-supplied tenant IDs.
"""
from fastapi import Header, HTTPException

async def require_pilot_operator(authorization: str | None = Header(default=None)) -> dict:
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="Bearer token required")
    raise HTTPException(status_code=501, detail="JWT verification is not configured; provisioning remains disabled")
