import type { Factor } from "@supabase/supabase-js";
import { useEffect, useState, type FormEvent } from "react";
import { api, type Me } from "../lib/api";
import { supabase } from "../lib/supabase";
import { Alert, Field, useAction } from "../lib/ui";

const check = <T,>({ data, error }: { data: T; error: { message: string; code?: string } | null }) => {
  if (error) throw new Error(error.code === "mfa_verification_failed" ? "Ce code n'est pas le bon. Attendez le suivant et réessayez." : error.code === "same_password" ? "Choisissez un mot de passe différent de l'actuel."
    : error.code === "weak_password" ? "Ce mot de passe est trop simple." : error.message);
  return data;
};
export const verify = async (factorId: string, code: string) => check(await supabase!.auth.mfa.challengeAndVerify({ factorId, code: code.replace(/\s/g, "") }));

export function CodeInput() {
  return <input name="code" inputMode="numeric" autoComplete="one-time-code" pattern="[0-9 ]{6,7}" required autoFocus />;
}
export const codeOf = (event: FormEvent<HTMLFormElement>) => { event.preventDefault(); return String(new FormData(event.currentTarget).get("code")); };

export function Account({ user, onChange }: { user: Me["user"]; onChange: () => void }) {
  return (
    <>
      <h1>Mon compte</h1>
      <p className="muted">{user.email}</p>
      <Profile user={user} onChange={onChange} />
      <TwoFactor onChange={onChange} />
      <Password />
    </>
  );
}

function Profile({ user, onChange }: { user: Me["user"]; onChange: () => void }) {
  const [name, setName] = useState(user.full_name ?? "");
  const [phone, setPhone] = useState(user.phone ?? "");
  const [saved, setSaved] = useState(false);
  const { busy, error, run } = useAction();
  return (
    <form className="panel" aria-label="Profil" onSubmit={(e) => { e.preventDefault(); setSaved(false); run(async () => { await api("/api/v1/me/profile", { full_name: name, phone }, "PUT"); setSaved(true); onChange(); }); }}>
      <h2>Profil</h2>
      <p className="muted">Votre nom est visible par les administrateurs de vos entreprises, dans la page Équipe.</p>
      <Alert>{error}</Alert>
      {saved && <div className="success banner" role="status">Profil enregistré.</div>}
      <div className="fields">
        <Field label="Prénom et nom"><input autoComplete="name" maxLength={120} value={name} onChange={(e) => setName(e.target.value)} /></Field>
        <Field label="Téléphone"><input type="tel" autoComplete="tel" maxLength={30} pattern="[0-9+\(\). \-]*" value={phone} onChange={(e) => setPhone(e.target.value)} /></Field>
      </div>
      <div className="actions"><button disabled={busy}>Enregistrer le profil</button></div>
    </form>
  );
}

function TwoFactor({ onChange }: { onChange: () => void }) {
  const [factors, setFactors] = useState<Factor[] | null>(null);
  const [setup, setSetup] = useState<{ id: string; qr: string; secret: string } | null>(null);
  const [removing, setRemoving] = useState(false);
  const [notice, setNotice] = useState("");
  const { busy, error, run } = useAction();
  const load = async () => setFactors(check(await supabase!.auth.mfa.listFactors())!.all);
  useEffect(() => { run(load); }, []);
  const active = factors?.filter((f) => f.status === "verified") ?? [];
  const start = () => run(async () => {
    setNotice("");
    // A setup that was not finished would block the new one.
    for (const f of factors!.filter((f) => f.status !== "verified")) check(await supabase!.auth.mfa.unenroll({ factorId: f.id }));
    const made = check(await supabase!.auth.mfa.enroll({ factorType: "totp", friendlyName: "Application d'authentification", issuer: "CNG" }))!;
    setSetup({ id: made.id, qr: made.totp.qr_code, secret: made.totp.secret });
  });
  return (
    <section className="panel" aria-label="Double authentification">
      <h2>Double authentification {factors && <span className={`status ${active.length ? "" : "neutral"}`}>{active.length ? "Active" : "Inactive"}</span>}</h2>
      <p>En plus du mot de passe, CNG demande un code affiché par une application de votre téléphone.</p>
      <Alert>{error}</Alert>
      {notice && <div className="success banner" role="status">{notice}</div>}
      {factors && !active.length && !setup && <div className="actions"><button className="primary" disabled={busy} onClick={start}>Activer</button></div>}
      {setup && <form onSubmit={(e) => { const code = codeOf(e); run(async () => { await verify(setup.id, code); setSetup(null); setNotice("Double authentification activée. Vos autres appareils devront se reconnecter."); await load(); onChange(); }); }}>
        <p>Scannez ce code avec une application d'authentification, par exemple Google Authenticator ou Microsoft Authenticator.</p>
        <img className="qr" src={setup.qr} alt="Code à scanner" width={180} height={180} />
        <p className="muted">Sans appareil photo, saisissez cette clé : <code>{setup.secret}</code></p>
        <Field label="Code à 6 chiffres"><CodeInput /></Field>
        <div className="actions"><button disabled={busy}>Confirmer</button><button type="button" className="secondary" onClick={() => setSetup(null)}>Annuler</button></div>
      </form>}
      {!!active.length && <>
        <p className="muted">Téléphone perdu : seule l'équipe CNG peut retirer cette protection, après avoir vérifié votre identité.</p>
        {!removing && <div className="actions"><button className="secondary" onClick={() => setRemoving(true)}>Désactiver</button></div>}
        {removing && <form onSubmit={(e) => { const code = codeOf(e); run(async () => {
          await verify(active[0].id, code);
          for (const f of active) check(await supabase!.auth.mfa.unenroll({ factorId: f.id }));
          check(await supabase!.auth.refreshSession());
          setRemoving(false); setNotice("Double authentification désactivée."); await load(); onChange();
        }); }}>
          <Field label="Code actuel, pour confirmer"><CodeInput /></Field>
          <div className="actions"><button disabled={busy}>Désactiver la protection</button><button type="button" className="secondary" onClick={() => setRemoving(false)}>Annuler</button></div>
        </form>}
      </>}
    </section>
  );
}

function Password() {
  const [notice, setNotice] = useState("");
  const { busy, error, run } = useAction();
  return (
    <form className="panel" onSubmit={(e) => { e.preventDefault(); const form = e.currentTarget, data = new FormData(form); run(async () => {
      setNotice("");
      const email = (await supabase!.auth.getUser()).data.user!.email!;
      // The current password is checked first: an open session left unattended is not enough.
      if (!(await passwordIsRight(email, String(data.get("current"))))) throw new Error("Le mot de passe actuel n'est pas le bon.");
      check({ data: null, error: (await supabase!.auth.updateUser({ password: String(data.get("next")) })).error });
      form.reset();
      setNotice("Mot de passe modifié.");
    }); }}>
      <h2>Mot de passe</h2>
      <Alert>{error}</Alert>
      {notice && <div className="success banner" role="status">{notice}</div>}
      <div className="fields">
        <Field label="Mot de passe actuel"><input type="password" name="current" autoComplete="current-password" required /></Field>
        <Field label="Nouveau mot de passe (12 caractères minimum)"><input type="password" name="next" autoComplete="new-password" minLength={12} required /></Field>
      </div>
      <div className="actions"><button disabled={busy}>Changer le mot de passe</button></div>
    </form>
  );
}

/** Tried without touching the current session. */
async function passwordIsRight(email: string, password: string) {
  const response = await fetch(`${import.meta.env.VITE_SUPABASE_URL}/auth/v1/token?grant_type=password`, {
    method: "POST", headers: { apikey: import.meta.env.VITE_SUPABASE_ANON_KEY as string, "Content-Type": "application/json" }, body: JSON.stringify({ email, password }),
  });
  if (response.ok) {
    // Closes the session that this check has just opened.
    const { access_token } = await response.json();
    await fetch(`${import.meta.env.VITE_SUPABASE_URL}/auth/v1/logout?scope=local`, { method: "POST", headers: { apikey: import.meta.env.VITE_SUPABASE_ANON_KEY as string, Authorization: `Bearer ${access_token}` } });
  } else if (response.status !== 400) throw new Error("La vérification n'a pas abouti. Réessayez dans un instant.");
  return response.ok;
}
