import { useEffect, useState } from "react";
import { api } from "../lib/api";
import { Alert, useAction } from "../lib/ui";

type Item = { id: number; tab: string; target_id: string | null; title: string; detail: string; created_at: string; read: boolean };
export type Inbox = { unread: number; email: boolean; items: Item[] };

/** Read again every minute while the page is visible. */
export function useInbox(base: string) {
  const [inbox, setInbox] = useState<Inbox | null>(null);
  const reload = () => api<Inbox>(`${base}/notifications`).then(setInbox).catch(() => {}); // the next try may work
  useEffect(() => {
    reload();
    const timer = setInterval(() => { if (!document.hidden) reload(); }, 60_000);
    return () => clearInterval(timer);
  }, [base]);
  return { inbox, reload };
}

export function Notifications({ base, inbox, onChange, onOpen }: { base: string; inbox: Inbox | null; onChange: () => Promise<void>; onOpen: (tab: string, target: string | null) => void }) {
  const { busy, error, run } = useAction();
  const read = (ids?: number[]) => api(`${base}/notifications/read`, { ids }).then(onChange);
  return (
    <>
      <div className="title-row"><h1>Notifications</h1>{!!inbox?.unread && <button className="secondary" disabled={busy} onClick={() => run(() => read())}>Tout marquer comme lu</button>}</div>
      <Alert>{error}</Alert>
      <section className="panel">
        <ul className="inbox">
          {inbox?.items.map((n) => <li key={n.id} className={n.read ? "" : "unread"}>
            <button className="link-button" onClick={() => { if (!n.read) read([n.id]).catch(() => {}); onOpen(n.tab, n.target_id); }}>{!n.read && <span className="sr-only">Non lue : </span>}{n.title}</button>
            <span>{n.detail}</span><time dateTime={n.created_at}>{new Date(n.created_at).toLocaleString("fr-FR", { dateStyle: "short", timeStyle: "short" })}</time>
          </li>)}
        </ul>
        {!inbox?.items.length && <p className="muted">{inbox ? "Aucune notification." : "Chargement…"}</p>}
        {inbox && <label className="check"><input type="checkbox" disabled={busy} checked={inbox.email} onChange={(e) => { const email = e.target.checked; run(async () => { await api(`${base}/notifications/settings`, { email }, "PUT"); await onChange(); }); }} /> Recevoir par e-mail celles que je n'ai pas lues</label>}
      </section>
    </>
  );
}
