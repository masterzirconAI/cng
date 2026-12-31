"""Search in the passages of documents, by words and by meaning.

For the meaning, texts become lists of numbers, close to each other when they say the same thing.
"""
import json
import logging
import time

import httpx
from supabase import Client

from ...tenants import call
from ..documents.passages import CUTTER, cut, to_embed
from .providers import TIMEOUT, ProviderError, explain_status, secret

log = logging.getLogger("cng.meaning")
BATCH = 32  # passages sent together


def embed(model: dict, texts: list[str]) -> tuple[list[list[float]], int]:
    """The numbers of each text, and the tokens that were read."""
    key = secret(model["provider"])
    try:
        response = httpx.post(model["base_url"].rstrip("/") + "/embeddings", headers={"Authorization": f"Bearer {key}"} if key else {}, json={"model": model["model"], "input": texts}, timeout=TIMEOUT)
    except (httpx.HTTPError, httpx.InvalidURL) as exc:
        raise ProviderError("Le fournisseur ne répond pas.") from exc
    if response.status_code != 200:
        raise ProviderError(explain_status(response.status_code))
    try:
        data = response.json()
        rows = [[float(n) for n in row["embedding"]] for row in sorted(data["data"], key=lambda r: r["index"])]
        tokens = (data.get("usage") or {}).get("prompt_tokens") or sum(map(len, texts)) // 3
    except (ValueError, KeyError, TypeError, AttributeError) as exc:
        raise ProviderError("La réponse du fournisseur est illisible.") from exc
    if len(rows) != len(texts) or not all(rows):
        raise ProviderError("La réponse du fournisseur est incomplète.")
    return rows, tokens


def counted(sb: Client, tenant_id: str, model: dict, texts: list[str]) -> list[list[float]]:
    started, tokens, ok = time.monotonic(), 0, False
    try:
        rows, tokens = embed(model, texts)
        ok = True
        return rows
    finally:
        sb.schema("ai").rpc("record_embedding", {"p_tenant": tenant_id, "p_model": model["id"], "p_tokens": tokens, "p_ms": int((time.monotonic() - started) * 1000), "p_ok": ok}).execute()


def index_next(sb: Client) -> bool:
    """Cuts one document into passages, and computes their vectors if its company searches by meaning. False when there is none."""
    db = sb.schema("documents")
    job = db.rpc("claim_passages", {"p_cutter": CUTTER}).execute().data
    if not job:
        return False
    model, passages, vectors, error = job["model"], None, None, None
    try:
        passages = cut(job["text"], job["size"], job["overlap"])
        if model:
            texts, vectors = [model["document_prefix"] + to_embed(job["title"], p) for p in passages], []
            for i in range(0, len(texts), BATCH):
                vectors += counted(sb, job["tenant_id"], model, texts[i:i + BATCH])
    except ProviderError as exc:  # the search by words works meanwhile
        log.warning("Document %s has no vectors: %s", job["document_id"], exc)
        vectors, error = None, str(exc)
    except Exception:
        log.exception("Document %s was not prepared", job["document_id"])
        vectors, error = None, "La préparation a échoué."
    rows = passages and [{"page": p.page, "heading": p.heading, "body": p.body, "embedding": json.dumps(v) if v else None} for p, v in zip(passages, vectors or [None] * len(passages))]
    db.rpc("finish_passages", {"p_document": job["document_id"], "p_attempt": job["attempt"], "p_wanted": job["wanted"], "p_cutting": job["cutting"], "p_key": model["key"] if model and vectors is not None else None,
                               "p_passages": rows, "p_error": error}).execute()
    return True


def available(sb: Client, tenant_id, user) -> dict | None:
    return call(sb, "ai", "meaning_model", tenant_id, user)


def settings(sb: Client) -> dict:
    return sb.schema("documents").rpc("search_settings", {}).execute().data


def vectors_of(sb: Client, tenant_id, model: dict, queries: list[str]) -> list[list[float]]:
    return [v for i in range(0, len(queries), BATCH) for v in counted(sb, str(tenant_id), model, [model["query_prefix"] + q for q in queries[i:i + BATCH]])]


def search(sb: Client, tenant_id, user, query: str, model: dict | None, sensitive: bool, limit: int, per_document: int, document_id=None) -> tuple[list[dict], bool]:
    """The best passages, and whether meaning was used. Without a model, or when its provider fails, the words alone are searched."""
    vector = None
    if model:
        try:
            vector = vectors_of(sb, tenant_id, model, [query])[0]
        except ProviderError as exc:
            log.warning("The search by meaning failed: %s", exc)
    return find(sb, tenant_id, user, query, model, vector, sensitive, limit, per_document, document_id), vector is not None


def find(sb: Client, tenant_id, user, query: str, model: dict | None, vector: list[float] | None, sensitive: bool, limit: int, per_document: int, document_id=None) -> list[dict]:
    """`query` empty: by meaning only. `vector` empty: by words only."""
    by_meaning = model if vector else None
    return call(sb, "documents", "search_passages", tenant_id, user, query=query, key=by_meaning and by_meaning["key"], embedding=json.dumps(vector) if by_meaning else None,
                min_closeness=by_meaning["min_closeness"] if by_meaning else 0, sensitive=sensitive, document=document_id and str(document_id), limit=limit, per_document=per_document)
