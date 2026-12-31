import { useState } from "react";
import { api } from "../lib/api";
import { Alert, useAction } from "../lib/ui";
import { MODULES } from "./labels";

type Passage = { id: string; title: string; module: string; classification: string; page: number | null; heading: string; passage: string };

const short = (text: string) => (text.length > 420 ? `${text.slice(0, 420)}…` : text);

/** The page and the title above the passage, unless it starts with it. */
const where = (p: Passage) => [p.page && `Page ${p.page}`, !p.passage.startsWith(p.heading) && p.heading].filter(Boolean).join(", ");

/** Asks a question to the documents: the passages that answer, grouped by document, best first. */
export function Passages({ path, meaning, onOpen }: { path: string; meaning: boolean; onOpen: (id: string) => void }) {
  const [found, setFound] = useState<{ items: Passage[]; meaning: boolean } | null>(null);
  const { busy, error, run } = useAction();
  const documents = [...new Set(found?.items.map((p) => p.id))].map((id) => found!.items.filter((p) => p.id === id));
  return (
    <section className="panel" aria-label="Chercher un passage">
      <form className="filters" onSubmit={(e) => { e.preventDefault(); const query = new FormData(e.currentTarget).get("query"); run(async () => setFound(await api(`${path}/passages`, { query }))); }}>
        <input type="search" name="query" required minLength={2} maxLength={500} aria-label="Votre question" placeholder="Posez une question : qui paie les réparations du local ?" />
        <button className="secondary" disabled={busy}>{busy ? "Recherche…" : "Chercher un passage"}</button>
        {found && <button type="button" className="link-button" onClick={() => setFound(null)}>Effacer</button>}
      </form>
      <Alert>{error}</Alert>
      {found && <>
        {meaning && !found.meaning && <p className="notice banner">Le service de recherche par le sens ne répond pas : seuls les mots de la question ont été cherchés.</p>}
        <ul className="talk">{documents.map(([first, ...others]) => <li key={first.id}>
          <header><button className="link-button" onClick={() => onOpen(first.id)}>{first.title}</button> <span>{MODULES[first.module]}</span>{first.classification === "confidential" && <span className="status bad">Confidentiel</span>}</header>
          {[first, ...others].map((p, i) => <div key={i} className="passage">{where(p) && <strong>{where(p)}</strong>}<p>{short(p.passage)}</p></div>)}
        </li>)}
          {!documents.length && <li>Aucun passage ne correspond. Essayez avec les mots du document.</li>}</ul>
      </>}
    </section>
  );
}
