import { useEffect, useRef, useState } from "react";
import type { Space } from "./Frame";
import { useLoad } from "../lib/ui";
import { find, type Section } from "./navigation";

type Found = { tab: string; id: string; name: string; detail: string | null };
type Props = { sections: Section[]; spaces: Space[]; company?: string; onClose: () => void; onFound: (tab: string, id: string) => void; onPage: (id: string) => void; onSpace: (id: string) => void };

/** Go to a page or to a record of the company by typing part of its name, with the arrows and Enter or by touch. */
export function Search({ sections, spaces, company, onClose, onFound, onPage, onSpace }: Props) {
  const dialog = useRef<HTMLDialogElement>(null);
  const [typed, setTyped] = useState("");
  const [at, setAt] = useState(0);
  useEffect(() => { if (!dialog.current!.open) dialog.current!.showModal(); }, []);
  const [asked, setAsked] = useState("");
  useEffect(() => { const timer = setTimeout(() => setAsked(typed.trim()), 250); return () => clearTimeout(timer); }, [typed]);
  const { data } = useLoad<{ items: Found[] }>(company && asked.length > 1 ? `${company}/search?q=${encodeURIComponent(asked)}` : "");
  const pages = sections.flatMap((s) => s.pages);
  const records = asked.length > 1 && asked === typed.trim() ? data?.items ?? [] : [];
  const results = [
    ...find(sections, typed).map(({ page, section }) => ({ key: page.id, name: page.name, where: section.name, go: () => onPage(page.id) })),
    ...find([{ id: "spaces", name: "Changer d'espace", icon: "", pages: spaces }], typed).map(({ page, section }) => ({ key: page.id, name: page.name, where: section.name, go: () => onSpace(page.id) })),
    ...records.flatMap((r) => pages.filter((p) => p.id === r.tab).map((p) => ({ key: `${r.tab} ${r.id}`, name: r.detail ? `${r.name} · ${r.detail}` : r.name, where: p.name, go: () => onFound(r.tab, r.id) }))),
  ];
  const choose = (i: number) => { if (!results[i]) return; onClose(); results[i].go(); };
  const move = (step: number) => {
    const next = (at + step + results.length) % (results.length || 1);
    setAt(next);
    document.getElementById(`found-${next}`)?.scrollIntoView({ block: "nearest" });
  };
  return (
    <dialog ref={dialog} className="search" aria-label="Rechercher" onClose={onClose} onClick={(e) => { if (e.target === dialog.current) onClose(); }}>
      <input type="search" autoFocus role="combobox" aria-expanded="true" aria-controls="found" aria-activedescendant={results[at] && `found-${at}`} aria-label="Page, client, numéro de facture" placeholder="Page, client, numéro de facture…"
        value={typed} onChange={(e) => { setTyped(e.target.value); setAt(0); }}
        onKeyDown={(e) => {
          if (e.key === "ArrowDown" || e.key === "ArrowUp") { e.preventDefault(); move(e.key === "ArrowDown" ? 1 : -1); }
          if (e.key === "Enter") { e.preventDefault(); choose(at); }
          if (e.key === "Escape") { e.preventDefault(); onClose(); }
        }} />
      <ul id="found" role="listbox" aria-label="Résultats">
        {results.map((r, i) => <li key={r.key} id={`found-${i}`} role="option" aria-selected={i === at} onClick={() => choose(i)}>{r.name}<span>{r.where}</span></li>)}
      </ul>
      {!results.length && <p className="muted" role="status">Rien ne correspond à « {typed} ».</p>}
    </dialog>
  );
}
