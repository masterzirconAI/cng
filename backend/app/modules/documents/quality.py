"""Measures the search with questions whose right document is known."""
from supabase import Client

from ..ai import embeddings

DEPTH = 10  # documents looked at for each question


def measure(sb: Client, tenant_id, user, questions: list[dict], model: dict | None) -> dict:
    """For each way to search: how often the right document comes first, or among the first five, and how often nothing is found when nothing should be."""
    vectors = embeddings.vectors_of(sb, tenant_id, model, [q["question"] for q in questions]) if model else [None] * len(questions)
    results = []
    for q, vector in zip(questions, vectors):
        ways = {"words": (q["question"], None)} | ({"meaning": ("", vector), "both": (q["question"], vector)} if model else {})
        found = {way: embeddings.find(sb, tenant_id, user, query, model, v, True, DEPTH, 1) for way, (query, v) in ways.items()}
        ranks = {way: next((i for i, r in enumerate(rows, 1) if r["id"] == q["document_id"]), None) if q["document_id"] else len(rows) for way, rows in found.items()}
        # Without the threshold: what helps to choose it.
        close = embeddings.find(sb, tenant_id, user, "", model | {"min_closeness": 0}, vector, True, DEPTH, 1) if model else []
        results.append({"id": q["id"], "ranks": ranks, "closeness": next((r["closeness"] for r in close if r["id"] == q["document_id"]), None),
                        "closest_other": next((r["closeness"] for r in close if r["id"] != q["document_id"]), None)})
    expected, empty = [r for q, r in zip(questions, results) if q["document_id"]], [r for q, r in zip(questions, results) if not q["document_id"]]
    ways = results[0]["ranks"]
    return {"questions": results, "with_document": len(expected), "without_document": len(empty), "ways": {way: {
        "first": sum(r["ranks"][way] == 1 for r in expected), "in_five": sum((r["ranks"][way] or 99) <= 5 for r in expected), "nothing": sum(r["ranks"][way] == 0 for r in empty)} for way in ways}}
