"""AI agents: providers, models and agents for the Pilot; requests, proposals and schedules for each person."""
import time
from typing import Annotated, Literal
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException
from postgrest.exceptions import APIError
from pydantic import BaseModel, Field, StringConstraints, field_validator, model_validator

from ...auth import CurrentUser, Operator, Supabase
from ...tenants import Access, call, tenant_access
from .embeddings import embed
from .providers import ProviderError, has_key, open_conversation
from .runner import explain
from .tools import TOOLS, Context

router = APIRouter(prefix="/api/v1/ai", tags=["AI administration"])
mine = APIRouter(prefix="/api/v1/tenants/{tenant_id}/ai", tags=["AI agents"])
Member = Annotated[Access, Depends(tenant_access)]
Code = Annotated[str, StringConstraints(pattern=r"^[a-z][a-z0-9_]{1,29}$")]
Name = Annotated[str, StringConstraints(strip_whitespace=True, min_length=2, max_length=80)]
Question = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=4000)]
Prefix = Annotated[str, Field(max_length=500)]
Price = Annotated[float, Field(ge=0, le=10_000, description="Euros for a million tokens")]


class ProviderInput(BaseModel):
    code: Code = Field(description="Also the name of its key in AI_KEYS, on the server")
    name: Name
    protocol: Literal["anthropic", "openai"] = Field(description="`openai` is the chat API shared by most providers, Ollama and vLLM")
    base_url: Annotated[str, StringConstraints(strip_whitespace=True, max_length=300, pattern=r"^(https?://[^\s?#@]+)?$")] = ""
    allows_confidential: bool = False
    is_active: bool = False

    @model_validator(mode="after")
    def address(self):
        if self.protocol == "openai" and not self.base_url:
            raise ValueError("L'adresse de l'API est obligatoire pour ce fournisseur")
        return self


class ModelInput(BaseModel):
    provider_id: UUID
    model: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=200)]
    name: Name
    purpose: Literal["chat", "embedding"] = Field("chat", description="`embedding`: only serves the search by meaning")
    is_free: bool
    input_price: Price = 0
    output_price: Price = 0
    context_tokens: Annotated[int, Field(ge=1000, le=10_000_000)]
    supports_tools: bool
    quality: Annotated[int, Field(ge=1, le=3)]
    priority: Annotated[int, Field(ge=1, le=1000)] = 100
    daily_requests: Annotated[int, Field(ge=1, le=10_000_000)] | None = None
    query_prefix: Prefix = Field("", description="What an `embedding` model expects before a question, such as `query: `")
    document_prefix: Prefix = Field("", description="The same before a passage, such as `passage: `")
    min_closeness: Annotated[float, Field(ge=0, le=1, description="Under it, a passage is not related to the question")] = 0
    is_active: bool = False


class AgentInput(BaseModel):
    code: Code
    name: Name
    purpose: Annotated[str, StringConstraints(strip_whitespace=True, min_length=5, max_length=300)]
    instructions: Annotated[str, StringConstraints(strip_whitespace=True, min_length=5, max_length=10_000)]
    tools: list[str] = []
    helpers: Annotated[list[UUID], Field(max_length=10)] = Field([], description="The agents it can question")
    strategy: Literal["free_first", "cheapest", "quality"] = "free_first"
    min_quality: Annotated[int, Field(ge=1, le=3)] = 1
    model_id: UUID | None = None
    max_steps: Annotated[int, Field(ge=1, le=30)] = 8
    max_output_tokens: Annotated[int, Field(ge=500, le=64_000)] = 8000
    is_active: bool = False

    @field_validator("tools")
    @classmethod
    def known(cls, value):
        if set(value) - set(TOOLS):
            raise ValueError("Outil inconnu")
        return sorted(set(value))


class Ask(BaseModel):
    agent_id: UUID
    question: Question
    previous_id: UUID | None = Field(None, description="The exchange it continues")


class ProposalDecision(BaseModel):
    approved: bool


class Schedule(BaseModel):
    agent_id: UUID
    question: Question
    frequency: Literal["daily", "weekly", "monthly"]
    hour: Annotated[int, Field(ge=0, le=23, description="Paris time")]
    is_active: bool = True


def save(sb, admin: CurrentUser, function: str, id: UUID | None, payload: BaseModel) -> dict:
    return {"id": sb.schema("ai").rpc(function, {"p_actor": admin.id, "p_id": id and str(id), "p_data": payload.model_dump(mode="json")}).execute().data}


@router.get("/registry")
def get_registry(admin: Operator, sb: Supabase):
    """Providers, models, agents, spending of the month and last requests, without their content."""
    data = sb.schema("ai").rpc("registry", {"p_actor": admin.id}).execute().data
    for provider in data["providers"]:
        provider["has_key"] = has_key(provider["code"])
    return data | {"tools": [{"code": code, "label": t.label, "writes": t.execute is not None} for code, t in TOOLS.items()]}


@router.post("/providers", status_code=201)
def create_provider(payload: ProviderInput, admin: Operator, sb: Supabase):
    return save(sb, admin, "save_provider", None, payload)


@router.put("/providers/{provider_id}")
def update_provider(provider_id: UUID, payload: ProviderInput, admin: Operator, sb: Supabase):
    return save(sb, admin, "save_provider", provider_id, payload)


@router.post("/models", status_code=201)
def create_model(payload: ModelInput, admin: Operator, sb: Supabase):
    return save(sb, admin, "save_model", None, payload)


@router.put("/models/{model_id}")
def update_model(model_id: UUID, payload: ModelInput, admin: Operator, sb: Supabase):
    return save(sb, admin, "save_model", model_id, payload)


@router.post("/models/{model_id}/check")
def check_model(model_id: UUID, admin: Operator, sb: Supabase):
    """Asks the model for one word. A paid model must be allowed first."""
    db = sb.schema("ai")
    model = db.rpc("model_to_check", {"p_actor": admin.id, "p_id": str(model_id)}).execute().data
    if not model:
        raise HTTPException(404, "Modèle introuvable.")
    if not model["allowed"]:
        raise HTTPException(422, "Autorisez d'abord les modèles payants dans Réglages.")
    started, problem = time.monotonic(), ""
    try:
        if model["purpose"] == "embedding":
            embed(model, ["Bonjour"])
        else:
            talk = open_conversation(model, "Réponds par un seul mot.", [], 500)
            talk.say("user", "Réponds OK.")
            problem = talk.ask().problem
    except ProviderError as exc:
        problem = str(exc)
    result = {"ok": not problem, "ms": int((time.monotonic() - started) * 1000), "message": problem}
    db.rpc("record_check", {"p_id": str(model_id)} | {f"p_{k}": v for k, v in result.items()}).execute()
    return result


@router.post("/agents", status_code=201)
def create_agent(payload: AgentInput, admin: Operator, sb: Supabase):
    return save(sb, admin, "save_agent", None, payload)


@router.put("/agents/{agent_id}")
def update_agent(agent_id: UUID, payload: AgentInput, admin: Operator, sb: Supabase):
    """Each change makes a new version; the audit keeps the former instructions."""
    return save(sb, admin, "save_agent", agent_id, payload)


@mine.get("")
def get_overview(tenant_id: UUID, member: Member, sb: Supabase):
    """The agents, the caller's own exchanges and schedules. `refusal` says why the caller cannot use them."""
    return call(sb, "ai", "overview", tenant_id, member.user)


@mine.post("/runs", status_code=201)
def ask(tenant_id: UUID, payload: Ask, member: Member, sb: Supabase):
    """Queues a question. Read the exchange until its status is `done` or `failed`."""
    return {"id": call(sb, "ai", "start_run", tenant_id, member.user, agent=str(payload.agent_id), question=payload.question, previous=payload.previous_id and str(payload.previous_id))}


@mine.get("/runs/{run_id}")
def get_run(tenant_id: UUID, run_id: UUID, member: Member, sb: Supabase):
    """Only for the person who asked."""
    # Said to people on the screen, and here to machines (article 50 of the European AI Act).
    return call(sb, "ai", "get_run", tenant_id, member.user, id=str(run_id)) | {"ai_generated": True}


@mine.post("/runs/{run_id}/cancel", status_code=204)
def cancel_run(tenant_id: UUID, run_id: UUID, member: Member, sb: Supabase):
    call(sb, "ai", "cancel_run", tenant_id, member.user, id=str(run_id))


@mine.delete("/runs/{run_id}", status_code=204)
def erase_run(tenant_id: UUID, run_id: UUID, member: Member, sb: Supabase):
    call(sb, "ai", "erase_run", tenant_id, member.user, id=str(run_id))


@mine.post("/proposals/{proposal_id}/decision")
def decide_proposal(tenant_id: UUID, proposal_id: UUID, payload: ProposalDecision, member: Member, sb: Supabase):
    """Once approved, the action runs with the rights of the caller."""
    found = call(sb, "ai", "decide_proposal", tenant_id, member.user, id=str(proposal_id), approved=payload.approved)
    if not payload.approved:
        return {"status": "refused", "message": None}
    message = None
    try:
        tool = TOOLS[found["tool"]]
        tool.execute(Context(sb, str(tenant_id), member.user), tool.input.model_validate(found["input"]))
    except APIError as exc:
        message = explain(exc)
    except Exception:
        sb.schema("ai").rpc("finish_proposal", {"p_id": str(proposal_id), "p_ok": False, "p_message": "Une erreur est survenue."}).execute()
        raise
    sb.schema("ai").rpc("finish_proposal", {"p_id": str(proposal_id), "p_ok": message is None, "p_message": message}).execute()
    return {"status": "failed" if message else "done", "message": message}


def save_schedule(sb, tenant_id: UUID, member: Access, id: UUID | None, payload: Schedule) -> dict:
    data = payload.model_dump(mode="json")
    return {"id": call(sb, "ai", "save_schedule", tenant_id, member.user, id=id and str(id), agent=data.pop("agent_id"), **data)}


@mine.post("/schedules", status_code=201)
def create_schedule(tenant_id: UUID, payload: Schedule, member: Member, sb: Supabase):
    """Weekly runs on Monday, monthly on the first day."""
    return save_schedule(sb, tenant_id, member, None, payload)


@mine.put("/schedules/{schedule_id}")
def update_schedule(tenant_id: UUID, schedule_id: UUID, payload: Schedule, member: Member, sb: Supabase):
    return save_schedule(sb, tenant_id, member, schedule_id, payload)


@mine.delete("/schedules/{schedule_id}", status_code=204)
def delete_schedule(tenant_id: UUID, schedule_id: UUID, member: Member, sb: Supabase):
    call(sb, "ai", "delete_schedule", tenant_id, member.user, id=str(schedule_id))
