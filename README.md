# CNG

Mini ERP multi-entreprise : Python (FastAPI), React et Supabase. En développement, pas prêt pour la production.

- `backend/` : API FastAPI
- `frontend/` : application React
- `supabase/` : configuration et migrations SQL
- `docs/` : décisions, feuille de route, premier administrateur. [Technical documentation in English](docs/en/README.md)
- `docker-compose.yml` : l'application sur un serveur, voir le [guide de déploiement](docs/en/deployment.md)

## Démarrer en local

Il faut Tesseract avec le français (`apt install tesseract-ocr tesseract-ocr-fra`) pour lire les scans, Docker, la [CLI Supabase](https://supabase.com/docs/guides/local-development), Python 3.12+ et Node 22.12+.

```bash
supabase start            # base locale, applique les migrations et affiche les clés

cd backend
python -m venv .venv && . .venv/bin/activate
pip install -r requirements-dev.txt
cp .env.example .env      # y mettre la clé service_role
uvicorn app.main:app --reload --port 8000

python -m app.worker      # dans un autre terminal : lecture automatique des documents

cd frontend               # dans un autre terminal
npm ci
cp .env.example .env.local  # y mettre la clé anon
npm run dev
```

Créer ensuite le [premier administrateur](docs/runbooks/bootstrap-pilot-operator.md).

## Tests

```bash
cd backend
pytest                    # API seule

# avec `supabase start` : isolation des données et scénarios de facturation
export TEST_DATABASE_URL=postgresql://postgres:postgres@localhost:54322/postgres
export SUPABASE_URL=http://localhost:54321 SUPABASE_ANON_KEY=... SUPABASE_SERVICE_ROLE_KEY=...
pytest
```

Ces tests créent des données. Ne jamais les lancer sur un projet de production.
