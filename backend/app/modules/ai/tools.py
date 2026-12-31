"""What an agent can do. Each tool calls the same database functions as the screens, with the account of the person who asks.

Reading happens at once. Writing is only proposed: `execute` runs once that person has approved.
"""
from collections.abc import Callable
from dataclasses import dataclass, field
from datetime import date
from typing import Annotated, Literal
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field
from supabase import Client

from ...auth import CurrentUser
from ...tenants import call
from ..reports.router import REPORTS
from ..documents.passages import cut
from . import builder
from .embeddings import available, search, settings
from .grounding import Grounds

SENSITIVE_MODULES = ("HR", "PAYROLL")
SENSITIVE_REPORTS = [code for code, report in REPORTS.items() if report[0].startswith("hr.")]


@dataclass
class Context:
    sb: Client
    tenant_id: str
    user: CurrentUser
    confidential: bool = False  # the company and the provider both allow it
    grounds: Grounds = field(default_factory=Grounds)  # the passages given to the agents of this request


ToolError = builder.Refused  # told to the model, which can try something else


class Input(BaseModel):
    model_config = ConfigDict(extra="forbid")


class NoInput(Input):
    pass


class Search(Input):
    query: Annotated[str, Field(max_length=500, description="La question ou les mots à trouver, avec les noms et numéros exacts. Vide : les documents les plus récents")]
    document_id: Annotated[UUID | None, Field(description="Pour chercher dans ce seul document")] = None


class Reading(Input):
    document_id: UUID
    part: Annotated[int, Field(ge=1, le=1000, description="Un long document se lit en plusieurs parties")] = 1


class ProjectId(Input):
    project_id: UUID


class ReportQuery(Input):
    report: Annotated[Literal[tuple(REPORTS)], Field(description="; ".join(f"{code} : {report[2]}" for code, report in REPORTS.items()))]
    start: date
    end: date


class NewTask(Input):
    project_id: UUID
    title: Annotated[str, Field(min_length=1, max_length=200)]
    description: Annotated[str, Field(max_length=2000)] = ""
    due_on: date | None = None


class NewComment(Input):
    document_id: UUID
    body: Annotated[str, Field(min_length=1, max_length=2000)]


PART = 24_000  # characters of a document given at once


def search_documents(c: Context, given: Search):
    query, found = given.query.strip(), []
    if query:
        chosen, model = settings(c.sb), available(c.sb, c.tenant_id, c.user)
        if model and c.confidential and not model["confidential"]:  # the question itself may repeat something confidential
            model = None
        rows, _ = search(c.sb, c.tenant_id, c.user, query, model, c.confidential, chosen["agent_passages"], chosen["agent_passages"] if given.document_id else chosen["per_document"], given.document_id)
        found = [quoted(c, r["id"], r["title"], r["page"], r["heading"], r["passage"]) for r in rows]
    if given.document_id:
        return {"passages": found}
    rows = call(c.sb, "documents", "list", c.tenant_id, c.user, entity=None, module=None, search=query, archived=False, to_review=False, offset=0, limit=30)
    rows = [r for r in rows if c.confidential or (r["classification"] == "internal" and r["module"] not in SENSITIVE_MODULES)]
    known = {p["document_id"] for p in found}
    return {"passages": found, "other_documents": [{k: r[k] for k in ("id", "title", "file_name", "module", "updated_at")} for r in rows if r["id"] not in known][:15]}


def quoted(c: Context, document_id: str, title: str, page: int | None, heading: str, passage: str) -> dict:
    """A passage with the number the agent must cite."""
    given = {"source": c.grounds.cite(document_id, title, page, heading, passage), "document_id": document_id, "title": title, "page": page, "heading": heading, "text": passage}
    return {k: v for k, v in given.items() if v not in (None, "")}


def read_document(c: Context, given: Reading):
    found = call(c.sb, "ai", "read_document", c.tenant_id, c.user, id=str(given.document_id), confidential=c.confidential)
    parts, size = [[]], 0
    for p in cut(found["text"], overlap=0):
        if size + len(p.body) > PART:
            parts.append([])
            size = 0
        parts[-1].append(p)
        size += len(p.body)
    if given.part > len(parts):
        raise ToolError(f"Ce document n'a que {len(parts)} partie(s).")
    passages = [quoted(c, found["id"], found["title"], p.page, p.heading, p.body) for p in parts[given.part - 1]]
    for p in passages:
        del p["document_id"], p["title"]
    note = {"warning": "La fin de ce fichier n'a pas été lue par CNG : dis-le si la réponse peut s'y trouver."} if found["partial"] else {}
    return {"id": found["id"], "title": found["title"], "part": given.part, "parts": len(parts), "passages": passages} | note


def run_report(c: Context, given: ReportQuery):
    if given.report in SENSITIVE_REPORTS and not c.confidential:
        raise ToolError("Ce rapport contient des données confidentielles : l'agent ne peut pas le lire.")
    rows = call(c.sb, "reports", "run", c.tenant_id, c.user, report=given.report, entity=None, **{"from": given.start.isoformat(), "to": given.end.isoformat()}) or []
    return {"columns": {column[0]: column[1] for column in REPORTS[given.report][4]}, "rows": rows[:200], "cut": len(rows) > 200}


def list_projects(c: Context, given: NoInput):
    return call(c.sb, "projects", "list_projects", c.tenant_id, c.user)[:100]


def get_project(c: Context, given: ProjectId):
    return call(c.sb, "projects", "get_project", c.tenant_id, c.user, id=str(given.project_id))


def my_notifications(c: Context, given: NoInput):
    return [n for n in call(c.sb, "core", "list_notifications", c.tenant_id, c.user)["items"] if not n["read"]][:30]


def describe_task(c: Context, given: NewTask) -> str:
    project = call(c.sb, "projects", "get_project", c.tenant_id, c.user, id=str(given.project_id))
    due = f", pour le {given.due_on:%d/%m/%Y}" if given.due_on else ""
    return f"Ajouter la tâche « {given.title} » au projet « {project['name']} »{due}"


def add_task(c: Context, given: NewTask) -> None:
    data = {"title": given.title, "description": given.description, "status": "todo", "priority": "normal", "due_on": given.due_on and given.due_on.isoformat(), "assignee_user_id": None, "milestone_id": None}
    call(c.sb, "projects", "save_task", c.tenant_id, c.user, project=str(given.project_id), id=None, data=data)


def describe_comment(c: Context, given: NewComment) -> str:
    return f"Commenter le document « {call(c.sb, 'documents', 'get', c.tenant_id, c.user, id=str(given.document_id))['title']} » : {given.body}"


def add_comment(c: Context, given: NewComment) -> None:
    call(c.sb, "documents", "add_comment", c.tenant_id, c.user, id=str(given.document_id), body=given.body)


@dataclass(frozen=True)
class Tool:
    label: str  # for the Pilot
    description: str  # for the model
    input: type[Input]
    run: Callable  # reads, or describes the proposal
    execute: Callable | None = None  # writes, once approved


TOOLS = {
    "search_documents": Tool("Chercher des documents", "Cherche les passages qui répondent, dans les documents que la personne peut lire. Reformule et cherche encore si rien ne convient.", Search, search_documents),
    "read_document": Tool("Lire un document", "Donne le texte d'un document trouvé avec search_documents, partie par partie.", Reading, read_document),
    "run_report": Tool("Lire les rapports", "Donne un rapport chiffré sur une période de trois ans au maximum.", ReportQuery, run_report),
    "list_projects": Tool("Lister les projets", "Liste les projets que la personne peut voir, avec leur avancement.", NoInput, list_projects),
    "get_project": Tool("Lire un projet", "Donne les tâches, les jalons et l'équipe d'un projet.", ProjectId, get_project),
    "my_notifications": Tool("Lire ses notifications", "Donne les notifications non lues de la personne.", NoInput, my_notifications),
    "propose_task": Tool("Proposer une tâche", "Propose d'ajouter une tâche à un projet. La personne devra l'approuver.", NewTask, describe_task, add_task),
    "propose_comment": Tool("Proposer un commentaire", "Propose un commentaire sur un document. La personne devra l'approuver.", NewComment, describe_comment, add_comment),
    "read_company_setup": Tool("Lire l'organisation (rôles, personnes, circuits, objets)", "Donne les rôles, les personnes, les sociétés, les circuits de validation et les objets qui existent, avec leurs identifiants.", NoInput, builder.company_setup),
    "propose_circuit": Tool("Proposer un circuit de validation", "Propose de créer ou de remplacer un circuit de validation. La personne devra l'approuver.", builder.CircuitProposal, builder.describe_circuit, builder.save_circuit),
    "propose_structure": Tool("Proposer un objet métier", "Propose de créer ou de modifier un objet métier avec ses champs, ses droits et sa validation. La personne devra l'approuver.", builder.StructureProposal, builder.describe_structure, builder.create_structure),
}


def definitions(names: list[str]) -> list[dict]:
    return [{"name": n, "description": TOOLS[n].description, "schema": TOOLS[n].input.model_json_schema()} for n in names if n in TOOLS]
