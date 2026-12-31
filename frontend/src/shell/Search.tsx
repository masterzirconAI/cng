import { useEffect, useRef, useState } from "react";
import type { Space } from "./Frame";
import { find, type Section } from "./navigation";

type Props = { sections: Section[]; spaces: Space[]; onClose: () => void; onPage: (id: string) => void; onSpace: (id: string) => void };

/** Go to a page by typing part of its name, with the arrows and Enter or by touch. */
export function Search({ sections, spaces, onClose, onPage, onSpace }: Props) {
  const dialog = useRef<HTMLDialogElement>(null);
  const [typed, setTyped] = useState("");
  const [at, setAt] = useState(0);
  useEffect(() => { if (!dialog.current!.open) dialog.current!.showModal(); }, []);
  const results = [
    ...find(sections, typed).map(({ page, section }) => ({ key: page.id, name: page.name, where: section.name, go: () => onPage(page.id) })),
    ...find([{ id: "spaces", name: "Changer d'espace", icon: "", pages: spaces }], typed).map(({ page, section }) => ({ key: page.id, name: page.name, where: section.name, go: () => onSpace(page.id) })),
  ];
  const choose = (i: number) => { if (!results[i]) return; onClose(); results[i].go(); };
  const move = (step: number) => {
    const next = (at + step + results.length) % (results.length || 1);
    setAt(next);
    document.getElementById(`found-${next}`)?.scrollIntoView({ block: "nearest" });
  };
  return (
    <dialog ref={dialog} className="search" aria-label="Rechercher une page" onClose={onClose} onClick={(e) => { if (e.target === dialog.current) onClose(); }}>
      <input type="search" autoFocus role="combobox" aria-expanded="true" aria-controls="found" aria-activedescendant={results[at] && `found-${at}`} aria-label="Nom de la page" placeholder="Devis, TVA, congés…"
        value={typed} onChange={(e) => { setTyped(e.target.value); setAt(0); }}
        onKeyDown={(e) => {
          if (e.key === "ArrowDown" || e.key === "ArrowUp") { e.preventDefault(); move(e.key === "ArrowDown" ? 1 : -1); }
          if (e.key === "Enter") { e.preventDefault(); choose(at); }
          if (e.key === "Escape") { e.preventDefault(); onClose(); }
        }} />
      <ul id="found" role="listbox" aria-label="Pages">
        {results.map((r, i) => <li key={r.key} id={`found-${i}`} role="option" aria-selected={i === at} onClick={() => choose(i)}>{r.name}<span>{r.where}</span></li>)}
      </ul>
      {!results.length && <p className="muted" role="status">Aucune page ne correspond à « {typed} ».</p>}
    </dialog>
  );
}
