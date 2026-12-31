import type { Session as AuthSession } from "@supabase/supabase-js";
import { useEffect, useState } from "react";
import { api, message, type Me } from "./lib/api";
import { link } from "./lib/link";
import { mustSetPassword, supabase } from "./lib/supabase";
import { AboutApi } from "./pages/AboutApi";
import { Account } from "./pages/Account";
import { Legal } from "./pages/Legal";
import { Login, SecondFactor, SetPassword } from "./pages/Auth";
import { Platform } from "./pages/Platform";
import { Shared } from "./pages/Shared";
import { Sign } from "./pages/Sign";
import { Workspace } from "./pages/Workspace";

const PLATFORM = "platform", ACCOUNT = "account";

export default function App() {
  if (window.location.pathname === "/shared") return <Shared />;
  if (window.location.pathname === "/sign") return <Sign />;
  if (window.location.pathname === "/legal") return <Legal />;
  return window.location.pathname === "/about-api" ? <AboutApi /> : <Session />;
}

function Session() {
  const [session, setSession] = useState<AuthSession | null | undefined>(undefined);
  const [needsPassword, setNeedsPassword] = useState(mustSetPassword);
  const [factor, setFactor] = useState<string | null | undefined>(undefined); // to verify, or null when nothing is missing

  useEffect(() => {
    if (!supabase) return;
    // Fires once with the initial session, then on every change.
    const { data } = supabase.auth.onAuthStateChange((_event, next) => setSession(next));
    return () => data.subscription.unsubscribe();
  }, []);

  const user = session?.user.id;
  useEffect(() => {
    setFactor(undefined);
    if (!user) return;
    supabase!.auth.mfa.getAuthenticatorAssuranceLevel().then(async ({ data }) => {
      const missing = data?.nextLevel === "aal2" && data.currentLevel !== "aal2";
      setFactor(missing ? (await supabase!.auth.mfa.listFactors()).data?.totp[0]?.id ?? null : null); // the API refuses an incomplete session anyway
    });
  }, [user]);

  if (!supabase) {
    return <main className="auth-shell"><section className="auth-card"><h1>Configuration requise</h1><p>Copiez <code>.env.example</code> vers <code>.env.local</code> et renseignez les valeurs Supabase.</p></section></main>;
  }
  if (session === undefined) return <main className="auth-shell" />;
  if (!session) return <Login />;
  if (factor === undefined) return <main className="auth-shell" />;
  if (factor) return <SecondFactor factorId={factor} onDone={() => setFactor(null)} />;
  if (needsPassword) return <SetPassword onDone={() => setNeedsPassword(false)} />;
  return <Shell key={session.user.id} />;
}

function Shell() {
  const [me, setMe] = useState<Me | null>(null);
  const [error, setError] = useState("");
  const [chosen, setChosen] = useState(link.company);

  const reload = () => { api<Me>("/api/v1/me").then(setMe).catch((e) => setError(message(e))); };
  useEffect(reload, []);

  const companies = me?.memberships.filter((m) => m.access || m.needs_two_factor) ?? [];
  const spaces = [
    ...(me?.is_operator ? [{ id: PLATFORM, name: "Administration" }] : []),
    ...companies.map((m) => ({ id: m.tenant.id, name: m.tenant.legal_name })),
  ];
  const lost = !!me && !!chosen && chosen !== ACCOUNT && !spaces.some((s) => s.id === chosen); // a link for another account
  const current = (!lost && chosen) || spaces[0]?.id;
  const membership = companies.find((m) => m.tenant.id === current);

  const blocked = current === PLATFORM ? !!me?.operator_needs_two_factor : !!membership?.needs_two_factor;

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
          <button className={current === ACCOUNT ? "nav active" : "nav"} onClick={() => setChosen(ACCOUNT)}>Mon compte</button>
          <a className="nav" href="/about-api">About API</a>
          <a className="nav" href="/legal">Mentions légales et données</a>
          <button className="nav" onClick={() => supabase!.auth.signOut()}>Se déconnecter</button>
        </div>
      </aside>
      <section className="content">
        {error && <div className="error banner" role="alert">{error}</div>}
        {lost && <div className="notice banner">Ce lien concerne une entreprise à laquelle ce compte n'a pas accès.</div>}
        {!me && !error && <p>Chargement…</p>}
        {me && !spaces.length && current !== ACCOUNT && <p>Aucune entreprise active n'est associée à ce compte. Contactez votre administrateur.</p>}
        {current === ACCOUNT && me && <Account email={me.user.email} onChange={reload} />}
        {blocked && <section className="panel"><h1>Double authentification obligatoire</h1><p>{membership ? `${membership.tenant.legal_name} demande` : "CNG demande"} un code en plus du mot de passe. L'activation prend une minute, avec votre téléphone.</p><div className="actions"><button className="primary" onClick={() => setChosen(ACCOUNT)}>L'activer dans Mon compte</button></div></section>}
        {current === PLATFORM && me && !blocked && <Platform />}
        {membership && !blocked && <Workspace key={membership.tenant.id} membership={membership} access={membership.access!} userId={me!.user.id} onAccessChange={reload} />}
      </section>
    </main>
  );
}
