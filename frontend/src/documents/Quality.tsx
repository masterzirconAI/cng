import { useState, type FormEvent } from "react";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";

type Question = { id: string; question: string; document_id: string | null; title: string | null };
type State = {
  documents: number; without_text: number; partial: number; refused: number; ready: number; waiting: number; passages: number; failed: number; error: string | null;
  meaning: boolean; usable: boolean; model: string | null; min_closeness: number | null; with_meaning: number; kept_here: number; questions: Question[];
};
type Way = "words" | "meaning" | "both";
type Measure = {
  with_document: number; without_document: number; ways: Partial<Record<Way, { first: number; in_five: number; nothing: number }>>;
  questions: { id: string; ranks: Partial<Record<Way, number | null>>; closeness: number | null; closest_other: number | null }[];
};
const WAYS: Record<Way, string> = { words: "Par les mots", meaning: "Par le sens", both: "Les deux ensemble" };
const ENOUGH = 10; // questions, before a threshold is suggested

/** What the search covers, and how often it finds the right document. */
export function Quality({ path, canChange, onOpen, onClose }: { path: string; canChange: boolean; onOpen: (id: string) => void; onClose: () => void }) {
  const base = `${path}/search-quality`;
  const { data, error, reload } = useLoad<State>(base);
  const [filter, setFilter] = useState("");
  const documents = useLoad<{ items: { id: string; title: string }[] }>(`${path}?${new URLSearchParams({ limit: "100", search: filter })}`);
  const [found, setFound] = useState<Measure | null>(null);
  const { busy, error: actionError, run } = useAction();
  const back = <button className="link-button back" onClick={onClose}>← Retour à la liste</button>;
  if (!data) return <>{back}<Alert>{error}</Alert></>;
  const add = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    const form = event.currentTarget, values = new FormData(form);
    run(async () => { await api(`${base}/questions`, { question: values.get("question"), document_id: values.get("document") || null }); form.reset(); setFound(null); reload(); });
  };
  const way: Way = found?.ways.both ? "both" : "words";
  const result = (q: Question) => {
    const rank = found?.questions.find((r) => r.id === q.id)?.ranks[way];
    if (!found || rank === undefined) return null;
    const good = q.document_id ? rank === 1 : rank === 0;
    return <span className={`status ${good ? "good" : q.document_id && rank ? "info" : "bad"}`}>{q.document_id ? (rank ? `${rank}${rank === 1 ? "er" : "e"}` : "Pas trouvé") : rank ? "Trouve à tort" : "Rien, comme attendu"}</span>;
  };
  const closeness = found?.questions.flatMap((q) => (q.closeness === null ? [] : [q.closeness])) ?? [];
  const threshold = closeness.length >= ENOUGH ? Math.max(0, Math.floor(Math.min(...closeness) * 100 - 1) / 100) : null;
  return (
    <>
      {back}
      <h1>Qualité de la recherche</h1>
      <Alert>{actionError}</Alert>
      <section className="panel" aria-label="Documents couverts">
        <div className="title-row"><h2>Documents couverts</h2>{canChange && data.failed > 0 && <button className="secondary" disabled={busy} onClick={() => run(async () => { await api(`${base}/retry`, {}); reload(); })}>Réessayer maintenant</button>}</div>
        <dl className="facts">
          <div><dt>Prêts pour la recherche</dt><dd>{data.ready} sur {data.documents}</dd></div>
          <div><dt>Passages</dt><dd>{data.passages.toLocaleString("fr-FR")}</dd></div>
          {data.waiting > 0 && <div><dt>En préparation</dt><dd>{data.waiting}</dd></div>}
          {data.without_text > 0 && <div><dt>Sans texte lu</dt><dd>{data.without_text}</dd></div>}
          {data.partial > 0 && <div><dt>Lus en partie seulement</dt><dd>{data.partial}</dd></div>}
          {data.refused > 0 && <div><dt>Écartés, lecture refusée</dt><dd>{data.refused}</dd></div>}
          {data.meaning && <div><dt>Recherche par le sens</dt><dd>{data.with_meaning} sur {data.documents} avec {data.model}</dd></div>}
          {data.kept_here > 0 && <div><dt>Sensibles, jamais envoyés au fournisseur</dt><dd>{data.kept_here}</dd></div>}
        </dl>
        {data.failed > 0 && <p className="notice banner">{data.failed} document{data.failed > 1 ? "s" : ""} en échec : {data.error}</p>}
        {!data.meaning && <p className="muted">Les mots exacts sont cherchés sur ce serveur, sans rien envoyer à l'extérieur. Pour trouver aussi un texte écrit avec d'autres mots, activez la recherche par le sens dans Réglages.</p>}
        {data.meaning && !data.usable && <p className="notice banner">Le budget ou le quota du modèle est atteint : seuls les mots sont cherchés pour le moment.</p>}
      </section>
      <section className="panel" aria-label="Questions de test">
        <div className="title-row"><h2>Questions de test</h2>{data.questions.length > 0 && <button className="primary" disabled={busy} onClick={() => run(async () => setFound(await api(`${base}/measure`, {})))}>{busy ? "Mesure…" : "Mesurer"}</button>}</div>
        <p className="muted">Écrivez de vraies questions de vos équipes et le document qui y répond. Ajoutez aussi des questions sans réponse : la recherche ne doit alors rien trouver.</p>
        {found && <div className="table-wrap"><table>
          <thead><tr><th>Recherche</th><th className="num">Bon document en premier</th><th className="num">Dans les cinq premiers</th><th className="num">Rien trouvé quand il n'y a rien</th></tr></thead>
          <tbody>{(Object.keys(WAYS) as Way[]).filter((w) => found.ways[w]).map((w) => <tr key={w}><td>{WAYS[w]}</td><td className="num">{found.ways[w]!.first} sur {found.with_document}</td><td className="num">{found.ways[w]!.in_five} sur {found.with_document}</td><td className="num">{found.ways[w]!.nothing} sur {found.without_document}</td></tr>)}</tbody>
        </table></div>}
        {threshold !== null && <p className="muted">Proximité minimale conseillée pour ce modèle : {threshold.toLocaleString("fr-FR")} (actuelle : {(data.min_closeness ?? 0).toLocaleString("fr-FR")}). Le Pilote la règle dans Agents IA, sur le modèle.</p>}
        {data.questions.length > 0 && <div className="table-wrap"><table>
          <thead><tr><th>Question</th><th>Document attendu</th>{found && <th>Résultat</th>}<th /></tr></thead>
          <tbody>{data.questions.map((q) => <tr key={q.id}><td className="text">{q.question}</td>
            <td>{q.document_id ? <button className="link-button" onClick={() => onOpen(q.document_id!)}>{q.title}</button> : "Aucun"}</td>{found && <td>{result(q)}</td>}
            <td className="row-actions">{canChange && <button className="link-button" disabled={busy} onClick={() => run(async () => { await api(`${base}/questions/${q.id}`, undefined, "DELETE"); reload(); })}>Supprimer</button>}</td></tr>)}</tbody>
        </table></div>}
        {canChange && <form onSubmit={add} aria-label="Nouvelle question de test">
          <div className="fields">
            <Field label="Question" wide><input name="question" required minLength={2} maxLength={500} /></Field>
            <Field label="Filtrer les documents"><input type="search" value={filter} onChange={(e) => setFilter(e.target.value)} /></Field>
            <Field label="Document qui y répond"><select name="document"><option value="">Aucun : rien ne doit être trouvé</option>{documents.data?.items.map((d) => <option key={d.id} value={d.id}>{d.title}</option>)}</select></Field>
          </div>
          <div className="actions"><button disabled={busy}>Ajouter la question</button></div>
        </form>}
      </section>
    </>
  );
}
