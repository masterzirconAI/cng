# Confluence NEWAI Governance (CNG)

Intelligent Enterprise Governance Platform — multi-tenant ERP foundation.

## Sprint 0 scaffold

This repository contains the initial monorepo foundation: three React/Vite portals (Pilot, Tenant, Employee), FastAPI service skeletons, Supabase configuration and core governance migration, Docker Compose, and GitHub Actions CI.

## Repository structure

- `frontend/` — Pilot, Tenant and Employee React portals
- `backend/services/` — FastAPI microservice starters
- `database/supabase/` — Supabase config and SQL migrations
- `docs/architecture/` — architecture decisions and roadmap
- `infrastructure/` — infrastructure placeholder

## Local development

See each frontend package and backend service for component-specific commands. Copy `.env.example` to `.env` and supply local development values. Never commit secrets.

## Security status

This is a development scaffold, not production-ready. Tenant provisioning, full JWT verification, complete RBAC, production-grade RLS policies, integration tests and sensitive-action approval flows must be implemented and reviewed before production use.

## Environment

No production deployment is configured or performed by this repository scaffold.
