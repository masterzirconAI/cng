# Créer le premier administrateur

1. Dans Supabase, créer l'utilisateur (Authentication > Users) et copier son UUID.
2. Exécuter dans l'éditeur SQL, avec cet UUID :

```sql
insert into pilot.platform_operators (user_id, role)
values ('UUID-DE-L-UTILISATEUR', 'pilot_admin')
on conflict (user_id) do update set role = excluded.role, is_active = true;
```

3. Sur un projet hébergé, exposer les schémas `pilot`, `iam`, `licensing`, `configuration`, `audit` et `billing` dans les réglages de la Data API.
4. Régler l'URL du site et l'envoi d'e-mails dans Supabase Auth : le lien d'invitation ouvre l'application, qui demande de choisir un mot de passe.
