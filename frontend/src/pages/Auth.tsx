import { useState, type FormEvent } from "react";
import { message } from "../lib/api";
import { supabase } from "../lib/supabase";
import { CodeInput, codeOf, verify } from "./Account";

export function Login() {
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [forgotten, setForgotten] = useState(false);
  const [sent, setSent] = useState(false);

  async function reset(event: FormEvent) {
    event.preventDefault();
    setBusy(true);
    setError("");
    const { error } = await supabase!.auth.resetPasswordForEmail(email, { redirectTo: window.location.origin });
    if (error) setError(error.status === 429 ? "Attendez une minute avant de redemander un lien." : message(error));
    else setSent(true);
    setBusy(false);
  }

  async function submit(event: FormEvent) {
    event.preventDefault();
    setBusy(true);
    setError("");
    const { error } = await supabase!.auth.signInWithPassword({ email, password });
    if (error) setError(error.code === "invalid_credentials" ? "Email ou mot de passe incorrect." : message(error));
    setBusy(false);
  }

  if (forgotten) {
    return (
      <main className="auth-shell">
        <form className="auth-card" onSubmit={reset}>
          <h1>Mot de passe oublié</h1>
          {sent ? <p role="status">Si un compte existe pour {email}, un lien vient de partir. Il permet de choisir un nouveau mot de passe.</p> : <>
            <label htmlFor="reset-email">Email</label>
            <input id="reset-email" type="email" autoComplete="email" required value={email} onChange={(e) => setEmail(e.target.value)} />
            {error && <p className="error" role="alert">{error}</p>}
            <button disabled={busy}>Recevoir un lien</button>
          </>}
          <button type="button" className="link-button" onClick={() => { setForgotten(false); setSent(false); setError(""); }}>Retour à la connexion</button>
        </form>
      </main>
    );
  }
  return (
    <main className="auth-shell">
      <form className="auth-card" onSubmit={submit}>
        <span className="eyebrow">CONFLUENCE NEWAI GOVERNANCE</span>
        <h1>Connexion</h1>
        <label htmlFor="email">Email</label>
        <input id="email" type="email" autoComplete="email" required value={email} onChange={(e) => setEmail(e.target.value)} />
        <label htmlFor="password">Mot de passe</label>
        <input id="password" type="password" autoComplete="current-password" required value={password} onChange={(e) => setPassword(e.target.value)} />
        {error && <p className="error" role="alert">{error}</p>}
        <button disabled={busy}>{busy ? "Connexion…" : "Se connecter"}</button>
        <button type="button" className="link-button" onClick={() => { setForgotten(true); setError(""); }}>Mot de passe oublié ?</button>
        <a className="link-button" href="/legal">Mentions légales et données personnelles</a>
      </form>
    </main>
  );
}

/** The second step, for whoever activated it. */
export function SecondFactor({ factorId, onDone }: { factorId: string; onDone: () => void }) {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  return (
    <main className="auth-shell">
      <form className="auth-card" onSubmit={async (e) => {
        const code = codeOf(e);
        setBusy(true);
        setError("");
        try { await verify(factorId, code); onDone(); } catch (e) { setError(message(e)); }
        setBusy(false);
      }}>
        <h1>Vérification</h1>
        <p className="muted">Ouvrez votre application d'authentification et saisissez le code affiché pour CNG.</p>
        <label>Code à 6 chiffres<CodeInput /></label>
        {error && <p className="error" role="alert">{error}</p>}
        <button disabled={busy}>Continuer</button>
        <button type="button" className="link-button" onClick={() => supabase!.auth.signOut({ scope: "local" })}>Changer de compte</button>
      </form>
    </main>
  );
}

export function SetPassword({ onDone }: { onDone: () => void }) {
  const [password, setPassword] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  async function submit(event: FormEvent) {
    event.preventDefault();
    setBusy(true);
    setError("");
    const { error } = await supabase!.auth.updateUser({ password });
    setBusy(false);
    if (error) setError(message(error));
    else onDone();
  }

  return (
    <main className="auth-shell">
      <form className="auth-card" onSubmit={submit}>
        <h1>Choisissez votre mot de passe</h1>
        <p className="muted">Il vous servira pour vos prochaines connexions.</p>
        <label htmlFor="new-password">Mot de passe (12 caractères minimum)</label>
        <input id="new-password" type="password" autoComplete="new-password" minLength={12} required value={password} onChange={(e) => setPassword(e.target.value)} />
        {error && <p className="error" role="alert">{error}</p>}
        <button disabled={busy}>{busy ? "Enregistrement…" : "Enregistrer"}</button>
      </form>
    </main>
  );
}
