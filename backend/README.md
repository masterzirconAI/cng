# Backend

Une seule application FastAPI, découpée en modules dans `app/modules/`. Chaque module a son `router.py` et ses `schemas.py`.

- `accounts` : utilisateur connecté, ses entreprises et la double authentification
- `billing` : clients, produits, devis, factures, avoirs, paiements, PDF Factur-X, envoi par e-mail, relances et tableau de bord
- `payroll` : éléments de paie du mois, export et bulletins
- `notifications` : notifications de chacun
- `integrations` : clés d'API et suivi de la consommation
- `settings` : réglages de la plateforme et des entreprises, offres et licences
- `workflow` : circuits de validation
- `ai` : agents IA, avec les fournisseurs (`providers.py`), les outils (`tools.py`), la recherche par les mots et par le sens (`embeddings.py`), les sources des réponses (`grounding.py`) et l'exécution (`runner.py`)
- `documents` : stockage central des fichiers, lecture automatique (`reading.py`), découpage en passages (`passages.py`), mesure de la recherche (`quality.py`) et partage (`sharing.py`)
- `accounting` : comptabilité générale, TVA, bilan, rapprochement bancaire, clôture et export FEC
- `procurement` : fournisseurs, commandes, réceptions et factures fournisseurs
- `inventory` : articles, entrepôts et mouvements de stock
- `crm` : prospects, contacts, opportunités et activités
- `projects` : projets, tâches et jalons
- `reports` : rapports prêts, rapports sur mesure, exports Excel et CSV
- `imports` : chargement de fichiers Excel et CSV, modèles et export des fiches
- `people` : salariés, congés, temps et notes de frais
- `entities` : sociétés de l'entreprise
- `members` : membres, rôles et journal d'audit
- `platform` : création des entreprises et invitation de leur administrateur

La clé `service_role` contourne la sécurité par ligne (RLS). Toute route qui l'utilise doit vérifier l'appelant avec `require(permission)` de `app/tenants.py` ou une dépendance de `app/auth.py`.

En facturation, les lectures utilisent la session de l'utilisateur (`UserDb`, RLS active). Les écritures passent par des fonctions SQL qui vérifient à nouveau ses droits.

## Travail en arrière-plan

`python -m app.worker` lit les documents ajoutés, envoie les liens de signature, prépare les fichiers signés, ajoute les congés acquis, crée les rappels chaque heure et envoie les e-mails si le Pilote les a activés dans Administration, Réglages. Le mot de passe SMTP se place dans `SMTP_PASSWORD`. Il fait aussi répondre les agents IA, avec les clés de `AI_KEYS`. C'est un programme séparé de l'API, avec les mêmes variables d'environnement. Il faut Tesseract et ses langues sur la machine. Sans lui, les documents restent en attente et le reste de l'application fonctionne.
