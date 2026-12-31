"""The two ways to talk to a model: the Anthropic API, and the chat API that most other providers and local servers share.

A conversation keeps the messages in the format of its provider and only grows.
"""
import json
from dataclasses import dataclass, field
from urllib.parse import urlsplit

import anthropic
import httpx

from ...config import get_settings

TIMEOUT = 180


class ProviderError(Exception):
    """The model did not answer. The message can be shown and never holds a key."""


@dataclass
class Call:
    id: str
    name: str
    input: dict | None  # None: the model wrote something that is not JSON


@dataclass
class Reply:
    text: str
    input_tokens: int
    output_tokens: int
    calls: list[Call] = field(default_factory=list)
    problem: str = ""  # why the answer cannot be used


REFUSED, CUT = "Le modèle a refusé de répondre à cette demande.", "La réponse était trop longue et a été coupée."


class AnthropicConversation:
    def __init__(self, model: dict, key: str, system: str, tools: list[dict], max_tokens: int):
        self.client = anthropic.Anthropic(api_key=key, base_url=model["base_url"] or "https://api.anthropic.com", timeout=TIMEOUT, max_retries=1)
        self.request = {"model": model["model"], "max_tokens": max_tokens, "system": system}
        if tools:
            self.request["tools"] = [{"name": t["name"], "description": t["description"], "input_schema": t["schema"]} for t in tools]
        self.messages: list = []

    def say(self, role: str, text: str) -> None:
        self.messages.append({"role": role, "content": text})

    def ask(self, last: bool = False) -> Reply:
        request = self.request | ({"tool_choice": {"type": "none"}} if last and "tools" in self.request else {})
        try:
            with self.client.messages.stream(**request, messages=self.messages) as stream:
                answer = stream.get_final_message()
        except anthropic.AuthenticationError as exc:
            raise ProviderError("La clé du fournisseur est refusée.") from exc
        except anthropic.PermissionDeniedError as exc:
            raise ProviderError("La clé n'a pas accès à ce modèle.") from exc
        except anthropic.NotFoundError as exc:
            raise ProviderError("Ce modèle n'existe pas chez le fournisseur.") from exc
        except anthropic.RateLimitError as exc:
            raise ProviderError("Le quota du fournisseur est atteint.") from exc
        except anthropic.APIStatusError as exc:
            raise ProviderError(f"Le fournisseur a répondu par une erreur ({exc.status_code}).") from exc
        except anthropic.APIConnectionError as exc:
            raise ProviderError("Le fournisseur ne répond pas.") from exc
        self.messages.append({"role": "assistant", "content": answer.content})  # unchanged, with the reasoning blocks
        usage = answer.usage
        tokens = usage.input_tokens + (usage.cache_creation_input_tokens or 0) + (usage.cache_read_input_tokens or 0)
        reply = Reply("".join(b.text for b in answer.content if b.type == "text"), tokens, usage.output_tokens)
        if answer.stop_reason == "tool_use":
            reply.calls = [Call(b.id, b.name, b.input if isinstance(b.input, dict) else None) for b in answer.content if b.type == "tool_use"]
        elif answer.stop_reason not in ("end_turn", "stop_sequence"):
            reply.problem = {"refusal": REFUSED, "max_tokens": CUT}.get(answer.stop_reason, "Le modèle s'est arrêté avant la fin.")
        return reply

    def results(self, results: list[tuple[Call, str, bool]]) -> None:
        self.messages.append({"role": "user", "content": [
            {"type": "tool_result", "tool_use_id": call.id, "content": text, "is_error": not ok} for call, text, ok in results]})


class ChatConversation:
    def __init__(self, model: dict, key: str, system: str, tools: list[dict], max_tokens: int):
        self.url = model["base_url"].rstrip("/") + "/chat/completions"
        self.headers = {"Authorization": f"Bearer {key}"} if key else {}  # a local server may have none
        # OpenAI renamed this parameter; the others kept the first name.
        limit = "max_completion_tokens" if (urlsplit(self.url).hostname or "").endswith("openai.com") else "max_tokens"
        self.request = {"model": model["model"], limit: max_tokens}
        if tools:
            self.request["tools"] = [{"type": "function", "function": {"name": t["name"], "description": t["description"], "parameters": t["schema"]}} for t in tools]
        self.messages: list = [{"role": "system", "content": system}]

    def say(self, role: str, text: str) -> None:
        self.messages.append({"role": role, "content": text})

    def ask(self, last: bool = False) -> Reply:
        request = self.request | ({"tool_choice": "none"} if last and "tools" in self.request else {})
        try:
            response = httpx.post(self.url, headers=self.headers, json=request | {"messages": self.messages}, timeout=TIMEOUT)
        except (httpx.HTTPError, httpx.InvalidURL) as exc:
            raise ProviderError("Le fournisseur ne répond pas.") from exc
        if response.status_code != 200:
            raise ProviderError(explain_status(response.status_code))
        try:
            data = response.json()
            choice = data["choices"][0]
            message, stop = choice["message"], choice.get("finish_reason")
            text = message.get("content") or ""
            usage = data.get("usage") or {}
            # Some servers do not count: about three characters for a token, on the high side.
            reply = Reply(text, usage.get("prompt_tokens") or len(json.dumps(self.messages)) // 3, usage.get("completion_tokens") or len(json.dumps(message)) // 3)
            calls = message.get("tool_calls") or []
            for call in calls:
                try:
                    given = json.loads(call["function"]["arguments"] or "{}")
                except ValueError:
                    given = None
                reply.calls.append(Call(call["id"], call["function"]["name"], given if isinstance(given, dict) else None))
        except (ValueError, KeyError, IndexError, TypeError, AttributeError) as exc:
            raise ProviderError("La réponse du fournisseur est illisible.") from exc
        if stop in ("length", "content_filter"):
            reply.calls, reply.problem = [], CUT if stop == "length" else REFUSED
        self.messages.append({"role": "assistant", "content": text} | ({"tool_calls": calls} if calls else {}))
        return reply

    def results(self, results: list[tuple[Call, str, bool]]) -> None:
        self.messages += [{"role": "tool", "tool_call_id": call.id, "content": text} for call, text, _ in results]


def explain_status(status: int) -> str:
    return {401: "La clé du fournisseur est refusée.", 403: "La clé n'a pas accès à ce modèle.", 404: "Ce modèle n'existe pas chez le fournisseur.",
            429: "Le quota du fournisseur est atteint."}.get(status, f"Le fournisseur a répondu par une erreur ({status}).")


def secret(provider: str) -> str:
    key = get_settings().ai_keys.get(provider)
    return key.get_secret_value() if key else ""


def has_key(provider: str) -> bool:
    return bool(secret(provider))


def open_conversation(model: dict, system: str, tools: list[dict], max_tokens: int) -> AnthropicConversation | ChatConversation:
    key = secret(model["provider"])
    if model["protocol"] == "anthropic":
        if not key:
            raise ProviderError("La clé de ce fournisseur n'est pas sur le serveur.")
        return AnthropicConversation(model, key, system, tools, max_tokens)
    return ChatConversation(model, key, system, tools, max_tokens)
