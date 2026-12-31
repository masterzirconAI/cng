import { useEffect, useState } from "react";

/** What the address opens: `/?company=…&tab=documents&open=…`, as written in the e-mails. */
export type Place = { company: string; tab: string; open: string | null };

function read(): Place {
  const asked = new URLSearchParams(window.location.search);
  return { company: asked.get("company") ?? "", tab: asked.get("tab") ?? "", open: asked.get("open") };
}

/** The current place follows the address, so that Back, reload and bookmarks work. `visit` changes each time, even for the same page. */
export function usePlace() {
  const [state, setState] = useState(() => ({ place: read(), visit: 0 }));
  useEffect(() => {
    const back = () => setState((s) => ({ place: read(), visit: s.visit + 1 }));
    window.addEventListener("popstate", back);
    return () => window.removeEventListener("popstate", back);
  }, []);
  const go = (company: string, tab = "", open: string | null = null) => {
    const query = new URLSearchParams({ company, ...(tab && { tab }), ...(open && { open }) });
    if (`?${query}` !== window.location.search) window.history.pushState(null, "", `/?${query}`);
    setState((s) => ({ place: { company, tab, open }, visit: s.visit + 1 }));
    window.scrollTo(0, 0);
  };
  return { ...state, go };
}

/** The next person to sign in on this device starts normally. */
export const forgetPlace = () => window.history.replaceState(null, "", "/");
