"""AI agents, with a local server that plays the two kinds of provider. No real provider is called."""
import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from uuid import uuid4

import pytest
from pydantic import SecretStr

from app import platform_settings
from app.config import get_settings
from app.modules.ai.runner import run_next

from .conftest import execute, first_entity

OFF = {"ai.enabled": False, "ai.paid_allowed": False, "ai.monthly_budget": 0, "ai.tenant_max_budget": 0, "ai.daily_runs": 50}


class Server:
    """Answers each request with the next line of its script: a text, tool calls, a status code or a stop reason."""
    def __init__(self):
        self.script, self.seen = [], []
        outer = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def do_POST(self):
                body = json.loads(self.rfile.read(int(self.headers["content-length"])))
                outer.seen.append((self.path, dict(self.headers), body))
                step = outer.script.pop(0) if outer.script else "Bonjour"
                if isinstance(step, int):
                    self.reply(step, "application/json", json.dumps({"type": "error", "error": {"type": "x", "message": "secret detail"}}))
                elif self.path.endswith("/messages"):
                    self.reply(200, "text/event-stream", outer.stream(body, step))
                else:
                    self.reply(200, "application/json", json.dumps(outer.chat(step)))

            def reply(self, status, kind, text):
                data = text.encode()
                self.send_response(status)
                self.send_header("content-type", kind)
                self.send_header("content-length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

        self.http = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=self.http.serve_forever, daemon=True).start()
        self.url = f"http://127.0.0.1:{self.http.server_port}"

    @staticmethod
    def chat(step):
        stop, message = "stop", {"role": "assistant", "content": step if isinstance(step, str) else None}
        if isinstance(step, list):
            stop, message["tool_calls"] = "tool_calls", [{"id": f"c{i}", "type": "function", "function": {"name": n, "arguments": a if isinstance(a, str) else json.dumps(a)}} for i, (n, a) in enumerate(step)]
        if isinstance(step, dict):
            stop, message["content"] = step["stop"], "Début"
        return {"choices": [{"index": 0, "message": message, "finish_reason": stop}], "usage": {"prompt_tokens": 1000, "completion_tokens": 100}}

    @staticmethod
    def stream(body, step):
        blocks = [("thinking", {"type": "thinking", "thinking": "", "signature": ""}, {"type": "signature_delta", "signature": "sig"})]
        stop = "end_turn"
        if isinstance(step, list):
            stop = "tool_use"
            blocks += [("tool", {"type": "tool_use", "id": f"t{i}", "name": n, "input": {}}, {"type": "input_json_delta", "partial_json": json.dumps(a)}) for i, (n, a) in enumerate(step)]
        else:
            stop = step["stop"] if isinstance(step, dict) else stop
            blocks += [("text", {"type": "text", "text": ""}, {"type": "text_delta", "text": step if isinstance(step, str) else "Début"})]
        events = [{"type": "message_start", "message": {"id": "m", "type": "message", "role": "assistant", "model": body["model"], "content": [], "stop_reason": None, "stop_sequence": None,
                                                        "usage": {"input_tokens": 1000, "output_tokens": 1}}}]
        for i, (_, start, delta) in enumerate(blocks):
            events += [{"type": "content_block_start", "index": i, "content_block": start}, {"type": "content_block_delta", "index": i, "delta": delta}, {"type": "content_block_stop", "index": i}]
        events += [{"type": "message_delta", "delta": {"stop_reason": stop, "stop_sequence": None}, "usage": {"output_tokens": 100}}, {"type": "message_stop"}]
        return "".join(f"event: {e['type']}\ndata: {json.dumps(e)}\n\n" for e in events)


@pytest.fixture(scope="module")
def server():
    server = Server()
    yield server
    server.http.shutdown()


class Agents:
    def __init__(self, server, platform, staff, tenant, sb):
        self.server, self.pilot, self.staff, self.tenant, self.sb = server, platform, staff, tenant, sb
        self.admin, self.ana = staff("tenant_admin"), staff("employee")
        self.settings(**{"ai.enabled": True})
        self.admin("PUT", "/settings/ai.tenant_enabled", {"value": True}, 204)
        platform("PUT", f"/tenant-licences/{tenant}/ai_agents", {"seats": 5}, 204)
        for m in (self.admin, self.ana):
            self.admin("PUT", f"/licences/ai_agents/{m.user}", {"assigned": True}, 204)
        self.keys = get_settings().ai_keys

    def settings(self, **values):
        for key, value in values.items():
            self.pilot("PUT", f"/settings/{key}", {"value": value}, 204)
        platform_settings.forget()

    def provider(self, protocol="openai", key="sk-test", **kw):
        code = f"p{uuid4().hex[:12]}"
        if key:
            self.keys[code] = SecretStr(key)
        return self.pilot("POST", "/ai/providers", {"code": code, "name": code, "protocol": protocol, "base_url": self.server.url, "is_active": True} | kw)["id"]

    def model(self, provider, **kw):
        return self.pilot("POST", "/ai/models", {"provider_id": provider, "model": f"m-{uuid4().hex[:8]}", "name": "Modèle", "is_free": True, "context_tokens": 100000, "supports_tools": True, "quality": 2, "is_active": True} | kw)["id"]

    def agent(self, *tools, **kw):
        return self.pilot("POST", "/ai/agents", {"code": f"a{uuid4().hex[:12]}", "name": "Testeur", "purpose": "Tester les agents.", "instructions": "Réponds.", "tools": tools, "is_active": True} | kw)["id"]

    def ask(self, agent, *script, api=None, **kw):
        self.server.script, self.server.seen = list(script), []
        api = api or self.admin
        run = api("POST", "/ai/runs", {"agent_id": agent, "question": "Une question ?"} | kw)["id"]
        assert run_next(self.sb)
        return api("GET", f"/ai/runs/{run}")

    def body(self, index=-1):
        return self.server.seen[index][2]


@pytest.fixture
def ai(server, platform, staff, company, admin):
    execute("update ai.providers set is_active = false")
    execute("delete from ai.schedules")
    execute("update ai.runs set status = 'cancelled' where status in ('queued', 'running')")
    execute("delete from ai.run_steps")
    agents = Agents(server, platform, staff, company.tenant, admin)
    yield agents
    agents.settings(**OFF)


def refusal(api):
    return api("GET", "/ai")["refusal"]


def test_everything_is_off_until_each_party_agrees(ai):
    ai.model(ai.provider())
    agent = ai.agent()
    body = {"agent_id": agent, "question": "Bonjour"}
    assert refusal(ai.admin) is None
    ai.settings(**{"ai.enabled": False})
    assert "CNG" in refusal(ai.admin)
    ai.admin("POST", "/ai/runs", body, 422)
    ai.settings(**{"ai.enabled": True})
    ai.admin("PUT", "/settings/ai.tenant_enabled", {"value": False}, 204)
    assert "entreprise" in refusal(ai.admin)
    ai.admin("PUT", "/settings/ai.tenant_enabled", {"value": True}, 204)
    bob = ai.staff("employee")
    assert "licence" in refusal(bob)
    bob("POST", "/ai/runs", body, 422)


def test_pilot_only_and_no_key_shown(ai):
    provider = ai.provider(key="sk-very-secret")
    ai.model(provider)
    for path in ("providers", "models", "agents"):
        assert ai.admin.http.post(f"/api/v1/ai/{path}", json={}).status_code == 403
    assert ai.admin.http.get("/api/v1/ai/registry").status_code == 403
    registry = ai.pilot("GET", "/ai/registry")
    assert next(p for p in registry["providers"] if p["id"] == provider)["has_key"] is True
    assert "sk-very-secret" not in json.dumps(registry)
    ai.pilot("POST", "/ai/providers", {"code": "x1", "name": "Sans adresse", "protocol": "openai"}, 422)
    ai.pilot("POST", "/ai/agents", {"code": "x1", "name": "Faux outil", "purpose": "Essayer", "instructions": "Essayer", "tools": ["drop_table"]}, 422)
    ai.pilot("POST", "/ai/models", {"provider_id": provider, "model": "m", "name": "Payant", "is_free": False, "context_tokens": 100000, "supports_tools": True, "quality": 2}, 422)


@pytest.mark.parametrize("protocol", ["openai", "anthropic"])
def test_tools_run_with_the_rights_of_the_person(ai, protocol):
    ai.model(ai.provider(protocol))
    agent = ai.agent("run_report", "list_projects")
    call = [("run_report", {"report": "sales_by_customer", "start": "2026-01-01", "end": "2026-12-31"}), ("list_projects", {})]
    run = ai.ask(agent, call, "Voici.")
    assert (run["status"], run["answer"]) == ("done", "Voici.")
    assert [(s["kind"], s["name"], s["ok"]) for s in run["steps"]][1:3] == [("tool", "run_report", True), ("tool", "list_projects", True)]
    _, headers, body = ai.server.seen[-1]
    assert headers["Authorization"] == "Bearer sk-test"
    if protocol == "anthropic":
        assistant, results = body["messages"][-2:]
        assert assistant["content"][0] == {"type": "thinking", "thinking": "", "signature": "sig"}  # sent back unchanged
        assert [r["tool_use_id"] for r in results["content"]] == ["t0", "t1"]
        assert not {"temperature", "thinking"} & set(body)
    else:
        assert [m["role"] for m in body["messages"]] == ["system", "user", "assistant", "tool", "tool"]
    # An employee cannot read the sales: neither can the agent.
    run = ai.ask(agent, call[:1], "Je n'ai pas accès.", api=ai.ana)
    assert run["steps"][1]["ok"] is False and "Accès refusé" in json.dumps(ai.body(), ensure_ascii=False)


def test_a_tool_the_agent_does_not_have_is_refused(ai):
    ai.model(ai.provider())
    agent = ai.agent("list_projects")
    run = ai.ask(agent, [("propose_comment", {"document_id": str(uuid4()), "body": "x"}), ("list_projects", "{oops"), ("list_projects", {"tenant_id": "x"})], "Fini")
    assert [s["ok"] for s in run["steps"]] == [True, False, False, False, True]
    assert run["proposals"] == []


def test_writing_waits_for_approval(ai):
    execute("update licensing.subscriptions set package_id = (select id from licensing.packages where code = 'ENTERPRISE') where tenant_id = %s", ai.tenant)
    ai.model(ai.provider())
    entity = first_entity(ai.tenant)
    project = ai.admin("POST", "/projects", {"entity_id": entity, "code": "P1", "name": "Site", "status": "active"})["id"]
    agent = ai.agent("propose_task")
    run = ai.ask(agent, [("propose_task", {"project_id": project, "title": "Relire", "due_on": "2027-01-15"}), ("propose_task", {"project_id": project, "title": "Publier"})], "C'est proposé.")
    first, second = run["proposals"]
    assert first["summary"] == "Ajouter la tâche « Relire » au projet « Site », pour le 15/01/2027"
    assert ai.admin("GET", f"/projects/{project}")["task_list"] == []
    ai.ana("POST", f"/ai/proposals/{first['id']}/decision", {"approved": True}, 404)
    assert ai.admin("POST", f"/ai/proposals/{first['id']}/decision", {"approved": True}, 200)["status"] == "done"
    ai.admin("POST", f"/ai/proposals/{first['id']}/decision", {"approved": True}, 422)
    ai.admin("POST", f"/ai/proposals/{second['id']}/decision", {"approved": False}, 200)
    assert [t["title"] for t in ai.admin("GET", f"/projects/{project}")["task_list"]] == ["Relire"]
    assert [p["status"] for p in ai.admin("GET", f"/ai/runs/{run['id']}")["proposals"]] == ["done", "refused"]


def test_confidential_documents_stay_out(ai):
    provider = ai.provider(allows_confidential=True)
    ai.model(provider)
    agent = ai.agent("search_documents", "read_document")
    doc = ai.admin.http.post(f"{ai.admin.base}/documents", files={"file": ("a.txt", b"Le code est 4412.")}, data={"entity_id": first_entity(ai.tenant), "title": "Coffre", "classification": "confidential"})
    assert doc.status_code == 201, doc.text
    execute("update documents.records set ocr_text = 'Le code est 4412.' where id = %s", doc.json()["id"])
    call = [("search_documents", {"query": "Coffre"}), ("read_document", {"document_id": doc.json()["id"]})]
    run = ai.ask(agent, call, "Rien trouvé.")
    sent = json.dumps(ai.body(), ensure_ascii=False)
    assert "4412" not in sent and "est confidentiel" in sent and "Coffre" not in ai.body()["messages"][3]["content"]
    # The provider is approved: with the agreement of the company, it can read.
    ai.admin("PUT", "/settings/ai.confidential", {"value": True}, 204)
    run = ai.ask(agent, call, "Le code est 4412.")
    assert "4412" in json.dumps(ai.body())
    # The exchange cannot continue with a provider that is not approved.
    ai.pilot("PUT", f"/ai/providers/{provider}", {"code": f"p{uuid4().hex[:12]}", "name": "Fermé", "protocol": "openai", "base_url": ai.server.url, "allows_confidential": False, "is_active": True})
    run = ai.ask(agent, "Oui", previous_id=run["id"])
    assert run["status"] == "failed" and ai.server.seen == []


def test_another_model_takes_over(ai):
    ai.model(ai.provider(), priority=1)
    good = ai.model(ai.provider(), priority=2)
    run = ai.ask(ai.agent(), 500, "Me voici")
    assert (run["status"], run["answer"], [s["ok"] for s in run["steps"]]) == ("done", "Me voici", [False, True])
    assert str(execute("select model_id from ai.runs where id = %s", run["id"])) == good
    # The one that failed now goes last.
    ai.ask(ai.agent(), "Encore")
    assert len(ai.server.seen) == 1
    # Both fail: the message says why, without the details of the provider.
    run = ai.ask(ai.agent(), 429, 401)
    assert run["status"] == "failed" and run["error"] == "La clé du fournisseur est refusée."


@pytest.mark.parametrize("protocol, refused, cut", [("openai", "content_filter", "length"), ("anthropic", "refusal", "max_tokens")])
def test_unusable_answers(ai, protocol, refused, cut):
    ai.model(ai.provider(protocol))
    agent = ai.agent()
    assert "refusé" in ai.ask(agent, {"stop": refused})["error"]
    assert "coupée" in ai.ask(agent, {"stop": cut})["error"]
    assert ai.ask(agent, "")["status"] == "failed"


def test_steps_are_limited(ai):
    ai.model(ai.provider())
    run = ai.ask(ai.agent("list_projects", max_steps=2), *[[("list_projects", {})]] * 5)
    assert run["status"] == "failed" and len(ai.server.seen) == 2
    assert ai.body()["tool_choice"] == "none"


def test_budget_and_quota(ai):
    paid = ai.model(ai.provider(), is_free=False, input_price=100, output_price=1000)
    agent = ai.agent(max_output_tokens=500)
    body = {"agent_id": agent, "question": "Bonjour"}
    ai.admin("POST", "/ai/runs", body, 422)
    ai.pilot("POST", f"/ai/models/{paid}/check", status=422)
    ai.settings(**{"ai.paid_allowed": True, "ai.monthly_budget": 100, "ai.tenant_max_budget": 1.0})
    ai.admin("POST", "/ai/runs", body, 422)  # the company gave no budget
    ai.admin("PUT", "/settings/ai.tenant_budget", {"value": 50}, 204)
    run = ai.ask(agent, "Bonjour")
    assert float(run["steps"][0]["cost"]) == pytest.approx(0.2)  # 1000 x 100 + 100 x 1000, for a million
    usage = ai.admin("GET", "/ai")["usage"]
    assert (float(usage["budget"]), float(usage["people"][0]["cost"])) == (1.0, 0.2)
    assert ai.ana("GET", "/ai")["usage"] is None
    ai.settings(**{"ai.tenant_max_budget": 1.0})
    execute("update ai.run_steps set cost = 0.95")
    ai.admin("POST", "/ai/runs", body, 422)  # 0.05 left is not enough for a long answer
    ai.model(ai.provider(), daily_requests=1)
    assert ai.ask(agent, "Gratuit")["steps"][0]["cost"] == 0
    ai.admin("POST", "/ai/runs", body, 422)  # its quota of the day
    ai.settings(**{"ai.daily_runs": 2})
    ai.model(ai.provider())
    ai.admin("POST", "/ai/runs", body, 422)


def test_exchanges_are_private(ai):
    ai.model(ai.provider())
    agent = ai.agent()
    first = ai.ask(agent, "Un")
    ai.ana("GET", f"/ai/runs/{first['id']}", status=404)
    ai.ana("POST", "/ai/runs", {"agent_id": agent, "question": "Suite", "previous_id": first["id"]}, 404)
    second = ai.ask(agent, "Deux", previous_id=first["id"])
    assert [m["content"] for m in ai.body()["messages"][1:]] == ["Une question ?", "Un", "Une question ?"]
    assert [h["answer"] for h in second["history"]] == ["Un"]
    ai.admin("DELETE", f"/ai/runs/{first['id']}", status=204)
    ai.admin("GET", f"/ai/runs/{first['id']}", status=404)
    assert execute("select question is null and answer is null from ai.runs where id = %s", first["id"])
    waiting = ai.admin("POST", "/ai/runs", {"agent_id": agent, "question": "Non"})["id"]
    ai.admin("POST", f"/ai/runs/{waiting}/cancel", status=204)
    assert not run_next(ai.sb)
    assert "Une question" not in json.dumps(ai.pilot("GET", "/ai/registry"), ensure_ascii=False)


def test_schedules(ai):
    ai.model(ai.provider())
    agent = ai.agent()
    body = {"agent_id": agent, "question": "Le point du jour", "frequency": "daily", "hour": 8}
    one = ai.ana("POST", "/ai/schedules", body)["id"]
    ai.admin("PUT", f"/ai/schedules/{one}", body, 404)
    rpc = lambda: ai.sb.schema("ai").rpc("run_schedules", {}).execute()
    rpc()
    assert not run_next(ai.sb)
    execute("update ai.schedules set next_run_at = now() - interval '1 minute' where id = %s", one)
    rpc(), rpc()
    ai.server.script = ["Tout va bien"]
    assert run_next(ai.sb) and not run_next(ai.sb)  # once
    run = ai.ana("GET", "/ai")["runs"][0]
    assert run["scheduled"] and run["status"] == "done"
    note = next(n for n in ai.ana("GET", "/notifications")["items"] if n["tab"] == "agents")
    assert note["target_id"] == run["id"]
    assert execute("select next_run_at > now() from ai.schedules where id = %s", one)
    # The licence is taken back: the person learns why nothing came.
    ai.admin("PUT", f"/licences/ai_agents/{ai.ana.user}", {"assigned": False}, 204)
    execute("update ai.schedules set next_run_at = now() where id = %s", one)
    rpc()
    assert any(n["title"] == "Demande planifiée non lancée" for n in ai.ana("GET", "/notifications")["items"])
    execute("update ai.runs set finished_at = now() - interval '31 days' where tenant_id = %s", ai.tenant)
    rpc()
    assert ai.ana("GET", "/ai")["runs"] == []
    ai.ana("DELETE", f"/ai/schedules/{one}", status=204)


def test_model_check(ai):
    provider = ai.provider()
    model = ai.model(provider)
    ai.server.script = ["OK", 404]
    assert ai.pilot("POST", f"/ai/models/{model}/check", status=200)["ok"] is True
    result = ai.pilot("POST", f"/ai/models/{model}/check", status=200)
    assert result["ok"] is False and "n'existe pas" in result["message"]
    keyless = ai.model(ai.provider("anthropic", key=None))
    assert "clé" in ai.pilot("POST", f"/ai/models/{keyless}/check", status=200)["message"]
