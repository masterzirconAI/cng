"""Projects, tasks and milestones. Members without `projects.read` see the projects they work on: the database checks it."""
from typing import Annotated, Literal
from uuid import UUID

from fastapi import APIRouter, Depends

from ...auth import Supabase
from ...tenants import Access, call, require, require_feature, tenant_access
from .schemas import Milestone, Project, ProjectCopy, ProjectLink, Task, TaskStatus

router = APIRouter(prefix="/api/v1/tenants/{tenant_id}/projects", tags=["projects"])

Member = Annotated[Access, Depends(tenant_access)]
Worker = Annotated[Access, Depends(require_feature("projects"))]
Manager = Annotated[Access, Depends(require("projects.manage", "projects"))]

Linked = Literal["document", "supplier_invoice", "purchase_order", "expense"]  # document: a quote, an invoice or a credit note


@router.get("")
def list_projects(tenant_id: UUID, member: Member, sb: Supabase):
    """The 500 most recent projects the caller can see, with their progress."""
    return {"items": call(sb, "projects", "list_projects", tenant_id, member.user)}


@router.post("", status_code=201)
def create_project(tenant_id: UUID, payload: Project, manager: Manager, sb: Supabase):
    return {"id": call(sb, "projects", "save_project", tenant_id, manager.user, id=None, data=payload.model_dump(mode="json"))}


@router.get("/choices")
def list_choices(tenant_id: UUID, manager: Manager, sb: Supabase):
    """The customers and members a project can be given."""
    return call(sb, "projects", "choices", tenant_id, manager.user)


@router.get("/profitability")
def get_profitability(tenant_id: UUID, member: Member, sb: Supabase):
    """Income, costs and margin of the projects the caller manages, or whose finances they may read. Before tax."""
    return {"items": call(sb, "projects", "profitability", tenant_id, member.user)}


@router.get("/links/{kind}/{subject_id}")
def get_link(tenant_id: UUID, kind: Linked, subject_id: UUID, member: Member, sb: Supabase):
    """The project of a document, and those it can be put in."""
    return call(sb, "projects", "get_link", tenant_id, member.user, kind=kind, id=str(subject_id))


@router.put("/links/{kind}/{subject_id}", status_code=204)
def set_link(tenant_id: UUID, kind: Linked, subject_id: UUID, payload: ProjectLink, worker: Worker, sb: Supabase):
    """Even once the document is issued: only the follow-up of the project changes. What was made from it follows."""
    call(sb, "projects", "set_link", tenant_id, worker.user, kind=kind, id=str(subject_id), project=payload.project_id and str(payload.project_id))


@router.post("/{project_id}/copy", status_code=201)
def copy_project(tenant_id: UUID, project_id: UUID, payload: ProjectCopy, manager: Manager, sb: Supabase):
    """Same tasks, milestones and team. Nothing is done yet, and no time or document is taken over."""
    data = payload.model_dump(mode="json")
    return {"id": call(sb, "projects", "copy_project", tenant_id, manager.user, id=str(project_id), customer=data.pop("customer_id"), **data)}


@router.get("/{project_id}")
def get_project(tenant_id: UUID, project_id: UUID, member: Member, sb: Supabase):
    """Hours come from the timesheets: `hours` once approved, `pending_hours` while they wait."""
    return call(sb, "projects", "get_project", tenant_id, member.user, id=str(project_id))


@router.put("/{project_id}", status_code=204)
def update_project(tenant_id: UUID, project_id: UUID, payload: Project, manager: Manager, sb: Supabase):
    call(sb, "projects", "save_project", tenant_id, manager.user, id=str(project_id), data=payload.model_dump(mode="json"))


@router.post("/{project_id}/tasks", status_code=201)
def create_task(tenant_id: UUID, project_id: UUID, payload: Task, worker: Worker, sb: Supabase):
    """For the manager of the project, or with `projects.manage`, like the other changes to tasks and milestones."""
    return {"id": call(sb, "projects", "save_task", tenant_id, worker.user, project=str(project_id), id=None, data=payload.model_dump(mode="json"))}


@router.put("/{project_id}/tasks/{task_id}", status_code=204)
def update_task(tenant_id: UUID, project_id: UUID, task_id: UUID, payload: Task, worker: Worker, sb: Supabase):
    call(sb, "projects", "save_task", tenant_id, worker.user, project=str(project_id), id=str(task_id), data=payload.model_dump(mode="json"))


@router.put("/{project_id}/tasks/{task_id}/status", status_code=204)
def set_task_status(tenant_id: UUID, project_id: UUID, task_id: UUID, payload: TaskStatus, worker: Worker, sb: Supabase):
    """Also open to the person in charge of the task."""
    call(sb, "projects", "set_task_status", tenant_id, worker.user, project=str(project_id), id=str(task_id), status=payload.status)


@router.delete("/{project_id}/tasks/{task_id}", status_code=204)
def delete_task(tenant_id: UUID, project_id: UUID, task_id: UUID, worker: Worker, sb: Supabase):
    call(sb, "projects", "delete_task", tenant_id, worker.user, project=str(project_id), id=str(task_id))


@router.post("/{project_id}/milestones", status_code=201)
def create_milestone(tenant_id: UUID, project_id: UUID, payload: Milestone, worker: Worker, sb: Supabase):
    return {"id": call(sb, "projects", "save_milestone", tenant_id, worker.user, project=str(project_id), id=None, **payload.model_dump(mode="json"))}


@router.put("/{project_id}/milestones/{milestone_id}", status_code=204)
def update_milestone(tenant_id: UUID, project_id: UUID, milestone_id: UUID, payload: Milestone, worker: Worker, sb: Supabase):
    call(sb, "projects", "save_milestone", tenant_id, worker.user, project=str(project_id), id=str(milestone_id), **payload.model_dump(mode="json"))


@router.delete("/{project_id}/milestones/{milestone_id}", status_code=204)
def delete_milestone(tenant_id: UUID, project_id: UUID, milestone_id: UUID, worker: Worker, sb: Supabase):
    """Its tasks stay in the project."""
    call(sb, "projects", "delete_milestone", tenant_id, worker.user, project=str(project_id), id=str(milestone_id))
