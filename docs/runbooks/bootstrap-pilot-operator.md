# Bootstrap the first Pilot operator (non-production)

This is an out-of-band administrative step. Do not expose the Supabase service-role key to the browser or commit it to Git.

1. Start a local/non-production Supabase project and apply migrations in timestamp order.
2. Create the initial Pilot administrator in Supabase Auth using the dashboard or a secure admin workflow.
3. Copy the Auth user's UUID from the Auth users screen.
4. Run this SQL as a trusted database administrator, replacing the placeholder with that UUID:

```sql
insert into pilot.platform_operators (user_id, role, is_active)
values ('00000000-0000-0000-0000-000000000000', 'pilot_admin', true)
on conflict (user_id) do update set role = excluded.role, is_active = true;
```

5. Configure the Tenant Service with `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY` and `CORS_ORIGINS` using the local environment, not Git.
6. Configure both Vite portals with `VITE_SUPABASE_URL`, `VITE_SUPABASE_ANON_KEY` and `VITE_CNG_API_URL`.
7. Configure Supabase Auth SMTP, Site URL and allowed redirect URLs for invitation delivery.
8. Sign in to the Pilot Portal, create a tenant and invite its administrator.
9. The invited administrator confirms the email, then signs in to the Tenant Portal. The database trigger activates the membership after email confirmation.

## Local commands

Tenant Service:
```bash
cd backend/services/tenant-service
python -m venv .venv
. .venv/bin/activate
pip install -r requirements.txt
uvicorn app.main:app --reload --port 8001
```

Pilot Portal:
```bash
cd frontend/pilot-portal
cp .env.example .env.local
npm install
npm run dev
```

Tenant Portal:
```bash
cd frontend/tenant-portal
cp .env.example .env.local
npm install
npm run dev -- --port 5174
```

## Important
The invitation mail, callback and tenant sign-in require correct Supabase Auth configuration. Do not test with production data until the migration and RLS behavior have been reviewed. The current tenant context helper selects the first active membership; multi-company tenant switching is a later enhancement.
