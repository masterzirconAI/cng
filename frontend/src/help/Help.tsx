import { Fragment, useEffect, useRef, useState } from "react";
import { HOME, type Section } from "../shell/navigation";
import { GUIDE, type Chapter } from "./guide";

const plain = (text: string) => text.toLowerCase().normalize("NFD").replace(/\p{M}/gu, "").replace(/\*\*/g, "");
const words = (c: Chapter) => plain([c.title, c.intro, ...c.topics.flatMap((t) => [t.title, t.text ?? "", ...(t.steps ?? []), t.note ?? ""])].join(" "));
/** `**` marks the words of the screen. */
const Text = ({ children }: { children: string }) => <>{children.split("**").map((part, i) => (i % 2 ? <strong key={i}>{part}</strong> : <Fragment key={i}>{part}</Fragment>))}</>;

/** The user guide, limited to the pages this member can open. `from`: the page they come from. */
export function Help({ sections, from, onOpen }: { sections: Section[]; from: string | null; onOpen: (tab: string) => void }) {
  const [search, setSearch] = useState("");
  const wanted = useRef<HTMLDetailsElement>(null);
  const pages = new Set(sections.flatMap((s) => s.pages.map((p) => p.id)));
  const typed = plain(search).split(/\s+/).filter(Boolean);
  const chapters = GUIDE.filter((c) => (!c.page || c.page === "notifications" || pages.has(c.page)) && typed.every((w) => words(c).includes(w)));
  useEffect(() => { wanted.current?.scrollIntoView({ block: "start" }); }, []);
  return (
    <>
      <h1>Aide</h1>
      <div className="panel filters"><input type="search" aria-label="Chercher dans l'aide" placeholder="Que voulez-vous faire ?" value={search} onChange={(e) => setSearch(e.target.value)} /></div>
      {chapters.map((c) => (
        <details key={`${c.title} ${typed.length > 0}`} className="panel guide" ref={c.page === from ? wanted : undefined} open={typed.length > 0 || (from && from !== HOME ? c.page === from : !c.page)}>
          <summary><h2>{c.title}</h2><span className="muted">{c.intro}</span></summary>
          {c.topics.map((t) => <section key={t.title}>
            <h3>{t.title}</h3>
            {t.text && <p><Text>{t.text}</Text></p>}
            {t.steps && <ol>{t.steps.map((s) => <li key={s}><Text>{s}</Text></li>)}</ol>}
            {t.note && <p className="muted"><Text>{t.note}</Text></p>}
          </section>)}
          {c.page && <button className="link-button" onClick={() => onOpen(c.page)}>Ouvrir la page {c.title}</button>}
        </details>
      ))}
      {!chapters.length && <p>Aucune réponse. Essayez un autre mot, ou demandez à l'administrateur de votre entreprise.</p>}
    </>
  );
}
