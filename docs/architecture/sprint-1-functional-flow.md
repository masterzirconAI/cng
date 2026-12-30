# Sprint 1 functional flow

## Pilot tenant lifecycle
1. Pilot operator signs in through Supabase Auth.
2. Tenant Service validates the access token with Supabase Auth.
3. Tenant Service verifies the user in `pilot.platform_operators` and checks `is_active`.
4. Pilot selects a package from the active package catalogue.
5. The backend calls the restricted provisioning RPC with the verified operator UUID.
6. The RPC creates the tenant, subscription, default settings and audit event atomically.
7. Pilot selects the tenant and submits the tenant administrator email.
8. Supabase Auth sends an invitation; the backend creates an `iam.tenant_memberships` record with `tenant_admin` and `invited` status.

## Operational prerequisites
- Apply both governance migrations in a local/non-production Supabase environment.
- Configure Auth email SMTP, site URL and redirect allow-list.
- Bootstrap the first Pilot operator through a controlled administrative procedure.
- Configure the API server environment and Vite public environment values.

## Explicit limitations
The invitation acceptance callback is handled by Supabase Auth email confirmation. The Tenant Portal now supports sign-in and displays the authenticated user's active tenant membership. Multi-company tenant switching, tenant portal business APIs and role-specific feature permissions remain follow-up work. No production deployment is part of this PR.
