# Architecture

```mermaid
flowchart LR
  B[Browser, React] -->|HTTPS, access token| A[API, FastAPI]
  B -->|sign-in only| S[Supabase Auth]
  I[Integration] -->|API key, then token| A
  A -->|PostgREST| D[(PostgreSQL)]
  A --> F[Private files]
  W[Worker] --> D
  W --> F
  W -->|if enabled| M[SMTP server]
  W -->|if enabled| P[AI provider]
```

- **Browser.** It talks to Supabase only to sign in. Data goes through the API.
- **API.** One modular FastAPI application. It holds no state except counters and a 60 second copy of the platform settings, so several copies can run.
- **Worker.** `python -m app.worker` reads documents (OCR), sends reminders and e-mails, and answers AI requests. Jobs are claimed in the database, so several workers can run.
- **PostgreSQL.** Business rules that must never break live here: numbering without gaps, frozen invoices, ledger balance, stock, approvals.

## Words

- **Tenant**: a customer company of CNG. Every business table has a `tenant_id`.
- **Entity**: a legal entity (SIREN) of a tenant. Invoicing, accounting and employees belong to an entity.
- **Pilot, or operator**: the CNG team, which creates tenants and manages packages.

## How data is read and written

- **Reads** use the token of the caller, so row level security (RLS) applies.
- **Writes** call one SQL function per action. The API checks the caller, then the function checks them again. The browser role has no write access to any table.
- **Notifications and audit events** are created inside the same transaction as the change.

## Modules

Each one has a folder in `backend/app/modules/`, a schema in the database and a screen in `frontend/src/`.

| Folder | Schema | Content |
|---|---|---|
| `platform`, `settings`, `integrations` | `platform`, `licensing`, `core` | Tenants, packages, licences, settings, API keys, usage |
| `accounts`, `members`, `entities` | `iam`, `core` | Profile, members, roles, legal entities, audit log |
| `billing` | `billing` | Customers, products, quotes, invoices, credit notes, payments, Factur-X PDF, e-mails and reminders |
| `procurement`, `inventory` | `procurement`, `inventory` | Suppliers, orders, receipts, supplier invoices, stock |
| `accounting` | `finance` | Ledger, VAT returns, balance sheet, bank reconciliation, closing, FEC export |
| `people`, `payroll` | `hr`, `payroll` | Employees, contracts, leave, time, expenses, payroll preparation |
| `imports` | `core` | Customers, products, suppliers, stock items, employees and leads from Excel or CSV files, and back |
| `crm`, `projects` | `crm`, `projects` | Leads, opportunities, projects, tasks |
| `documents` | `documents` | Files, versions, OCR, search, sharing, guests, approvals |
| `workflow` | `workflow` | Approval circuits; structures defined by each company (fields, rights, records) and models of prompts. `ai/builder.py` holds the tools of the agents that propose them |
| `ai` | `ai` | Providers, models, agents that consult each other, runs, budgets, embeddings, sources of the answers (`grounding.py`). Passages and vectors are in `documents.passages`, with pgvector: words and meaning are ranked apart, then merged. Vectors are compared one by one, without an approximate index: 50,000 passages of 1,024 numbers took about 0.8 s on a test machine |
| `reports`, `notifications` | `reports`, `core` | Ready reports, reports built by users (views `reports.src_*`, listed in `reports.fields`), CSV export, notifications |
