# Sprint 1 — Platform governance and security

## Scope
- Register Pilot operators separately from tenant memberships.
- Create tenant, subscription and default settings atomically through a guarded database function.
- Model tenant invitations with hashed tokens and expiry.
- Keep invitation delivery and acceptance in a trusted backend workflow.

## Authorization rules
- A Pilot operator is an explicit row in `pilot.platform_operators`; a client-supplied role is never trusted.
- Tenant scope is derived from a verified JWT app_metadata claim and checked by RLS.
- Tenant provisioning is denied unless `auth.uid()` maps to an active Pilot operator.
- No service-role key may be exposed to a browser.

## Remaining before production
- Provision the first Pilot administrator through a controlled out-of-band procedure.
- Verify JWT issuer, audience, signature and claims at the API boundary.
- Implement invitation token generation, one-time acceptance, expiry and email delivery.
- Add RLS negative tests for cross-tenant access and role escalation.
- Review security-definer ownership, grants, search_path and Supabase deployment behavior.
- Add rate limiting, idempotency, audit coverage and operational alerting.
