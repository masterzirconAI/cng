# CNG

Mini ERP multi-entreprise : Python (FastAPI), React et Supabase. En développement, pas prêt pour la production.

- `backend/` : API FastAPI
- `frontend/` : application React
- `supabase/` : configuration et migrations SQL
- `docs/` : décisions, feuille de route, premier administrateur

## Démarrer en local

Il faut Docker, la [CLI Supabase](https://supabase.com/docs/guides/local-development), Python 3.12+ et Node 22.12+.

```bash
supabase start            # base locale, applique les migrations et affiche les clés

cd backend
python -m venv .venv && . .venv/bin/activate
pip install -r requirements-dev.txt
cp .env.example .env      # y mettre la clé service_role
uvicorn app.main:app --reload --port 8000

cd frontend               # dans un autre terminal
npm ci
cp .env.example .env.local  # y mettre la clé anon
npm run dev
```

Créer ensuite le [premier administrateur](docs/runbooks/bootstrap-pilot-operator.md).

## Tests

```bash
cd backend && pytest                                                      # API
TEST_DATABASE_URL=postgresql://postgres:postgres@localhost:54322/postgres pytest   # API + isolation des données
cd frontend && npm run build
```

Les tests de base créent puis suppriment une base temporaire. Ne pas les lancer sur un serveur de production.
