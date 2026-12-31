import { useEffect, useRef, useState, type FormEvent } from "react";
import { baseUrl, message } from "../lib/api";
import { Alert } from "../lib/ui";

type Found = { title: string; company: string; guest: string; expires_at: string; can_download: boolean; file_name: string; pages: number };

/** Guests and signers have no session: the secret of their link goes in the body of each request. */
export async function ask(action: string, body: object): Promise<Response> {
  const response = await fetch(`${baseUrl}/api/v1/${action}`, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })
    .catch(() => { throw new Error("Le serveur ne répond pas. Vérifiez votre connexion."); });
  if (response.ok) return response;
  const { detail } = await response.json().catch(() => ({ detail: null }));
  throw Object.assign(new Error(typeof detail === "string" ? detail : "Ce lien n'est pas valable."), { status: response.status });
}

export function Shared() {
  const [token] = useState(() => window.location.hash.slice(1));
  const [code, setCode] = useState<string | null>(null);
  const [asksCode, setAsksCode] = useState(false);
  const [found, setFound] = useState<Found | null>(null);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);

  async function open(secret: string | null) {
    setBusy(true);
    setError("");
    try {
      const data = await (await ask("shared/open", { token, code: secret })).json();
      setCode(secret);
      setFound(data);
    } catch (e) {
      const needed = (e as { status?: number }).status === 401;
      setAsksCode(needed);
      if (!needed || secret) setError(message(e));
    } finally {
      setBusy(false);
    }
  }
  const started = useRef(false);
  useEffect(() => { if (!started.current) { started.current = true; open(null); } }, []);

  if (!found) {
    return (
      <main className="auth-shell"><section className="auth-card">
        <h1>Document partagé</h1>
        <Alert>{error}</Alert>
        {asksCode ? <form onSubmit={(e: FormEvent<HTMLFormElement>) => { e.preventDefault(); open(String(new FormData(e.currentTarget).get("code"))); }}>
          <label htmlFor="code">Code que l'on vous a donné</label>
          <input id="code" name="code" required autoFocus autoComplete="one-time-code" inputMode="numeric" maxLength={20} />
          <button disabled={busy}>Ouvrir le document</button>
        </form> : busy && <p>Chargement…</p>}
      </section></main>
    );
  }
  const download = async () => {
    setBusy(true);
    setError("");
    try {
      const url = URL.createObjectURL(await (await ask("shared/download", { token, code })).blob());
      Object.assign(document.createElement("a"), { href: url, download: found.file_name }).click();
      setTimeout(() => URL.revokeObjectURL(url), 10_000);
    } catch (e) {
      setError(message(e));
    } finally {
      setBusy(false);
    }
  };
  return (
    <main className="portal shared">
      <div className="title-row"><h1>{found.title}</h1>{found.can_download && <button className="primary" disabled={busy} onClick={download}>Télécharger</button>}</div>
      <p className="muted">Partagé par {found.company} avec {found.guest}, jusqu'au {new Date(found.expires_at).toLocaleDateString("fr-FR")}. Ce lien est personnel.</p>
      <Alert>{error}</Alert>
      {!found.pages && <p>Ce type de fichier ne s'affiche pas à l'écran. Téléchargez-le pour le lire.</p>}
      {Array.from({ length: found.pages }, (_, i) => <Page key={i} action="shared/page" secret={{ token, code }} number={i + 1} count={found.pages} />)}
    </main>
  );
}

/** Loaded when it comes near the screen. */
export function Page({ action, secret, number, count }: { action: string; secret: object; number: number; count: number }) {
  const box = useRef<HTMLDivElement>(null);
  const [url, setUrl] = useState("");
  const [error, setError] = useState("");
  useEffect(() => {
    let made = "", over = false;
    const seen = new IntersectionObserver((entries) => {
      if (!entries.some((e) => e.isIntersecting)) return;
      seen.disconnect();
      ask(action, { ...secret, page: number }).then((r) => r.blob()).then((b) => { if (!over) setUrl(made = URL.createObjectURL(b)); }, (e) => setError(message(e)));
    }, { rootMargin: "600px" });
    seen.observe(box.current!);
    return () => { over = true; seen.disconnect(); if (made) URL.revokeObjectURL(made); };
  }, [number]);
  return <div className="page" ref={box}>{url ? <img src={url} alt={`Page ${number} sur ${count}`} /> : <Alert>{error}</Alert>}</div>;
}
