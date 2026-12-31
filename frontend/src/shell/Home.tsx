import { money } from "../billing/types";
import type { Board } from "../billing/Dashboard";
import type { Inbox } from "../company/Notifications";
import { Alert, useLoad } from "../lib/ui";
import { Icon } from "./Icon";
import { INBOX, type Section } from "./navigation";

// The pages people open most often, in this order. Only those they can open are shown.
const SHORTCUTS = ["invoices", "quotes", "opportunities", "orders", "projects", "approvals", "expenses", "leave", "time", "documents"];

export function Home({ company, billing, sections, inbox, onOpen }: { company: string; billing: string; sections: Section[]; inbox: Inbox | null; onOpen: (tab: string, id?: string | null) => void }) {
  const pages = sections.flatMap((s) => s.pages);
  const can = (id: string) => pages.some((p) => p.id === id);
  const { data, error } = useLoad<Board>(can("dashboard") ? `${billing}/dashboard` : "");
  const waiting = inbox?.items.filter((n) => !n.read && can(n.tab)).slice(0, 5) ?? [];
  const today = new Date().toLocaleDateString("fr-FR", { weekday: "long", day: "numeric", month: "long" });
  const shortcuts = SHORTCUTS.flatMap((id) => pages.filter((p) => p.id === id)).slice(0, 6);
  return (
    <>
      <p className="muted today">{today}</p>
      <h1>{company}</h1>
      <Alert>{error}</Alert>
      {data && <div className="metrics">
        <article className="metric"><span>Facturé en {data.year}</span><strong>{money(data.invoiced_ttc)}</strong><small>{money(data.invoiced_ht)} HT</small></article>
        <article className="metric"><span>Encaissé en {data.year}</span><strong>{money(data.collected)}</strong></article>
        <article className="metric"><span>Reste à encaisser</span><strong>{money(data.outstanding)}</strong></article>
        <article className={data.overdue_count ? "metric late" : "metric"}><span>En retard</span><strong>{money(data.overdue)}</strong><small>{data.overdue_count ? `${data.overdue_count} facture${data.overdue_count > 1 ? "s" : ""} à relancer` : "Aucune facture"}</small></article>
      </div>}
      <div className="home-grid">
        <section className="panel">
          <div className="panel-head"><h2>À regarder</h2>{!!inbox?.unread && <button className="link-button" onClick={() => onOpen(INBOX)}>Toutes les notifications</button>}</div>
          {waiting.length > 0 ? <ul className="todo">{waiting.map((n) => <li key={n.id}><button onClick={() => onOpen(n.tab, n.target_id)}><b>{n.title}</b><span>{n.detail}</span></button></li>)}</ul>
            : <p className="muted">{inbox ? "Rien ne vous attend." : "Chargement…"}</p>}
        </section>
        {shortcuts.length > 0 && <section className="panel">
          <h2>Accès rapides</h2>
          <div className="shortcuts">{shortcuts.map((p) => <button key={p.id} onClick={() => onOpen(p.id)}><Icon name={p.id === "documents" ? "work" : p.id} />{p.name}</button>)}</div>
        </section>}
      </div>
      {data && data.months.some((m) => m.invoiced || m.collected) && <Months data={data} onDetail={() => onOpen("dashboard")} />}
    </>
  );
}

const SERIES = [["invoiced", "Facturé TTC"], ["collected", "Encaissé"]] as const;

function Months({ data, onDetail }: { data: Board; onDetail: () => void }) {
  const highest = Math.max(...data.months.flatMap((m) => [m.invoiced, m.collected]), 1);
  const power = 10 ** Math.floor(Math.log10(highest));
  const top = [1, 2, 5, 10].map((n) => n * power).find((n) => n >= highest)!; // a round number above every column
  const month = (m: number, style: "long" | "narrow") => new Date(2000, m - 1).toLocaleDateString("fr-FR", { month: style });
  return (
    <section className="panel">
      <div className="panel-head"><h2>Facturé et encaissé en {data.year}</h2><button className="link-button" onClick={onDetail}>Voir les chiffres</button></div>
      <ul className="legend">{SERIES.map(([id, label]) => <li key={id}><i className={id} />{label}</li>)}</ul>
      <div className="months"><div className="scale" aria-hidden="true"><span>{top.toLocaleString("fr-FR")} €</span></div>{data.months.map((m) => (
        <div key={m.month} className="month" tabIndex={0} role="img" aria-label={`${month(m.month, "long")} : ${money(m.invoiced)} facturés, ${money(m.collected)} encaissés`}>
          <div className="columns">{SERIES.map(([id]) => <i key={id} className={id} style={{ height: `${Math.max(0, m[id]) / top * 100}%` }} />)}</div>
          <span>{month(m.month, "narrow")}</span>
          <div className="tip"><b>{month(m.month, "long")}</b>{SERIES.map(([id, label]) => <span key={id}><i className={id} />{label} <strong>{money(m[id])}</strong></span>)}</div>
        </div>))}</div>
    </section>
  );
}
