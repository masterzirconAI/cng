# Operations

## Monitoring

- `/health`: the API answers. `/ready`: its configuration is complete. Neither checks the database.
- Logs go to the standard output: `docker compose logs -f api worker`. They contain identifiers and durations, no content.
- Administration, « Activité » shows calls, errors and slow endpoints.
- If documents stay « en attente », the worker is stopped.

## Backups

Supabase makes its own backups, depending on the plan. Check what yours includes. For an independent copy:

```bash
pg_dump "$DATABASE_URL" --format=custom --no-owner --file=cng-$(date +%F).dump
```

- Files are not in the database. Copy the `cng-documents` bucket or the shared folder too, at the same time.
- Keep the copies encrypted, in another place. They contain personal data.
- Restore one regularly on an empty project. A backup that was never restored is not a backup.

## Incidents

| Situation | Action |
|---|---|
| Lost telephone | Check the identity by another way than e-mail, then Administration, Réglages, « Téléphone perdu » |
| Leaked API key | Revoke it in Administration, API. Tokens already given stop working too |
| Leaked `service_role` key | Replace it in Supabase at once, update `.env`, restart. Then read the audit log |
| Suspicious member | Suspend them in « Membres ». The effect is immediate |
| Error reported by a user | Ask for the request number, and search for it in the logs |
| Personal data exposed | In France, the company must tell the CNIL within 72 hours if there is a risk for people |
