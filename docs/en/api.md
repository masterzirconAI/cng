# API

The reference is generated from the running code: `/about-api` in the application, `/docs`, `/openapi.json` or `/openapi.yaml`. Each endpoint shows the permission (`x-permission`) and the module (`x-feature`) it needs.

## Authentication

An administrator creates an API key in Administration, API, with limited roles and an expiry date. Exchange it for a token valid for one hour:

```bash
curl -X POST https://your-address/api/v1/token -H 'Content-Type: application/json' -d '{"api_key": "..."}'
curl https://your-address/api/v1/me -H "Authorization: Bearer $TOKEN"
```

A key follows the same rights and isolation as a person. It cannot manage access.

## Errors

```json
{"detail": "Message for the user", "code": "forbidden", "request_id": "..."}
```

| Status | Meaning |
|---|---|
| 401 | Missing or expired token |
| 403 | Missing right, module not in the package, or second factor needed |
| 404 | Not found, or belongs to another tenant |
| 422 | Refused by a business rule or invalid field |
| 413 | Larger than 1 MB, or 26 MB with a file |
| 429 | Too many requests. Wait for the time given in `Retry-After` |

Every answer has an `X-Request-ID` header. The same identifier is in the logs and in the audit log.

## Taking the data away

`POST /api/v1/tenants/{id}/export` gives a ZIP archive with one JSON Lines file for each table and a manifest. `GET /api/v1/tenants/{id}/export/files` gives the files of the documents by parts: ask again with `after` set to the `X-Next` header until there is none. Both need every right on the whole tenant and refuse API keys.
