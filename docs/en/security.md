# Security

## Signing in

- Supabase Auth keeps the passwords. Its server checks each session, on every API call.
- Two-factor authentication uses codes from a telephone application (TOTP). Anyone can enable it in « Mon compte ».
- The Pilot can require it for operators (`security.mfa_operators`) and each tenant for its members (`security.mfa_required`). Both are off by default.
- Once enabled or required, a session without the second factor is refused by the API **and** by a restrictive RLS policy, so a direct call to the database gives nothing either.
- When a telephone is lost, an operator removes the factor. The audit log keeps a trace.

## Rights

- Code checks permissions, never role names. A role is a set of permissions, given for a whole tenant or for one entity.
- Nobody can give more rights than they have, change their own access or approve their own request.
- The package of the tenant is enforced by the server. Without a module, its data stays readable but no longer changes.

## Isolation

- RLS is enabled on every business table, with the tenant of the row.
- The `service_role` key bypasses RLS. Only the API and the worker have it. Every route that uses it checks the caller first, and SQL functions check again.
- `backend/tests/db` and `backend/tests/integration` try to cross tenants, entities and roles.

- `test_api_security.py` calls every route without a session, then as the administrator of another tenant. It also checks grants, RLS and `search_path` in the database. New routes are covered automatically.

## Abuse of the API

- Each account and API key has a limit per minute (platform setting). Each address has one too, for guests, signers, key exchange and refused sessions: `REQUESTS_PER_ADDRESS`. Both are counted in each API process.
- A request without a file is limited to 1 MB, one with a file to 26 MB, even when it does not declare its size.
- Accounts come from invitations only. Public sign-up must be off in Supabase Auth, with passwords of 12 characters or more: `supabase/config.toml` does it locally, the [deployment guide](deployment.md) for a hosted project.

## Data

- Issued invoices, posted entries and audit events cannot change. Triggers refuse it, even for the API.
- Files are private. The API checks the rights and the SHA-256 fingerprint at every read. The type is checked from the content, not from the name.
- A guest link holds a 256-bit secret, stored as a hash only, with an expiry date. The guest sees pages as watermarked images. This discourages copying but does not prevent it.
- Salaries are never written in the audit log or in e-mails.

## AI

- Off by default. It needs the Pilot, the tenant and a licence for the person.
- Up to four agents work at the same time for one request, with the same rights and budgets. A monthly budget can then be exceeded by the calls in progress.
- Answers are marked `ai_generated` in the API and announced as such on the screen.
- An agent has the rights of the person who asks. It cannot write: it proposes, and the person approves.
- Documents are cut into passages and searched by words on the server: nothing is sent out. Search by meaning also sends the passages and the questions to the provider of the embedding model. The tenant turns it on separately, and its vectors are erased when it turns it off.
- A search first keeps the documents the person can read, then ranks their passages. Confidential, HR and payroll documents stay out of what agents read and what is sent to a provider, unless both the tenant and the operator allow it. A text whose reading was refused by a person is never used.
- An answer keeps the passages it quotes. They are shown only while the person can still read the document, and erased with the exchange or with the document. References to passages the agent never received are removed.
- Confidential data goes only to a provider approved for it by both the tenant and the Pilot.

## Secrets

`SUPABASE_SERVICE_ROLE_KEY`, `SMTP_PASSWORD`, `SEAL_PASSWORD`, `S3_SECRET_KEY`, `AZURE_CONNECTION_STRING`, `BACKUP_DATABASE_URL` and `AI_KEYS` stay in the environment of the server. They are never in Git, in the browser, in a setting or in an API answer. To replace one, change it at its provider, update the environment, then restart the API and the worker.

## Known gaps

- No single sign-on, no recovery codes for the second factor.
- No external penetration test. It is recommended before the first customer.
- The limits of requests are not shared between several API processes. Add one in the proxy when there is more than one.
- Pillow 13.0.0 is reported for CVE-2026-137940 (`ImageMath`). No fixed version existed on 30 December 2026. CNG does not use `ImageMath`.
