# Operations

## Monitoring

- `/health`: the API answers. `/ready`: its configuration is complete. Neither checks the database.
- Logs go to the standard output: `docker compose logs -f api worker`. They contain identifiers and durations, no content.
- Administration, « Activité » shows calls, errors and slow endpoints.
- If documents stay « en attente », the worker is stopped.

## Backups

Supabase makes its own backups, depending on the plan. CNG makes an independent one: database, accounts and files.

1. Mount a folder of another disk or machine on the worker and the API, and set `BACKUP_ROOT`.
2. Set `BACKUP_DATABASE_URL` to the direct connection of PostgreSQL, or to the pooler in session mode.
3. In Administration, Réglages, « Sauvegarde », switch it on, choose the hour, the number to keep and who is told of a failure.

```bash
docker compose exec worker python -m app.backup list
docker compose exec worker python -m app.backup check 2027-01-15-020001   # reads everything again
```

The copies hold personal data and are not encrypted by CNG: encrypt the disk, and keep one in another place. Two-factor secrets are included, passwords only as hashes.

### Restoring

Only on a new and empty Supabase project. CNG refuses any other.

1. Write the address, keys and connection of the new project in `.env`. Do not install the migrations: they are in the backup.
2. `docker compose run --rm worker python -m app.backup restore 2027-01-15-020001`
3. In Supabase, expose the schemas and set the authentication as in [deployment.md](deployment.md).
4. Sign in, open an invoice and a document, then start the services. Everybody signs in again.

A document destroyed after the backup comes back with it: destroy it again. Do this once every few months. A backup that was never restored is not a backup.

## Incidents

| Situation | Action |
|---|---|
| Lost telephone | Check the identity by another way than e-mail, then Administration, Réglages, « Téléphone perdu » |
| Leaked API key | Revoke it in Administration, API. Tokens already given stop working too |
| Leaked `service_role` key | Replace it in Supabase at once, update `.env`, restart. Then read the audit log |
| Suspicious member | Suspend them in « Membres ». The effect is immediate |
| Error reported by a user | Ask for the request number, and search for it in the logs |
| Personal data exposed | In France, the company must tell the CNIL within 72 hours if there is a risk for people |
