import { useEffect, useRef, useState, type ReactNode } from "react";
import { forgetPlace } from "../lib/link";
import { supabase } from "../lib/supabase";
import { Icon } from "./Icon";
import { HELP, HOME, INBOX, type Section } from "./navigation";
import { Search } from "./Search";

export const ACCOUNT = "account";
export type Space = { id: string; name: string };
/** What every screen of the console shares. */
export type Console = { spaces: Space[]; space: string; email: string | null; name: string | null; go: (space: string, tab?: string, open?: string | null) => void };

type Props = { console: Console; sections?: Section[]; page?: string; unread?: number; company?: string; children: ReactNode };

/** The menu, the top bar and, on a phone, the bottom bar around a page. `company`: the path of its API, for a home page, notifications and the search in its data. */
export function Frame({ console: { spaces, space, email, name: person, go }, sections = [], page = "", unread = 0, company, children }: Props) {
  const [drawer, setDrawer] = useState(false);
  const [searching, setSearching] = useState(false);
  const menuButton = useRef<HTMLButtonElement>(null);
  const closeButton = useRef<HTMLButtonElement>(null);
  const section = sections.find((s) => s.pages.some((p) => p.id === page));
  const title = section?.pages.find((p) => p.id === page)?.name ?? { [HOME]: "Accueil", [INBOX]: "Notifications", [HELP]: "Aide", [ACCOUNT]: "Mon compte" }[page] ?? "";
  const name = spaces.find((s) => s.id === space)?.name ?? "CNG";
  const open = (tab: string) => { setDrawer(false); go(space, tab); };
  const close = () => setDrawer(false);

  useEffect(() => { document.title = title ? `${title} · CNG` : "CNG"; }, [title]);
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "k") { e.preventDefault(); setSearching(true); }
    };
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  }, []);
  useEffect(() => {
    if (!drawer) return;
    closeButton.current?.focus();
    const key = (e: KeyboardEvent) => { if (e.key === "Escape") close(); };
    const wide = window.matchMedia("(min-width: 901px)"), widened = () => setDrawer(false);
    window.addEventListener("keydown", key);
    wide.addEventListener("change", widened);
    return () => { window.removeEventListener("keydown", key); wide.removeEventListener("change", widened); menuButton.current?.focus({ preventScroll: true }); };
  }, [drawer]);

  const badge = unread > 0 && <b className="count" aria-label={`${unread} non lues`}>{unread > 99 ? "99+" : unread}</b>;
  const item = (id: string, label: string, icon: string, extra?: ReactNode) => (
    <button className={id === page ? "nav top active" : "nav top"} aria-current={id === page ? "page" : undefined} onClick={() => open(id)}><Icon name={icon} />{label}{extra}</button>
  );

  return (
    <div className="shell">
      <a className="skip" href="#page">Aller au contenu</a>
      <aside className={drawer ? "sidebar open" : "sidebar"} aria-label="Menu">
        <div className="brand"><span className="brand-mark">C</span>
          {spaces.length > 1
            ? <select aria-label="Espace" value={spaces.some((s) => s.id === space) ? space : ""} onChange={(e) => { setDrawer(false); go(e.target.value); }}>
                {!spaces.some((s) => s.id === space) && <option value="" disabled>Choisir un espace</option>}
                {spaces.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
              </select>
            : <b>{spaces[0]?.name ?? "CNG"}</b>}
          <button ref={closeButton} className="icon-button drawer-only" aria-label="Fermer le menu" onClick={close}><Icon name="close" /></button>
        </div>
        <nav aria-label="Pages">
          {company && item(HOME, "Accueil", "home")}
          {company && item(INBOX, "Notifications", "bell", badge)}
          {/* No page of this space on screen (account, blocked): the way back is its first page. */}
          {sections.length === 1 ? sections[0].pages.map((p) => <Leaf key={p.id} name={p.name} active={p.id === page} onClick={() => open(p.id)} />)
            : sections.map((s) => <Branch key={s.id} section={s} page={page} onOpen={open} />)}
          {!company && !sections.length && spaces.map((s) => <Leaf key={s.id} name={s.name} active={false} onClick={() => { setDrawer(false); go(s.id); }} />)}
        </nav>
        <div className="sidebar-bottom">
          <button className={page === ACCOUNT ? "nav active" : "nav"} aria-current={page === ACCOUNT ? "page" : undefined} onClick={() => { setDrawer(false); go(ACCOUNT); }}>
            <span className="avatar" aria-hidden="true">{(person || email)?.[0]?.toUpperCase() ?? "?"}</span><span className="who">{person || "Mon compte"}<small>{email}</small></span></button>
          <a className="icon-button" href="/about-api" aria-label="Documentation de l'API" title="Documentation de l'API"><Icon name="code" /></a>
          <button className="icon-button" aria-label="Se déconnecter" title="Se déconnecter" onClick={() => { forgetPlace(); supabase!.auth.signOut(); }}><Icon name="out" /></button>
        </div>
      </aside>
      {drawer && <div className="backdrop" onClick={close} />}
      <div className="main" inert={drawer}>
        <header className="topbar">
          <p className="crumbs">{[name, section?.name, title].filter((part, i, all) => part && part !== all[i - 1]).map((part) => <span key={part}>{part}</span>)}</p>
          <button className="search-button" onClick={() => setSearching(true)}><Icon name="search" /><span>Rechercher</span><kbd>Ctrl K</kbd></button>
          {company && page !== HELP && <button className="icon-button help" aria-label="Aide" title="Aide sur cette page" onClick={() => go(space, HELP, page)}><Icon name="help" /></button>}
          {company && <button className="icon-button" aria-label={unread ? `Notifications, ${unread} non lues` : "Notifications"} onClick={() => open(INBOX)}><Icon name="bell" />{unread > 0 && <i className="dot" />}</button>}
        </header>
        <main className="content" id="page" tabIndex={-1}>{children}</main>
        <footer className="legal-link"><a href="/legal">Mentions légales et données personnelles</a></footer>
      </div>
      <nav className="bottombar" aria-label="Raccourcis" inert={drawer}>
        {company && <button className={page === HOME ? "active" : ""} aria-current={page === HOME ? "page" : undefined} onClick={() => open(HOME)}><Icon name="home" />Accueil</button>}
        <button onClick={() => setSearching(true)}><Icon name="search" />Rechercher</button>
        {company && <button className={page === INBOX ? "active" : ""} aria-current={page === INBOX ? "page" : undefined} onClick={() => open(INBOX)}><Icon name="bell" />Notifications{badge}</button>}
        <button ref={menuButton} aria-expanded={drawer} onClick={() => setDrawer(true)}><Icon name="menu" />Menu</button>
      </nav>
      {searching && <Search sections={sections} spaces={spaces.filter((s) => s.id !== space)} onClose={() => setSearching(false)} company={company} onPage={open} onFound={(tab, id) => go(space, tab, id)} onSpace={(id) => { setDrawer(false); go(id); }} />}
    </div>
  );
}

const Leaf = ({ name, active, onClick }: { name: string; active: boolean; onClick: () => void }) =>
  <button className={active ? "nav leaf active" : "nav leaf"} aria-current={active ? "page" : undefined} onClick={onClick}>{name}</button>;

/** A section of the menu. The one with the current page opens by itself. */
function Branch({ section, page, onOpen }: { section: Section; page: string; onOpen: (tab: string) => void }) {
  const holds = section.pages.some((p) => p.id === page);
  const [open, setOpen] = useState(holds);
  useEffect(() => { if (holds) setOpen(true); }, [holds]);
  return (
    <div className="branch">
      <button className={holds ? "nav top holds" : "nav top"} aria-expanded={open} aria-controls={`menu-${section.id}`} onClick={() => setOpen(!open)}><Icon name={section.icon} />{section.name}<Icon name="chevron" /></button>
      <div className="leaves" id={`menu-${section.id}`} hidden={!open}>{section.pages.map((p) => <Leaf key={p.id} name={p.name} active={p.id === page} onClick={() => onOpen(p.id)} />)}</div>
    </div>
  );
}
