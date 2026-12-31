"""Search by meaning: texts become lists of numbers, close to each other when they say the same thing."""
import json
import logging
import time

import httpx
from supabase import Client

from ...tenants import call
from .providers import TIMEOUT, ProviderError, explain_status, secret

log = logging.getLogger("cng.meaning")
SIZE, OVERLAP, MAX_CHUNKS, BATCH = 1200, 150, 500, 32  # characters, passages of one document, passages sent together


def cut(text: str) -> list[str]:
    """Passages of about SIZE characters that end with a paragraph, a sentence or a word, and share a few words."""
    text, passages, start = "\n".join(" ".join(line.split()) for line in text.splitlines()).strip(), [], 0
    while start < len(text) and len(passages) < MAX_CHUNKS:
        end = min(start + SIZE, len(text))
        if end < len(text):
            for mark in ("\n\n", "\n", ". ", " "):
                found = text.rfind(mark, start + SIZE // 2, end)
                if found > 0:
                    end = found + len(mark)
                    break
        if passage := text[start:end].strip():
            passages.append(passage)
        if end >= len(text):
            break
        next_word = text.find(" ", max(start + 1, end - OVERLAP), end)
        start = next_word + 1 if next_word > 0 else end
    return passages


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
    """Prepares one document for the search by meaning. False when there is none."""
    db = sb.schema("documents")
    job = db.rpc("claim_meaning", {}).execute().data
    if not job:
        return False
    chunks = None
    try:
        passages = [f"{job['title']}\n{p}" for p in cut(job["text"])]
        rows = []
        for i in range(0, len(passages), BATCH):
            rows += counted(sb, job["tenant_id"], job["model"], passages[i:i + BATCH])
        chunks = [{"body": p, "embedding": json.dumps(r)} for p, r in zip(passages, rows)]
    except ProviderError as exc:
        log.warning("Document %s was not prepared: %s", job["document_id"], exc)
    except Exception:
        log.exception("Document %s was not prepared", job["document_id"])
    db.rpc("finish_meaning", {"p_document": job["document_id"], "p_attempt": job["attempt"], "p_chunks": chunks}).execute()
    return True


def available(sb: Client, tenant_id, user) -> dict | None:
    return call(sb, "ai", "meaning_model", tenant_id, user)


def search(sb: Client, tenant_id, user, model: dict, query: str, sensitive: bool, limit: int) -> list[dict]:
    row = counted(sb, str(tenant_id), model, [query])[0]
    return call(sb, "documents", "search_meaning", tenant_id, user, model=model["id"], embedding=json.dumps(row), sensitive=sensitive, limit=limit)
