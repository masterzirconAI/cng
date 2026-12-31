"""How documents are cut, and how the references and figures of an answer are checked."""
import io
import zipfile

from app.modules.ai.grounding import Grounds, unknown_figures, values, without_references
from app.modules.documents.passages import cut, heading_of, to_embed
from app.modules.documents.reading import read

OFFICE = "application/vnd.openxmlformats-officedocument."


def test_every_word_is_kept_in_passages_of_the_right_size():
    text = "\n\n".join(f"Article {i}. " + "Le locataire entretient le local. " * 60 for i in range(1, 9))
    for size, overlap in ((1200, 150), (300, 1000), (4000, 0)):
        found = cut(text, size, overlap)
        assert all(0 < len(p.body) <= size for p in found)
        assert {p.heading for p in found} == {f"Article {i}" for i in range(1, 9)}
        assert all(sum(p.body.startswith(f"Article {i}.") for p in found) == 1 for i in range(1, 9))
    assert " ".join(p.body for p in cut(text, 1200, 0)).split() == text.split()
    assert cut("") == [] == cut("\f \n") and [p.body for p in cut("mot")] == ["mot"] and "".join(p.body for p in cut("a" * 3000)) == "a" * 3000


def test_a_passage_knows_its_page_and_its_title():
    found = cut("CONTRAT DE BAIL\nEntre les parties\f\fArticle 2 - Loyer\nLe loyer est de 850 € par mois et le preneur\frègle le premier jour ouvré de chaque mois.\nArticle 3 - Durée\nNeuf ans.", 300, 60)
    assert [(p.page, p.heading) for p in found] == [(1, "CONTRAT DE BAIL"), (3, "Article 2 - Loyer"), (4, "Article 2 - Loyer"), (4, "Article 3 - Durée")]
    assert "le preneur règle le premier" in found[2].body  # the sentence that the page cut
    assert cut("Une seule page")[0].page is None
    assert to_embed("Bail", found[2]).split("\n")[:2] == ["Bail", "Article 2 - Loyer"] and to_embed("Bail", found[3]).count("Article 3") == 1


def test_a_table_of_contents_stays_together():
    assert len(cut("SOMMAIRE\n" + "\n".join(f"Article {i} Objet numéro {i}" for i in range(1, 9)) + "\nArticle 1 Objet\nLe présent contrat fixe les conditions de la location.")) == 1


def test_titles():
    assert all(heading_of(t) for t in ("Article 12 : Résiliation", "ANNEXE A", "3.2 Conditions de paiement", "CONDITIONS GÉNÉRALES", "II. Objet du contrat"))
    assert not any(heading_of(t) for t in ("article 1231 du Code civil", "Le loyer est payé d'avance.", "12 rue de la Paix, 75002 Paris. Bâtiment B", "SAS", "1 226,97 €", "2026-12-31"))


def office(kind, **files):
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w") as z:
        for name, content in files.items():
            z.writestr(name.replace("__", "/") + ".xml", content)
    return read(out.getvalue(), OFFICE + kind).text


def test_tables_and_slides():
    text = office("spreadsheetml.sheet", xl__sharedStrings="<sst><si><t>Poste</t></si><si><r><t>Loyer </t></r><r><t>&amp; charges</t></r></si></sst>",
                  xl__worksheets__sheet1='<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="inlineStr"><is><t>Montant</t></is></c></row><row><c r="A2" s="1" t="s"><v>1</v></c><c r="C2"/><c r="B2"><v>850.5</v></c></row>')
    assert text == "Poste | Montant\nLoyer & charges | 850.5"
    text = office("wordprocessingml.document", word__document="<w:p><w:t>Prix</w:t></w:p><w:tbl><w:tr><w:tc><w:p><w:t>Loyer</w:t></w:p></w:tc><w:tc><w:p><w:t>850 €</w:t></w:p></w:tc></w:tr></w:tbl>")
    assert text == "Prix\nLoyer | 850 €"
    text = office("presentationml.presentation", **{f"ppt__slides__slide{i}": f"<a:p><a:t>Page {i}</a:t></a:p>" for i in (10, 2, 1)})
    assert [(p.body, p.page) for p in cut(text)] == [("Page 1", 1), ("Page 2", 2), ("Page 10", 3)]


def test_references_are_checked_and_numbered_again():
    g = Grounds()
    assert [g.cite("a", "Bail", 1, "", "un"), g.cite("b", "Devis", None, "", "deux"), g.cite("a", "Bail", 1, "", "un"), g.cite("c", "Plan", 2, "", "trois")] == [1, 2, 1, 3]
    answer, sources, doubts = g.check("Le loyer court [3]. Il est dû [source 1, 3][9]. Rien [8].", "")
    assert answer == "Le loyer court [1]. Il est dû [2][1]. Rien." and doubts == {}
    assert [(s["n"], s["title"], s["passage"]) for s in sources] == [(1, "Plan", "trois"), (2, "Bail", "un")]
    assert g.check("Je pense que oui.", "")[1:] == ([], {"uncited": True})
    assert Grounds().check("Voir [1].", "") == ("Voir.", [], {}) and without_references("Oui [1], [2, 3].") == "Oui,."


def test_figures_that_nobody_gave():
    seen = values('{"total": 1226.97, "taux": "5,5 %", "ref": "FA-2026-0012", "loyer": "1 850,00 €"}')
    assert unknown_figures("1\u202f226,97 €, soit 1 227 € ou 1226,97, à 5,5 %, en 2026, pour 1850 € et 12 lots", seen) == []
    assert unknown_figures("Le total est de 3 076,97 € et 7,5 % en 2031", seen) == ["3 076,97", "7,5", "2031"]
    g = Grounds()
    g.saw("850")
    assert g.check("Le loyer est de 900 €.", "")[2] == {"figures": ["900"]} and g.check("Vous dites 900 €.", "Est-ce 900 ?")[2] == {}
