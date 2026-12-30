import { useEffect, useState, type ReactNode } from "react";
import { api, message } from "./api";
import { statusLabel, type DocumentRow } from "../billing/types";

/** Loads a path of the API; nothing when the path is empty. */
export function useLoad<T>(path: string) {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState("");
  const [version, setVersion] = useState(0);
  useEffect(() => {
    if (!path) return;
    let current = true;
    setError("");
    api<T>(path).then((d) => current && setData(d), (e) => current && setError(message(e)));
    return () => { current = false; };
  }, [path, version]);
  return { data, error, reload: () => setVersion((v) => v + 1) };
}

/** Runs one action at a time and keeps its error. */
export function useAction() {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  async function run(action: () => Promise<unknown>) {
    if (busy) return;
    setBusy(true);
    setError("");
    try {
      await action();
    } catch (e) {
      setError(message(e));
    } finally {
      setBusy(false);
    }
  }
  return { busy, error, run };
}

export const Alert = ({ children }: { children: string }) =>
  children ? <div className="error banner" role="alert">{children}</div> : null;

export function Field({ label, children, wide }: { label: string; children: ReactNode; wide?: boolean }) {
  return <label className={wide ? "field wide" : "field"}><span>{label}</span>{children}</label>;
}

export function Badge({ doc }: { doc: Pick<DocumentRow, "kind" | "status" | "payment_status"> }) {
  const [label, tone] = statusLabel(doc);
  return <span className={`status ${tone}`}>{label}</span>;
}
