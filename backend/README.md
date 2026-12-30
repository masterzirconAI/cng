# Backend

Une seule application FastAPI, découpée en modules dans `app/modules/`. Chaque module a son `router.py` et ses `schemas.py`.

- `accounts` : utilisateur connecté et ses entreprises
- `platform` : création des entreprises et invitation de leur administrateur

La clé `service_role` contourne la sécurité par ligne (RLS). Toute route qui l'utilise doit vérifier l'appelant avec une dépendance de `app/auth.py`.
