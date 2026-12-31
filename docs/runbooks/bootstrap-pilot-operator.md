# Créer le premier opérateur

L'opérateur crée les entreprises et invite leur administrateur.

1. Dans Supabase, créer l'utilisateur (Authentication > Users) et copier son UUID.
2. Exécuter dans l'éditeur SQL, avec cet UUID :

```sql
insert into platform.pilot_operators (user_id)
values ('UUID-DE-L-UTILISATEUR')
on conflict (user_id) do update set is_active = true;
```

3. Sur un projet hébergé, exposer dans les réglages de la Data API uniquement `platform`, `iam`, `licensing`, `audit`, `billing`, `core`, `documents`, `hr`, `procurement`, `inventory`, `finance`, `crm`, `projects`, `reports`, `payroll`, `ai` et `workflow`.
4. Dans Supabase Auth, désactiver l'inscription libre et exiger 12 caractères pour les mots de passe. Régler l'URL du site et l'envoi d'e-mails dans Supabase Auth : le lien d'invitation ouvre l'application, qui demande de choisir un mot de passe.
5. Activer la vérification TOTP dans Supabase (Authentication > Multi-Factor), se connecter à CNG, puis activer la double authentification dans « Mon compte ». Ensuite seulement, l'imposer à toute l'équipe CNG dans Administration, Réglages.
6. Ajouter l'adresse de l'application aux URL de redirection de Supabase Auth, pour le lien « Mot de passe oublié ».
