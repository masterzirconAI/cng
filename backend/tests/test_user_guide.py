"""The user guide of the console names the words of the screen: they must still be there."""
import re
from pathlib import Path

SOURCE = Path(__file__).parents[2] / "frontend" / "src"
GUIDE = (SOURCE / "help" / "guide.ts").read_text()


def test_the_words_of_the_guide_are_on_the_screen():
    screen = "\n".join(p.read_text() for p in SOURCE.rglob("*.ts*") if p.parent.name != "help")
    named = set(re.findall(r"\*\*(.+?)\*\*", GUIDE))
    assert len(named) > 80 and [w for w in sorted(named) if w not in screen] == []


def test_every_page_of_the_menu_has_a_chapter():
    menu = (SOURCE / "shell" / "navigation.ts").read_text().split("PLATFORM_MENU")[0]
    pages = set(re.findall(r'\{ id: "(\w+)", name: "[^"]+"(?:, also: "[^"]*")? \}', menu))
    assert len(pages) > 30 and pages <= set(re.findall(r'\{ page: "(\w+)"', GUIDE))
