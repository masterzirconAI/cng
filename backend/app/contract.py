"""OpenAPI contract: adds the error format, and the permission and package feature each endpoint requires."""
from fastapi import FastAPI
from fastapi.openapi.utils import get_openapi
from fastapi.routing import APIRoute, iter_route_contexts

from .auth import require_operator
from .tenants import tenant_access

DESCRIPTION = """API of Confluence NEWAI Governance (CNG).

Every endpoint except the health checks and `/api/v1/token` requires `Authorization: Bearer <access token>`.
An integration gets this token by sending its API key to `/api/v1/token`.
Rights depend on the roles of the caller in each company (tenant) and legal entity.
Responses carry an `X-Request-ID` header, also present in error bodies and in the audit log.
"""
ERROR = {
    "type": "object", "required": ["detail", "code", "request_id"],
    "properties": {
        "detail": {"description": "Message for the user, or the list of invalid fields",
                   "anyOf": [{"type": "string"}, {"type": "array", "items": {"type": "object"}}]},
        "code": {"type": "string", "example": "forbidden"},
        "request_id": {"type": "string"},
    },
}


def _requirements(dependant) -> dict:
    found = {}
    for dep in dependant.dependencies:
        found |= _requirements(dep)
        if permission := getattr(dep.call, "permission", None):
            found["x-permission"] = permission
        elif dep.call is require_operator:
            found["x-permission"] = "platform operator"
        elif dep.call is tenant_access:
            found.setdefault("x-permission", "company member, then rights on the data")
        if feature := getattr(dep.call, "feature", None):
            found["x-feature"] = feature
    return found


def api_routes(app: FastAPI) -> list[APIRoute]:
    routes = (context.original_route for context in iter_route_contexts(app.routes))
    return [r for r in routes if isinstance(r, APIRoute) and r.include_in_schema]


def install(app: FastAPI) -> None:
    def openapi():
        if not app.openapi_schema:
            schema = get_openapi(title=app.title, version=app.version, description=DESCRIPTION, routes=app.routes)
            schemas = schema.setdefault("components", {}).setdefault("schemas", {})
            schemas["Error"] = ERROR
            for name in ("HTTPValidationError", "ValidationError"):
                schemas.pop(name, None)
            failure = {"content": {"application/json": {"schema": {"$ref": "#/components/schemas/Error"}}}}
            for route in api_routes(app):
                for method in route.methods:
                    operation = schema["paths"][route.path_format][method.lower()]
                    operation |= _requirements(route.dependant)
                    operation["responses"].pop("422", None)
                    if route.path == "/api/v1/token":
                        for status, text in (("401", "Key refused, expired or revoked"), ("422", "Invalid request"), ("429", "Too many requests")):
                            operation["responses"][status] = {"description": text} | failure
                    if operation.get("security"):
                        for status, text in (("401", "No valid session"), ("403", "Missing right"), ("404", "Not found"), ("422", "Invalid request or business rule"), ("429", "Too many requests: wait for the time given in Retry-After")):
                            operation["responses"][status] = {"description": text} | failure
            app.openapi_schema = schema
        return app.openapi_schema
    app.openapi = openapi
