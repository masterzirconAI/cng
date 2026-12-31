import { useEffect, useRef, useState, type FormEvent } from "react";
import { message } from "../lib/api";
import { Alert, Field } from "../lib/ui";
import { ask, Page } from "./Shared";

type Found = { status: "ready" | "signed" | "completed"; title: string; company: string; name: string; email: string; message: string; requested_by: string; expires_at: string; signed_at: string | null; file_name: string; pages: number; consent: string };

/** The page of a signer, reached from the personal link they received. */
export function Sign() {
  const [token] = useState(() => window.location.hash.slice(1));
  const [found, setFound] = useState<Found | null>(null);
  const [closed, setClosed] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const [step, setStep] = useState<"read" | "code" | "decline" | "declined">("read");
  const [name, setName] = useState("");

  const load = async () => { const data: Found = await (await ask("signing/open", { token })).json(); setFound(data); setName((n) => n || data.name); };
  const run = async (action: () => Promise<unknown>) => {
    setBusy(true);
    setError("");
    try { await action(); } catch (e) { setError(message(e)); } finally { setBusy(false); }
  };
  const started = useRef(false);
  useEffect(() => { if (!started.current) { started.current = true; load().catch((e) => setClosed(message(e))); } }, []);

  if (!found || step === "declined") {
    return <main className="auth-shell"><section className="auth-card"><h1>Signature électronique</h1>
      {step === "declined" ? <p role="status">Votre refus est enregistré. La personne qui vous a écrit est prévenue.</p> : closed ? <Alert>{closed}</Alert> : <p>Chargement…</p>}</section></main>;
  }
  const download = () => run(async () => {
    const url = URL.createObjectURL(await (await ask("signing/download", { token })).blob());
    Object.assign(document.createElement("a"), { href: url, download: found.file_name }).click();
    setTimeout(() => URL.revokeObjectURL(url), 10_000);
  });
  const sendCode = () => run(async () => { await ask("signing/code", { token }); setStep("code"); });
  const sign = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    const form = new FormData(event.currentTarget);
    run(async () => { await ask("signing/sign", { token, code: form.get("code"), name, consent: form.has("consent") }); setStep("read"); await load(); });
  };
  const decline = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    const reason = new FormData(event.currentTarget).get("reason");
    run(async () => { await ask("signing/decline", { token, reason }); setStep("declined"); });
  };
  return (
    <main className="portal shared">
      <div className="title-row"><h1>{found.title}</h1><button className="secondary" disabled={busy} onClick={download}>Télécharger</button></div>
      {found.status === "ready"
        ? <p className="muted">{found.company} demande la signature de {found.name} ({found.email}), avant le {new Date(found.expires_at).toLocaleDateString("fr-FR")}. Demande envoyée par {found.requested_by}.</p>
        : <p className="notice banner" role="status">{found.status === "completed" ? "Tout le monde a signé. Téléchargez votre exemplaire, avec son dossier de preuve." : "Votre signature est enregistrée. Vous recevrez le document signé quand tout le monde aura signé."}</p>}
      {found.message && <p>« {found.message} »</p>}
      {Array.from({ length: found.pages }, (_, i) => <Page key={`${found.status} ${i}`} action="signing/page" secret={{ token }} number={i + 1} count={found.pages} />)}
      {found.status === "ready" && <section className="panel" aria-label="Signer">
        <h2>{step === "decline" ? "Refuser de signer" : "Signer ce document"}</h2>
        <Alert>{error}</Alert>
        {step === "read" && <><p>Un code à six chiffres sera envoyé à {found.email}. Il confirme que c'est bien vous.</p>
          <div className="actions"><button disabled={busy} onClick={sendCode}>{busy ? "Envoi…" : "Recevoir mon code"}</button><button className="secondary" disabled={busy} onClick={() => setStep("decline")}>Refuser de signer</button></div></>}
        {step === "code" && <form onSubmit={sign}>
          <div className="fields">
            <Field label="Code reçu par e-mail"><input name="code" required autoFocus autoComplete="one-time-code" inputMode="numeric" pattern="[0-9]{6}" maxLength={6} title="Six chiffres" /></Field>
            <Field label="Votre nom complet"><input required minLength={2} maxLength={120} autoComplete="name" value={name} onChange={(e) => setName(e.target.value)} /></Field>
          </div>
          <label className="check"><input type="checkbox" name="consent" required /> {found.consent}</label>
          <div className="actions"><button disabled={busy}>Signer</button><button type="button" className="secondary" disabled={busy} onClick={sendCode}>Renvoyer un code</button><button type="button" className="secondary" disabled={busy} onClick={() => setStep("read")}>Retour</button></div>
        </form>}
        {step === "decline" && <form onSubmit={decline}>
          <Field label="Motif, transmis à la personne qui demande la signature"><textarea name="reason" rows={3} required maxLength={2000} /></Field>
          <div className="actions"><button disabled={busy}>Confirmer le refus</button><button type="button" className="secondary" disabled={busy} onClick={() => setStep("read")}>Retour</button></div>
        </form>}
      </section>}
      {found.status !== "ready" && <Alert>{error}</Alert>}
    </main>
  );
}
