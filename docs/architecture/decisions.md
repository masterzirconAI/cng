# Architecture decisions

1. **Multi-tenant:** one Supabase/PostgreSQL project initially, with tenant-scoped records and Row Level Security.
2. **Service ownership:** each backend service owns its data and migrations; cross-domain interactions use APIs/events rather than direct table writes.
3. **Portals:** Pilot administration, Tenant administration and Employee self-service are distinct React applications.
4. **Security:** deny by default, verified identity, explicit tenant context, audit trails and human approval for sensitive actions.
5. **Secrets:** environment variables locally and managed secret stores in hosted environments; never commit credentials.
6. **Delivery:** CI validation first; no production deployment in Sprint 0.
