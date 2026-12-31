"""Agents that consult others, and the search by meaning."""
import json

import pytest

from app.modules.ai import embeddings
from app.modules.ai.runner import run_next

from .conftest import execute
from .test_ai import Server, ai, server  # noqa: F401


# A tiny idea of meaning: how many words of each theme the text holds.
THEMES = (("loyer", "bail", "local", "réparations", "propriétaire"), ("vélo", "cadre", "roue", "pneu"), ("salaire", "paie", "prime"))


def numbers(text):
    words = text.lower()
    return [0.01 + sum(words.count(w) for w in theme) for theme in THEMES]


@pytest.fixture
def meaning(ai, monkeypatch):  # noqa: F811
    """The local server also answers /embeddings."""
    execute("update ai.models set is_active = false where true")
    execute("delete from documents.meaning_index where true")
    execute("delete from core.setting_values where key = 'ai.meaning_search'")
    seen, state = [], {"status": 200}

    def post(url, headers, json, timeout):
        seen.append(json["input"])
        import httpx
        if state["status"] != 200:
            return httpx.Response(state["status"])
        rows = [{"index": i, "embedding": numbers(t)} for i, t in enumerate(json["input"])]
        return httpx.Response(200, json={"data": rows[::-1], "usage": {"prompt_tokens": 1000}})
    monkeypatch.setattr(embeddings.httpx, "post", post)
    ai.seen, ai.state = seen, state
    return ai


def document(ai, title, text, classification="internal", module="GED"):  # noqa: F811
    entity = execute("select id from core.entities where tenant_id = %s limit 1", ai.tenant)
    response = ai.admin.http.post(f"{ai.admin.base}/documents", files={"file": (f"{title}.txt", text.encode())}, data={"entity_id": str(entity), "title": title, "classification": classification, "module": module})
    assert response.status_code == 201, response.text
    execute("update documents.records set ocr_text = %s where id = %s", text, response.json()["id"])
    return response.json()["id"]


def index(ai):  # noqa: F811
    while embeddings.index_next(ai.sb):
        pass


def find(ai, query, api=None, status=200):  # noqa: F811
    found = (api or ai.admin)("POST", "/documents/meaning", {"query": query}, status)
    return [d["title"] for d in found["items"]] if status == 200 else found


def test_passages_keep_the_text_and_end_well():
    text = "\n\n".join(f"Article {i}. " + "Le locataire entretient le local. " * 12 for i in range(20))
    passages = embeddings.cut(text)
    assert all(len(p) <= embeddings.SIZE for p in passages) and len(passages) > 5
    assert all(f"Article {i}." in " ".join(passages) for i in range(20)) and all(p[-1] in ".l" for p in passages)
    assert embeddings.cut("") == [] and embeddings.cut("mot") == ["mot"] and "".join(embeddings.cut("a" * 3000)) == "a" * 3000


def test_documents_are_found_by_their_meaning(meaning):
    ai = meaning
    lease = document(ai, "Contrat Dupont", "Le propriétaire du local garde à sa charge les grosses réparations.")
    document(ai, "Catalogue", "Un vélo avec un cadre léger et des roues solides.")
    secret = document(ai, "Prime", "Le salaire et la prime de Claire", "confidential")
    ai.model(ai.provider(), purpose="embedding", is_free=False, input_price=0.1)
    assert ai.admin("GET", "/documents/modules")["meaning"] is False
    index(ai)
    assert ai.seen == []  # the company did not ask for it: nothing leaves
    assert "pas" in find(ai, "loyer", status=422)["detail"]
    ai.admin("PUT", "/settings/ai.meaning_search", {"value": True}, 204)
    index(ai)
    assert ai.seen == []  # a paid model without a budget
    ai.settings(**{"ai.paid_allowed": True, "ai.monthly_budget": 10, "ai.tenant_max_budget": 10})
    ai.admin("PUT", "/settings/ai.tenant_budget", {"value": 5}, 204)
    index(ai)
    assert ai.admin("GET", "/documents/modules")["meaning"] is True
    assert not any("Claire" in t for batch in ai.seen for t in batch)  # confidential: this provider must not receive it
    assert find(ai, "qui paie le loyer du local ?")[0] == "Contrat Dupont" and find(ai, "un pneu de vélo")[0] == "Catalogue"
    assert float(execute("select sum(cost) from ai.run_steps where kind = 'embedding'")) > 0
    # Rights: Ana reads internal documents only through her role.
    ai.admin("PUT", f"/documents/{lease}", {"title": "Contrat Dupont", "classification": "confidential"}, 204)
    assert "Contrat Dupont" not in find(ai, "loyer", api=ai.ana) and "Contrat Dupont" in find(ai, "loyer")
    # A new text is read again, and everything goes when the company stops.
    execute("update documents.records set ocr_text = 'Un pneu' where id = %s", secret)
    assert execute("select count(*) from documents.meaning_index where document_id = %s", secret) == 0
    ai.admin("PUT", "/settings/ai.meaning_search", {"value": False}, 204)
    assert execute("select count(*) from documents.chunks c join documents.records d on d.id = c.document_id where d.tenant_id = %s", ai.tenant) == 0


def test_a_provider_that_fails_is_asked_again_later(meaning):
    ai = meaning
    document(ai, "Bail", "Le loyer du local")
    ai.model(ai.provider(), purpose="embedding")
    ai.admin("PUT", "/settings/ai.meaning_search", {"value": True}, 204)
    ai.state["status"] = 500
    index(ai)
    assert len(ai.seen) == 1 and execute("select status from documents.meaning_index where tenant_id = %s", ai.tenant) == "failed"
    find(ai, "loyer", status=502)
    ai.state["status"] = 200
    execute("update documents.meaning_index set next_at = now() where true")
    index(ai)
    assert find(ai, "loyer") == ["Bail"]


def test_an_agent_finds_a_passage_by_its_meaning(meaning):
    ai = meaning
    document(ai, "Contrat Dupont", "Le propriétaire du local garde à sa charge les grosses réparations.")
    provider = ai.provider()
    ai.model(provider, purpose="embedding")
    ai.model(provider)
    ai.admin("PUT", "/settings/ai.meaning_search", {"value": True}, 204)
    index(ai)
    import httpx
    from app.modules.ai import providers
    real = httpx.Client()
    embedded = embeddings.httpx.post

    def route(url, **kw):
        return embedded(url, **kw) if url.endswith("/embeddings") else real.post(url, **kw)
    embeddings.httpx.post = route  # the chat goes to the local server, as in the other tests
    assert providers.httpx.post is route
    run = ai.ask(ai.agent("search_documents"), [("search_documents", {"query": "qui paie le loyer ?"})], "Le propriétaire.")
    assert run["answer"] == "Le propriétaire." and "grosses réparations" in ai.body()["messages"][-1]["content"]


def test_an_agent_consults_another_one(ai):  # noqa: F811
    ai.model(ai.provider())
    helper = ai.agent("my_notifications", name="Aide", purpose="Lire les notifications.", instructions="Consigne de l'aide.")
    code = execute("select code from ai.agents where id = %s", helper)
    chief = ai.agent(helpers=[helper], name="Chef")
    run = ai.ask(chief, [("ask_agent", {"agent": code, "question": "Quoi de neuf ?"})], [("my_notifications", {})], "Rien de neuf.", "L'aide dit : rien de neuf.")
    assert (run["status"], run["answer"]) == ("done", "L'aide dit : rien de neuf.")
    assert [(s["agent"], s["name"]) for s in run["steps"] if s["kind"] == "tool"] == [("Aide", "my_notifications"), ("Chef", "ask_agent")]
    first, second = ai.body(0), ai.body(1)
    assert first["tools"][0]["function"]["parameters"]["properties"]["agent"]["enum"] == [code]
    assert "Consigne de l'aide." in second["messages"][0]["content"] and second["messages"][1]["content"] == "Quoi de neuf ?"
    assert "ask_agent" not in json.dumps(second["tools"])  # one level only
    assert "Rien de neuf." in ai.body(3)["messages"][-1]["content"]


def test_several_agents_work_at_the_same_time(ai):  # noqa: F811
    """Each one waits for the other: one after the other, this would never end."""
    import threading
    ai.model(ai.provider())
    helpers = [ai.agent(name=f"Aide {n}") for n in (1, 2)]
    codes = [execute("select code from ai.agents where id = %s", h) for h in helpers]
    together, late = threading.Barrier(2, timeout=10), []
    chat = ai.server.chat

    def answer(step):
        if step == "Vu":
            try:
                together.wait()
            except threading.BrokenBarrierError:
                late.append(step)
        return chat(step)
    ai.server.chat = answer
    try:
        run = ai.ask(ai.agent(helpers=helpers, name="Chef"), [("ask_agent", {"agent": c, "question": f"Pour {c} ?"}) for c in codes], "Vu", "Vu", "Fini.")
    finally:
        ai.server.chat = chat
    assert run["answer"] == "Fini." and not late and run["ai_generated"] is True
    assert sorted(s["agent"] for s in run["steps"] if s["kind"] == "model") == ["Aide 1", "Aide 2", "Chef", "Chef"]
    assert [m["tool_call_id"] for m in ai.body()["messages"] if m["role"] == "tool"] == ["c0", "c1"]  # the answers keep the order of the questions


def test_what_a_consultation_refuses(ai):  # noqa: F811
    ai.model(ai.provider())
    helper = ai.agent(name="Aide")
    code = execute("select code from ai.agents where id = %s", helper)
    chief = ai.agent(helpers=[helper])
    run = ai.ask(chief, [("ask_agent", {"agent": "inconnu", "question": "?"}), ("ask_agent", {"agent": code})], "Tant pis.")
    assert run["answer"] == "Tant pis." and [s["ok"] for s in run["steps"] if s["kind"] == "tool"] == [False, False]
    many = [("ask_agent", {"agent": code, "question": "?"})] * 9
    run = ai.ask(chief, many, *["Oui"] * 8, "Fini.")
    assert run["answer"] == "Fini." and sorted(s["ok"] for s in run["steps"] if s["name"] == "ask_agent") == [False] + [True] * 8
    # The rights stay those of the person who asks, and an agent cannot consult itself.
    ai.pilot("PUT", f"/ai/agents/{helper}", {"code": code, "name": "Aide", "purpose": "Tester.", "instructions": "Réponds.", "helpers": [helper]}, 422)
    ai.ask(ai.agent("my_notifications"), [("ask_agent", {"agent": code, "question": "?"})], "Non.")
    assert "Outil" in ai.body()["messages"][-1]["content"]


def test_confidential_data_stays_with_approved_providers(ai):  # noqa: F811
    approved, other = ai.provider(allows_confidential=True), ai.provider()
    ai.admin("PUT", "/settings/ai.confidential", {"value": True}, 204)
    chief_model = ai.model(approved)
    free = ai.model(other)
    helper = ai.agent("run_report", name="Aide", model_id=free)
    code = execute("select code from ai.agents where id = %s", helper)
    run = ai.ask(ai.agent(helpers=[helper], model_id=chief_model), [("ask_agent", {"agent": code, "question": "Les salaires de Claire ?"})], "Pas de réponse.")
    assert run["answer"] == "Pas de réponse." and len(ai.server.seen) == 2  # the other provider was never called
    # The other way: an ordinary model never receives what an approved one could read.
    helper = ai.agent("run_report", name="Aide", model_id=chief_model)
    code = execute("select code from ai.agents where id = %s", helper)
    ai.ask(ai.agent(helpers=[helper], model_id=free), [("ask_agent", {"agent": code, "question": "?"})], [("run_report", {"report": "headcount", "start": "2026-01-01", "end": "2026-12-31"})], "Refusé.", "Fini.")
    assert "confidentielles" in ai.body(2)["messages"][-1]["content"]
