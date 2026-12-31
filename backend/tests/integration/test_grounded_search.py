"""Search in passages, sources of the answers and measure of the search."""
import os

from app.modules.ai import embeddings

from .conftest import execute
from .search_corpus import DOCUMENTS, QUESTIONS
from .test_ai import ai, server  # noqa: F401
from .test_ai_team import document, find, index, meaning  # noqa: F401

LEASE = ("BAIL COMMERCIAL\nEntre la SCI Dupont et la société Exemple.\n\fArticle 2 - Loyer\nLe loyer annuel est de 14 400 € hors taxes, payable d'avance.\n"
         "Article 3 - Réparations\nLe propriétaire garde à sa charge les grosses réparations.\n\fArticle 4 - Durée\nLe bail dure neuf ans.")


def turn_on(ai, **model):  # noqa: F811
    created = ai.model(ai.provider(), purpose="embedding", **model)
    ai.admin("PUT", "/settings/ai.meaning_search", {"value": True}, 204)
    return created


def passages(ai, query, api=None):  # noqa: F811
    return (api or ai.admin)("POST", "/documents/passages", {"query": query}, 200)["items"]


def test_words_find_the_passage_without_any_provider(meaning):  # noqa: F811
    ai = meaning
    document(ai, "Bail Dupont", LEASE)
    document(ai, "Facture FA-2026-0012", "Facture FA-2026-0012 du 3 mars 2026, vélo électrique.")
    document(ai, "Facture FA-2026-0013", "Facture FA-2026-0013 du 4 mars 2026, vélo électrique.")
    index(ai)
    best = passages(ai, "Qui paie les reparations ?")[0]  # no accent, whole question
    assert (best["title"], best["page"], best["heading"]) == ("Bail Dupont", 2, "Article 3 - Réparations") and "grosses réparations" in best["passage"]
    assert find(ai, "FA-2026-0012")[0] == "Facture FA-2026-0012" and find(ai, "la facture FA-2026-0013")[0] == "Facture FA-2026-0013"
    assert find(ai, "recette de la tarte aux pommes") == [] == find(ai, "le la les ?")
    assert find(ai, "l'avenant \\' | ! & (") == []  # nothing in a question is an operator
    asked = passages(ai, "Est-ce que tu peux me dire quelle est la durée du bail, s'il te plaît ?")
    assert asked[0]["heading"] == "Article 4 - Durée" and {p["title"] for p in asked} == {"Bail Dupont"}
    assert ai.seen == []


def test_a_refused_reading_is_never_used(meaning):  # noqa: F811
    ai = meaning
    doc = document(ai, "Scan", "Le loyer du local")
    index(ai)
    assert find(ai, "loyer") == ["Scan"]
    execute("update documents.ocr_jobs set status = 'done', review_status = 'rejected' where document_id = %s", doc)
    assert find(ai, "loyer") == [] and ai.admin("GET", "/documents/search-quality")["refused"] == 1


def test_meaning_and_words_complete_each_other(meaning):  # noqa: F811
    ai = meaning
    document(ai, "Bail", "Le propriétaire du local garde les réparations.")
    document(ai, "Note 4471", "Dossier 4471 : vélo rendu.")
    document(ai, "Paie", "Le salaire de mars.")
    turn_on(ai, min_closeness=0.9, query_prefix="query: ", document_prefix="passage: ")
    index(ai)
    assert all(t.startswith("passage: ") for batch in ai.seen for t in batch)
    assert find(ai, "loyer") == ["Bail"]  # other words, same meaning; the others are too far
    assert ai.seen[-1] == ["query: loyer"]
    assert find(ai, "4471") == ["Note 4471"] or find(ai, "4471")[0] == "Note 4471"


def test_a_change_prepares_the_document_again(meaning):  # noqa: F811
    ai = meaning
    doc = document(ai, "Bail", "Le loyer du local.")
    model = turn_on(ai)
    index(ai)
    sent = len(ai.seen)
    index(ai)
    assert len(ai.seen) == sent  # nothing to do twice
    ai.admin("PUT", f"/documents/{doc}", {"title": "Contrat Martin", "classification": "internal"}, 204)
    index(ai)
    assert "Contrat Martin" in ai.seen[-1][0] and find(ai, "Martin")[0] == "Contrat Martin"
    # The same model under another name at the provider: its vectors cannot be compared with the old ones.
    key = execute("select model_key from documents.passage_index where document_id = %s", doc)
    execute("update ai.models set model = 'another' where id = %s", model)
    assert ai.admin("GET", "/documents/search-quality")["with_meaning"] == 0
    index(ai)
    assert execute("select model_key from documents.passage_index where document_id = %s", doc) not in (key, None)
    ai.settings(**{"search.passage_size": 300})
    try:
        index(ai)
        assert "/300/" in execute("select cutting from documents.passage_index where document_id = %s", doc)
    finally:
        ai.settings(**{"search.passage_size": 1200})


def test_rights_come_first(meaning):  # noqa: F811
    ai = meaning
    for i in range(70):  # more than what the search ranks
        document(ai, f"Secret {i}", "Le loyer du local, loyer du local.", "confidential")
    document(ai, "Ouvert", "Une phrase longue où le mot loyer du local passe une seule fois, parmi beaucoup d'autres mots.")
    index(ai)
    assert find(ai, "loyer du local", api=ai.ana) == ["Ouvert"]
    assert "Ouvert" not in find(ai, "secret loyer du local")



def test_the_company_stops_while_a_document_is_prepared(meaning):  # noqa: F811
    ai = meaning
    document(ai, "Bail", "Le loyer du local")
    index(ai)
    turn_on(ai)
    db = ai.sb.schema("documents")
    job = db.rpc("claim_passages", {"p_cutter": embeddings.CUTTER}).execute().data
    ai.admin("PUT", "/settings/ai.meaning_search", {"value": False}, 204)
    db.rpc("finish_passages", {"p_document": job["document_id"], "p_attempt": job["attempt"], "p_wanted": job["wanted"], "p_cutting": job["cutting"], "p_key": job["model"]["key"],
                               "p_passages": [{"page": None, "heading": "", "body": "x", "embedding": "[1,2,3]"}], "p_error": None}).execute()
    assert execute("select count(*) from documents.passages where tenant_id = %s", ai.tenant) == 1
    assert execute("select count(*) from documents.passages where tenant_id = %s and embedding is not null", ai.tenant) == 0 and find(ai, "loyer") == ["Bail"]


def test_answers_show_their_sources(meaning):  # noqa: F811
    ai = meaning
    doc = document(ai, "Bail Dupont", LEASE)
    index(ai)
    ai.model(ai.provider())
    agent = ai.agent("search_documents", "read_document")
    run = ai.ask(agent, [("search_documents", {"query": "montant du loyer annuel"})], "Le loyer est de 14 400 € par an [1], soit 1 300 € par mois [7].")
    assert run["answer"] == "Le loyer est de 14 400 € par an [1], soit 1 300 € par mois."
    assert [(s["title"], s["page"], s["readable"]) for s in run["sources"]] == [("Bail Dupont", 2, True)] and "14 400" in run["sources"][0]["passage"]
    assert run["doubts"] == {"figures": ["1 300"]}
    assert "numéro de source" in ai.body()["messages"][0]["content"]
    # The numbers of an earlier answer are not given back to the model.
    follow = ai.ask(agent, "D'accord.", previous_id=run["id"])
    assert "par an, soit" in ai.body()["messages"][2]["content"] and follow["sources"] == []
    # An answer without a source says so.
    assert ai.ask(agent, [("search_documents", {"query": "loyer"})], "Je crois que oui.")["doubts"] == {"uncited": True}
    # The passage follows the rights of the day, and leaves with the document.
    execute("update documents.records set classification = 'confidential' where id = %s", doc)
    assert ai.admin("GET", f"/ai/runs/{run['id']}")["sources"][0]["readable"] is True
    execute("update documents.records set current_version = 0, title = 'Document supprimé', ocr_text = null where id = %s", doc)
    assert ai.admin("GET", f"/ai/runs/{run['id']}")["sources"] == [{"n": 1, "readable": False}]
    assert "14 400" not in str(execute("select sources::text from ai.runs where id = %s", run["id"]))
    ai.admin("DELETE", f"/ai/runs/{run['id']}", status=204)
    assert execute("select sources = '[]' and doubts = '{}' from ai.runs where id = %s", run["id"])


def test_sources_are_hidden_from_someone_who_lost_the_document(meaning):  # noqa: F811
    ai = meaning
    doc = document(ai, "Bail Dupont", LEASE)
    index(ai)
    ai.model(ai.provider())
    run = ai.ask(ai.agent("search_documents"), [("search_documents", {"query": "durée du bail"})], "Neuf ans [1].", api=ai.ana)
    assert run["sources"][0]["page"] == 3
    execute("update documents.records set classification = 'confidential' where id = %s", doc)
    assert ai.ana("GET", f"/ai/runs/{run['id']}")["sources"] == [{"n": 1, "readable": False}]


def test_a_long_document_is_read_in_parts(meaning):  # noqa: F811
    ai = meaning
    doc = document(ai, "Règlement", "\f".join(f"Article {i} - Règle\n" + f"La règle numéro {i} s'applique. " * 60 for i in range(1, 41)))
    index(ai)
    ai.model(ai.provider())
    agent = ai.agent("search_documents", "read_document")
    ai.ask(agent, [("read_document", {"document_id": doc}), ("read_document", {"document_id": doc, "part": 3}), ("read_document", {"document_id": doc, "part": 99}), ("search_documents", {"query": "Article 37", "document_id": doc})], "Vu.")
    first, last, missing, inside = [m["content"] for m in ai.body()["messages"][-4:]]
    assert '"parts": 4' in first and '"page": 1,' in first and "numéro 1 " in first and "numéro 38 " not in first and "numéro 38 " in last
    assert "partie" in missing and '"page": 37' in inside


def test_the_search_is_measured(meaning):  # noqa: F811
    ai = meaning
    bail, velo = document(ai, "Bail", "Le propriétaire du local garde les réparations."), document(ai, "Catalogue", "Un vélo avec un cadre léger.")
    base = "/documents/search-quality"
    ai.admin("POST", f"{base}/measure", status=422)
    ai.ana("GET", base, status=403)
    ai.ana("POST", f"{base}/questions", {"question": "Qui paie ?", "document_id": bail}, 403)
    ids = [ai.admin("POST", f"{base}/questions", body)["id"] for body in (
        {"question": "le loyer", "document_id": bail}, {"question": "cadre du vélo", "document_id": velo}, {"question": "recette de cuisine"})]
    index(ai)
    found = ai.admin("POST", f"{base}/measure", status=200)
    assert found["ways"] == {"words": {"first": 1, "in_five": 1, "nothing": 1}} and (found["with_document"], found["without_document"]) == (2, 1)
    turn_on(ai, min_closeness=0.9)
    index(ai)
    found = ai.admin("POST", f"{base}/measure", status=200)
    assert found["ways"]["both"] == {"first": 2, "in_five": 2, "nothing": 1} and found["questions"][0]["closeness"] > found["questions"][0]["closest_other"]
    ai.admin("DELETE", f"{base}/questions/{ids[0]}", status=204)
    state = ai.admin("GET", base)
    assert [q["title"] for q in state["questions"]] == ["Catalogue", None] and (state["documents"], state["ready"], state["with_meaning"]) == (2, 2, 2)


def test_quality_on_a_small_company(meaning, monkeypatch):  # noqa: F811
    """By words alone, then with a real model when TEST_EMBEDDINGS_URL gives one (OpenAI format), such as multilingual-e5-small."""
    ai = meaning
    ids = {title: document(ai, title, text) for title, text in DOCUMENTS.items()}
    for question, title in QUESTIONS:
        ai.admin("POST", "/documents/search-quality/questions", {"question": question, "document_id": title and ids[title]})
    measure = lambda: ai.admin("POST", "/documents/search-quality/measure", status=200)  # noqa: E731
    index(ai)
    words = measure()["ways"]["words"]
    assert words["first"] >= 20 and words["nothing"] >= 5
    if not (url := os.getenv("TEST_EMBEDDINGS_URL")):
        return
    monkeypatch.undo()
    provider = ai.provider()
    execute("update ai.providers set base_url = %s where id = %s", url, provider)
    ai.model(provider, purpose="embedding", query_prefix="query: ", document_prefix="passage: ", min_closeness=0.8)
    ai.admin("PUT", "/settings/ai.meaning_search", {"value": True}, 204)
    index(ai)
    found = measure()
    assert found["ways"]["both"]["in_five"] >= 38 and found["ways"]["both"]["nothing"] >= 4
