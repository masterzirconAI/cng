# CNG technical documentation

CNG is a multi-company mini ERP for France: Python (FastAPI), React and Supabase. The interface is in French.

- [Architecture](architecture.md): components, modules and data flow
- [Security](security.md): accounts, rights, isolation and known gaps
- [Developer guide](developer-guide.md): local setup, conventions and tests
- [API](api.md): authentication, errors and integrations
- [Deployment](deployment.md): containers, configuration and first operator
- [Operations](operations.md): monitoring, backups and incidents

The user guide is the help page of the console (French). Its text is in `frontend/src/help/guide.ts`.

The status of each feature, with the test behind it, is in the [functional checklist](../functional-checklist.md) (French). The reasons for the main choices are in the [decisions](../architecture/decisions.md) (French).
