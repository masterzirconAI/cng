"""Cuts the text of a document into passages, which are what the search finds and what an answer quotes.

A passage stays on one page, starts at an article when there is one, and knows the title above it.
"""
import re
from dataclasses import dataclass

CUTTER = "1"  # change it with the rules below: every document is then cut again
PAGE = "\f"  # between two pages of a text that was read
ARTICLE = re.compile(r"(?:Article|ARTICLE|Chapitre|CHAPITRE|Titre|TITRE|Section|SECTION|Annexe|ANNEXE|Clause|CLAUSE)\s+(?:\d{1,3}(?:\.\d+)*|[IVXLC]+|[A-Z]|1er|[Pp]remier|PREMIER|unique)\b")
NUMBERED = re.compile(r"(?:\d{1,2}(?:\.\d{1,2}){0,3}[.)]?|[IVX]+[.)])\s+[A-ZÀ-Ý][^.;:]{2,90}")
CAPITALS = re.compile(r"[A-ZÀ-Ý][A-ZÀ-Ý '’\-,:&/()]{5,90}")
LONGEST_TITLE = 110
SHORTEST = 40  # characters under a title: less stays with what follows, such as the lines of a table of contents


@dataclass(frozen=True)
class Passage:
    body: str
    page: int | None = None  # None when the text does not say where its pages end
    heading: str = ""


def heading_of(line: str) -> str:
    """The title this line gives, or nothing."""
    if found := ARTICLE.match(line):
        return line if len(line) <= LONGEST_TITLE else found[0]
    return line if len(line) <= LONGEST_TITLE and (NUMBERED.fullmatch(line) or CAPITALS.fullmatch(line)) else ""


def cut(text: str, size: int = 1200, overlap: int = 150) -> list[Passage]:
    """Passages of at most `size` characters. One that stops in the middle of a text shares its last words with the next."""
    overlap, passages, heading, before = min(overlap, size // 3), [], "", ""
    pages = text.split(PAGE)
    for number, page in enumerate(pages, 1):
        lines = [" ".join(line.split()) for line in page.split("\n")]
        text, titles, position = "\n".join(lines), [], 0
        for line in lines:
            if title := heading_of(line):
                titles.append((position, title, len(line) + 1))
            position += len(line) + 1
        text = text.rstrip()
        start = len(text) - len(text.lstrip())
        # A sentence that began on the page before.
        lead = tail(before, overlap) if before and before[-1] not in ".!?:;" and text[start:start + 1].islower() else ""
        while start < len(text):
            room = size - (len(lead) + 1 if lead else 0)
            end = min(start + room, len(text))
            at_title = next((p for p, _, _ in titles if start < p < end and p - start - sum(n for q, _, n in titles if start <= q < p) >= SHORTEST), None)
            if at_title is not None:
                end = at_title
            elif end < len(text):
                for mark in ("\n\n", "\n", ". ", " "):
                    found = text.rfind(mark, start + room // 2, end)
                    if found > 0:
                        end = found + len(mark)
                        break
            heading = next((title for p, title, _ in reversed(titles) if p <= start), heading)
            if body := text[start:end].strip():
                passages.append(Passage(f"{lead} {body}" if lead else body, number if len(pages) > 1 else None, heading))
            lead = ""
            if end < len(text) and at_title is None:
                word = text.find(" ", max(start + 1, end - overlap), end) if overlap else -1
                end = word + 1 if word > 0 else end
            start = end
        before = text or before
    return passages


def tail(text: str, length: int) -> str:
    """The last words of a text."""
    if len(text) <= length:
        return " ".join(text.split())
    return " ".join(text[len(text) - length:].split(None, 1)[1:]) if length else ""


def to_embed(title: str, passage: Passage) -> str:
    """A passage with what it does not say itself: its document and the title above it."""
    return "\n".join(part for part in (title, "" if passage.body.startswith(passage.heading) else passage.heading, passage.body) if part)
