import { useEffect, useRef, useState, type ReactNode } from "react";
import { api, message } from "./api";
import { statusLabel, type DocumentRow } from "../billing/types";

/** Loads a path of the API; nothing when the path is empty. With a body, asks for it that way, a moment after the last change. */
export function useLoad<T>(path: string, body?: unknown) {
  const sent = body ? JSON.stringify(body) : "";
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState("");
  const [version, setVersion] = useState(0);
  useEffect(() => {
    if (!path) return;
    let current = true;
    setError("");
    const load = () => api<T>(path, sent ? JSON.parse(sent) : undefined).then((d) => current && setData(d), (e) => current && setError(message(e)));
    const timer = setTimeout(load, sent ? 300 : 0);
    return () => { current = false; clearTimeout(timer); };
  }, [path, sent, version]);
  return { data, error, reload: () => setVersion((v) => v + 1) };
}

/** Shows, once its list has arrived, the item that a link or a search asked for. */
export function useTarget<T extends { id: string }>(target: string | null | undefined, items: T[] | undefined, show: (item: T) => void) {
  const done = useRef(false);
  useEffect(() => {
    const found = done.current || !target ? undefined : items?.find((i) => i.id === target);
    if (found) { done.current = true; show(found); }
  }); // eslint-disable-line react-hooks/exhaustive-deps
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
