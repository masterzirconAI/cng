# Developer guide

The commands to start the project are in the [main README](../../README.md).

## Adding a feature

1. **Migration** in `supabase/migrations/`. Never edit one that is already installed somewhere.
   - Tables: `tenant_id`, RLS enabled, a read policy, and no write access for `authenticated`.
   - Writes: one `security definer` function per action, with `set search_path = ''`, first parameters `p_tenant, p_actor`, and `private.require_right(...)` as its first line.
   - `grant execute` to `service_role` only.
2. **API** in `backend/app/modules/`. Declare the rights with `require("permission", feature="module")`. The contract and the « About API » page show them automatically.
3. **Tests** in `backend/tests/integration/`: the normal case, a refused right, another tenant.
4. **Screen** in `frontend/src/`, shown by `pages/Workspace.tsx`. Its place in the menu and the rights to see it are in `shell/navigation.ts`.
5. **Documentation**: the functional checklist, and the changelog of the API in `AboutApi.tsx`.

## Conventions

- Interface texts are in French. Code, comments and API descriptions are in English.
- Use `billing.today()` in SQL, not `current_date`: dates are those of Paris.
- A choice that a customer may want to change is a row in `core.settings`, with a type, limits and a default value. A secret is never a setting.
- A new schema must be added to `supabase/config.toml` and to the list in the [deployment guide](deployment.md).
- Error codes raised in SQL: `42501` gives 403, `P0002` gives 404, `P0001` and `23514` give 422.

## Tests

```bash
cd backend
pytest                      # without a database, tests that need one are skipped
pytest tests/integration    # with TEST_DATABASE_URL, SUPABASE_URL and both keys
```

They create data. Never run them on a production project. GitHub Actions runs the build, all tests against a local Supabase, the audit of dependencies and the build of the images.
