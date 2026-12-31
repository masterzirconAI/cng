"""What an answer rests on: the passages an agent received, those it quotes, and the figures nobody gave it."""
import re
import threading
from decimal import Decimal

REFERENCE = re.compile(r"\s?\[\s*(?:sources?\s*)?\d{1,3}(?:\s*(?:,|;|et)\s*(?:sources?\s*)?\d{1,3})*\s*\]", re.I)
SPACES = " \u00a0\u202f"
NUMBER = re.compile(rf"(?<![\w.,])(?:\d{{1,3}}(?:[{SPACES}]\d{{3}})+(?!\d)|\d+)(?:[.,]\d+)?")
PLAIN = re.compile(r"\d+(?:[.,]\d+)?")
RULES = """- Chaque passage de document porte un numéro de source. Écris ce numéro entre crochets juste après chaque information que tu en tires, par exemple [2]. Ne cite que des numéros reçus, jamais un autre.
- Si les passages reçus ne répondent pas à la question, dis-le clairement au lieu de deviner. Si deux passages se contredisent, donne les deux."""


class Grounds:
    """Shared by the agents of one request, which can work at the same time."""

    def __init__(self):
        self._lock, self._sources, self._numbers, self._seen = threading.Lock(), [], {}, set()

    def cite(self, document_id: str, title: str, page: int | None, heading: str, passage: str) -> int:
        """The number of a passage, the same each time it is given."""
        with self._lock:
            key = (str(document_id), passage)
            if key not in self._numbers:
                self._numbers[key] = len(self._sources) + 1
                self._sources.append({"document_id": str(document_id), "title": title, "page": page, "heading": heading, "passage": passage})
            return self._numbers[key]

    def saw(self, text: str) -> None:
        """Keeps the figures of a result, to compare them with those of the answer."""
        with self._lock:
            self._seen |= values(text)

    def check(self, answer: str, question: str) -> tuple[str, list[dict], dict]:
        """The answer with its references numbered from 1, the passages they name, and what could not be checked."""
        used: list[int] = []

        def renumber(found: re.Match) -> str:
            known = [n for n in map(int, re.findall(r"\d+", found[0])) if 0 < n <= len(self._sources)]
            for n in known:
                if n not in used:
                    used.append(n)
            space = found[0][0] if known and found[0][0] != "[" else ""
            return space + "".join(f"[{used.index(n) + 1}]" for n in dict.fromkeys(known))

        answer = REFERENCE.sub(renumber, answer).strip()
        doubts = {}
        if self._sources and not used:
            doubts["uncited"] = True
        if self._seen and (unknown := unknown_figures(without_references(answer), self._seen | values(question))):
            doubts["figures"] = unknown[:10]
        return answer, [{"n": i, **self._sources[n - 1]} for i, n in enumerate(used, 1)], doubts


def without_references(text: str) -> str:
    """An earlier answer, whose numbers mean nothing in a new request."""
    return REFERENCE.sub("", text)


def number(text: str) -> Decimal:
    return Decimal(re.sub(rf"[{SPACES}]", "", text).replace(",", ".")).normalize()


def values(text: str) -> set[Decimal]:
    return {number(m) for pattern in (NUMBER, PLAIN) for m in pattern.findall(text)}


def unknown_figures(answer: str, seen: set[Decimal]) -> list[str]:
    """Amounts, years and rates of the answer that no tool gave, even rounded: a calculation, or an invention. Small whole numbers are left out."""
    unknown = []
    for text in dict.fromkeys(NUMBER.findall(answer)):
        value = number(text)
        places = len(re.split("[.,]", text)[1]) if re.search("[.,]", text) else 0
        if (value >= 100 or places) and value not in seen and not any(round(s, places) == value for s in seen if abs(s - value) <= 1):
            unknown.append(text)
    return unknown
