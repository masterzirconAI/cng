"""Projects, tasks and milestones. Members without `projects.read` see the projects they work on: the database checks it."""
from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends

from ...auth import Supabase
from ...tenants import Access, call, require, require_feature, tenant_access
from .schemas import Milestone, Project, Task, TaskStatus

router = APIRouter(prefix="/api/v1/tenants/{tenant_id}/projects", tags=["projects"])

Member = Annotated[Access, Depends(tenant_access)]
Worker = Annotated[Access, Depends(require_feature("projects"))]
Manager = Annotated[Access, Depends(require("projects.manage", "projects"))]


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
