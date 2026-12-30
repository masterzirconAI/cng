import type { Session as AuthSession } from "@supabase/supabase-js";
import { useEffect, useState } from "react";
import { api, message, type Me } from "./lib/api";
import { mustSetPassword, supabase } from "./lib/supabase";
import { AboutApi } from "./pages/AboutApi";
import { Login, SetPassword } from "./pages/Auth";
import { Platform } from "./pages/Platform";
import { Workspace } from "./pages/Workspace";

const PLATFORM = "platform";

export default function App() {
  return window.location.pathname === "/about-api" ? <AboutApi /> : <Session />;
}

function Session() {
  const [session, setSession] = useState<AuthSession | null | undefined>(undefined);
  const [needsPassword, setNeedsPassword] = useState(mustSetPassword);

  useEffect(() => {
    if (!supabase) return;
    // Fires once with the initial session, then on every change.
    const { data } = supabase.auth.onAuthStateChange((_event, next) => setSession(next));
    return () => data.subscription.unsubscribe();
  }, []);

  if (!supabase) {
    return <main className="auth-shell"><section className="auth-card"><h1>Configuration requise</h1><p>Copiez <code>.env.example</code> vers <code>.env.local</code> et renseignez les valeurs Supabase.</p></section></main>;
  }
  if (session === undefined) return <main className="auth-shell" />;
  if (!session) return <Login />;
  if (needsPassword) return <SetPassword onDone={() => setNeedsPassword(false)} />;
  return <Shell key={session.user.id} />;
}

function Shell() {
  const [me, setMe] = useState<Me | null>(null);
  const [error, setError] = useState("");
  const [chosen, setChosen] = useState("");

  const reload = () => { api<Me>("/api/v1/me").then(setMe).catch((e) => setError(message(e))); };
  useEffect(reload, []);

  const companies = me?.memberships.filter((m) => m.access) ?? [];
  const spaces = [
    ...(me?.is_operator ? [{ id: PLATFORM, name: "Administration" }] : []),
    ...companies.map((m) => ({ id: m.tenant.id, name: m.tenant.legal_name })),
  ];
  const current = chosen || spaces[0]?.id;
  const membership = companies.find((m) => m.tenant.id === current);

  return (
    <main className="shell">
      <aside className="sidebar">
        <div className="brand"><span className="brand-mark">C</span><b>CNG</b></div>
        <p className="nav-caption">ESPACES</p>
        <nav>
          {spaces.map((s) => (
            <button key={s.id} className={s.id === current ? "nav active" : "nav"} aria-current={s.id === current ? "page" : undefined} onClick={() => setChosen(s.id)}>{s.name}</button>
          ))}
        </nav>
        <div className="sidebar-bottom">
          <span>{me?.user.email}</span>
          <a className="nav" href="/about-api">About API</a>
          <button className="nav" onClick={() => supabase!.auth.signOut()}>Se déconnecter</button>
        </div>
      </aside>
      <section className="content">
        {error && <div className="error banner" role="alert">{error}</div>}
        {!me && !error && <p>Chargement…</p>}
        {me && !spaces.length && <p>Aucune entreprise active n'est associée à ce compte. Contactez votre administrateur.</p>}
        {current === PLATFORM && me && <Platform />}
        {membership && <Workspace key={membership.tenant.id} membership={membership} access={membership.access!} userId={me!.user.id} onAccessChange={reload} />}
      </section>
    </main>
  );
}
