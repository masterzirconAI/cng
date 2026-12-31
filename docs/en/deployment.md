# Deployment

The images and `docker-compose.yml` run on one server. The database, the accounts and, by default, the files stay on Supabase. Nothing here is deployed automatically.

## 1. Database

1. Apply the files of `supabase/migrations/` in order, for example with `supabase db push`. **Back up first** and try on a copy: the AI and workflow migrations drop empty draft tables. The `vector` extension is created by them.
2. In the Data API settings, expose only: `platform`, `iam`, `licensing`, `audit`, `billing`, `core`, `documents`, `hr`, `procurement`, `inventory`, `finance`, `crm`, `projects`, `reports`, `payroll`, `ai` and `workflow`.
3. In the Auth settings, set the site URL and the redirect URL to the address of the application, configure an SMTP server, enable TOTP, **disable public sign-up** and require passwords of at least 12 characters. Then check: `curl -X POST "$SUPABASE_URL/auth/v1/signup" -H "apikey: $SUPABASE_ANON_KEY" -d '{"email":"a@example.com","password":"a-long-password"}'` must answer `signup_disabled`.

## 2. Configuration

Create `.env` next to `docker-compose.yml`, readable by its owner only. It is ignored by Git.

| Variable | Value |
|---|---|
| `SUPABASE_URL` | Address of the project |
| `SUPABASE_ANON_KEY` | Public key, built into the web image |
| `SUPABASE_SERVICE_ROLE_KEY` | Secret key, for the API and the worker only |
| `APP_URL`, `CORS_ORIGINS` | Public address of the application, with `https://` |
| `SMTP_PASSWORD` | Optional. The other mail settings are in Administration, Réglages |
| `AI_KEYS` | Optional, JSON: `{"provider code": "key"}` |
| `SEAL_CERTIFICATE`, `SEAL_PASSWORD` | Optional. Path and password of a PKCS#12 file (`.p12`) that seals signed documents (PAdES). Mount it on the worker |
| `FORWARDED_ALLOW_IPS` | Proxies trusted to give the address of a visitor, kept as evidence of a signature. The image trusts private networks |
| `REQUESTS_PER_ADDRESS` | 300 by default, each minute, for visitors without an account. Raise it if `FORWARDED_ALLOW_IPS` cannot tell visitors apart |
| `AI_WORKERS` | 3 by default: requests to agents answered at the same time by one worker |
| `STORAGE_PROVIDER` | `supabase` (default), `file_share` (needs `STORAGE_ROOT`, the same volume on the API and the worker), `s3` (`S3_*`) or `azure` (`AZURE_*`). The bucket or container must exist and be private. Each file remembers its provider: keep the old settings while old files use them |
| `CLAMAV_HOST` | Optional. `clamav` with the service of `docker-compose.yml`: `docker compose --profile antivirus up -d`. It needs about 2 GB of memory |
| `BACKUP_ROOT`, `BACKUP_DATABASE_URL` | Optional. See [operations.md](operations.md). Both on the worker and the API |
| `WEB_PORT` | Port of the web server, 8080 by default |

## 3. Start

```bash
docker compose up -d --build
docker compose ps            # the API must be healthy
curl http://localhost:8080/ready
```

Put a reverse proxy with an HTTPS certificate in front of port 8080. Do not expose this port to the Internet directly. The address of Supabase is built into the web image: build it again if it changes.

## 4. First operator

Follow the [runbook](../runbooks/bootstrap-pilot-operator.md) (French). Enable the second factor on this account before requiring it from everyone.

## 5. Before the first customer

Fill in Administration, Réglages, « Mentions légales »: the public page `/legal` shows them.

## Updating

1. Back up the database.
2. Apply the new migrations.
3. `docker compose up -d --build`

To go back, start the previous version of the code. Migrations are not reversible: if one caused the problem, restore the backup or write a new migration.
