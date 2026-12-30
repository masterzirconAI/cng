# Créer le premier opérateur

L'opérateur crée les entreprises et invite leur administrateur.

1. Dans Supabase, créer l'utilisateur (Authentication > Users) et copier son UUID.
2. Exécuter dans l'éditeur SQL, avec cet UUID :

```sql
insert into platform.pilot_operators (user_id)
values ('UUID-DE-L-UTILISATEUR')
on conflict (user_id) do update set is_active = true;
```

3. Sur un projet hébergé, exposer dans les réglages de la Data API uniquement `platform`, `iam`, `licensing`, `audit`, `billing`, `core`, `documents`, `hr`, `procurement`, `inventory`, `finance`, `crm`, `projects` et `reports`. Ne pas exposer `payroll` et les autres : leurs droits d'accès n'ont pas encore été revus.
4. Régler l'URL du site et l'envoi d'e-mails dans Supabase Auth : le lien d'invitation ouvre l'application, qui demande de choisir un mot de passe.
