import { useState, type FormEvent } from "react";
import { day, decimal, MAIL_STATES, moment, money, percent, VAT_RATES } from "../billing/types";
import { api, download, type EntityAccess } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { ProjectLink } from "../projects/ProjectLink";
import { Decide } from "../people/common";
import { ORDER_STATUSES, quantity, today, type Order, type OrderLine, type OrderRow, type OrderStatus, type Stock, type Supplier } from "./types";

type Props = { base: string; entities: EntityAccess[]; writable: EntityAccess[]; stock: boolean; projects: boolean; target?: string | null };
export const OrderBadge = ({ status }: { status: OrderStatus }) => <span className={`status ${ORDER_STATUSES[status][1]}`}>{ORDER_STATUSES[status][0]}</span>;
const NO_STOCK: Stock = { warehouses: [], products: [] };

export function Orders(props: Props) {
  const [view, setView] = useState<{ id?: string; order?: Order; edit?: boolean }>(props.target ? { id: props.target } : {});
  if (view.edit) return <Editor {...props} order={view.order} onSaved={(id) => setView({ id })} onCancel={() => setView({ id: view.order?.id })} />;
  if (view.id) return <Details {...props} id={view.id} onEdit={(order) => setView({ order, edit: true })} onClose={() => setView({})} />;
  return <List {...props} onOpen={(id) => setView({ id })} onNew={() => setView({ edit: true })} />;
}

function List({ base, entities, writable, onOpen, onNew }: Props & { onOpen: (id: string) => void; onNew: () => void }) {
  const { data, error } = useLoad<{ items: OrderRow[] }>(`${base}/purchase-orders`);
  const [search, setSearch] = useState("");
  const [status, setStatus] = useState("");
  const rows = data?.items.filter((o) => (!status || o.status === status) && `${o.number} ${o.supplier}`.toLowerCase().includes(search.toLowerCase())) ?? [];
  return (
    <>
      <div className="title-row"><h1>Commandes</h1>{writable.length > 0 && <button className="primary" onClick={onNew}>Nouvelle commande</button>}</div>
      <Alert>{error}</Alert>
      <section className="panel">
        <div className="filters">
          <input type="search" aria-label="Rechercher une commande" placeholder="Rechercher…" value={search} onChange={(e) => setSearch(e.target.value)} />
          <select aria-label="État" value={status} onChange={(e) => setStatus(e.target.value)}><option value="">Tous les états</option>{Object.entries(ORDER_STATUSES).map(([k, [label]]) => <option key={k} value={k}>{label}</option>)}</select>
        </div>
        <div className="table-wrap"><table>
          <thead><tr><th>Numéro</th><th>Fournisseur</th>{entities.length > 1 && <th>Société</th>}<th>Date</th><th>Livraison prévue</th><th className="num">Total HT</th><th>État</th></tr></thead>
          <tbody>
            {rows.map((o) => <tr key={o.id}><td><button className="link-button" onClick={() => onOpen(o.id)}>{o.number}</button></td><td>{o.supplier}</td>
              {entities.length > 1 && <td>{entities.find((e) => e.id === o.entity_id)?.name}</td>}<td>{day(o.order_date)}</td><td>{day(o.expected_date)}</td>
              <td className="num">{money(o.total_ht)}</td><td><OrderBadge status={o.status} /></td></tr>)}
            {!rows.length && <tr><td colSpan={7}>{data ? "Aucune commande." : "Chargement…"}</td></tr>}
          </tbody>
        </table></div>
      </section>
    </>
  );
}

let nextKey = 0;
const row = (line?: Partial<OrderLine>) => ({ product_id: null, description: "", quantity: 1, unit: "unité", unit_price: "", vat_rate: 20, ...line, key: nextKey++ }) as OrderLine & { key: number };

function Editor({ base, writable, stock, order, onSaved, onCancel }: Props & { order?: Order; onSaved: (id: string) => void; onCancel: () => void }) {
  const suppliers = useLoad<{ items: Supplier[] }>(`${base}/suppliers`);
  const items = useLoad<Stock>(stock ? `${base}/stock` : "").data ?? NO_STOCK;
  const [form, setForm] = useState({
    entity_id: order?.entity_id ?? writable[0].id, supplier_id: order?.supplier_id ?? "", order_date: order?.order_date ?? today(), expected_date: order?.expected_date ?? "", notes: order?.notes ?? "",
  });
  const [rows, setRows] = useState(() => order?.lines.map(({ product_id, description, quantity, unit, unit_price, vat_rate }) => row({ product_id, description, quantity, unit, unit_price, vat_rate })) ?? [row()]);
  const { busy, error, run } = useAction();
  const set = (change: Partial<typeof form>) => setForm({ ...form, ...change });
  const update = (key: number, change: Partial<OrderLine>) => setRows(rows.map((r) => (r.key === key ? { ...r, ...change } : r)));
  const total = rows.reduce((sum, r) => sum + (Math.round(Number(decimal(r.quantity)) * Number(decimal(r.unit_price)) * 100) / 100 || 0), 0);
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      const body = { ...form, expected_date: form.expected_date || null, lines: rows.map(({ key: _, ...r }) => ({ ...r, quantity: decimal(r.quantity), unit_price: decimal(r.unit_price) })) };
      if (order) await api(`${base}/purchase-orders/${order.id}`, body, "PUT");
      onSaved(order?.id ?? (await api<{ id: string }>(`${base}/purchase-orders`, body)).id);
    });
  };
  return (
    <form onSubmit={submit}>
      <h1>{order ? `Commande ${order.number}` : "Nouvelle commande"}</h1>
      <Alert>{error || suppliers.error}</Alert>
      <section className="panel"><div className="fields">
        {writable.length > 1 && <Field label="Société"><select value={form.entity_id} onChange={(e) => set({ entity_id: e.target.value })}>{writable.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}</select></Field>}
        <Field label="Fournisseur"><select required value={form.supplier_id} onChange={(e) => set({ supplier_id: e.target.value })}><option value="">Sélectionner…</option>{suppliers.data?.items.filter((s) => s.is_active || s.id === form.supplier_id).map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></Field>
        <Field label="Date de commande"><input type="date" required value={form.order_date} onChange={(e) => set({ order_date: e.target.value })} /></Field>
        <Field label="Livraison prévue"><input type="date" min={form.order_date} value={form.expected_date} onChange={(e) => set({ expected_date: e.target.value })} /></Field>
        <Field label="Note" wide><textarea rows={2} value={form.notes} onChange={(e) => set({ notes: e.target.value })} /></Field>
      </div></section>
      <section className="panel">
        <h2>Lignes</h2>
        {rows.map((r, i) => (
          <fieldset className="line order-line" key={r.key} aria-label={`Ligne ${i + 1}`}>
            <Field label={r.product_id ? "Désignation (article en stock)" : "Désignation"} wide><input required value={r.description} onChange={(e) => update(r.key, { description: e.target.value })} /></Field>
            <Field label="Quantité"><input required inputMode="decimal" value={r.quantity} onChange={(e) => update(r.key, { quantity: e.target.value })} /></Field>
            <Field label="Unité"><input required value={r.unit} onChange={(e) => update(r.key, { unit: e.target.value })} /></Field>
            <Field label="Prix HT (€)"><input required inputMode="decimal" value={r.unit_price} onChange={(e) => update(r.key, { unit_price: e.target.value })} /></Field>
            <Field label="TVA"><select value={r.vat_rate} onChange={(e) => update(r.key, { vat_rate: Number(e.target.value) })}>{VAT_RATES.map((v) => <option key={v} value={v}>{percent(v)}</option>)}</select></Field>
            <button type="button" className="link-button" aria-label={`Supprimer la ligne ${i + 1}`} onClick={() => setRows(rows.filter((x) => x.key !== r.key))}>Supprimer</button>
          </fieldset>
        ))}
        <div className="filters">
          <button type="button" className="secondary" onClick={() => setRows([...rows, row()])}>Ajouter une ligne</button>
          {items.products.length > 0 && <select aria-label="Ajouter un article" value="" onChange={(e) => {
            const p = items.products.find((x) => x.id === e.target.value);
            if (p) setRows([...rows.filter((r) => r.description || r.unit_price), row({ product_id: p.id, description: p.name, unit: p.unit })]);
          }}><option value="">Ajouter un article en stock…</option>{items.products.filter((p) => p.is_active).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select>}
        </div>
        <p className="total"><b>{money(total)} HT</b></p>
        <div className="actions"><button disabled={busy}>Enregistrer le brouillon</button><button type="button" className="secondary" onClick={onCancel}>Annuler</button></div>
      </section>
    </form>
  );
}

function Details({ base, entities, stock, projects, id, onEdit, onClose }: Props & { id: string; onEdit: (order: Order) => void; onClose: () => void }) {
  const path = `${base}/purchase-orders/${id}`;
  const { data: o, error, reload } = useLoad<Order>(path);
  const [receiving, setReceiving] = useState(false);
  const [mailing, setMailing] = useState(false);
  const { busy, error: actionError, run } = useAction();
  if (!o) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  const sendable = ["approved", "ordered", "partially_received", "received"].includes(o.status);
  const act = (action: string, label: string, className = "secondary") => <button className={className} disabled={busy} onClick={() => run(async () => { await api(`${path}/action`, { action }); reload(); })}>{label}</button>;
  return (
    <>
      <button className="link-button back" onClick={onClose}>← Retour à la liste</button>
      <div className="title-row">
        <h1>{o.number}<OrderBadge status={o.status} /></h1>
        <div className="actions">
          {o.can_receive && !receiving && <button className="primary" onClick={() => setReceiving(true)}>Recevoir la livraison</button>}
          {sendable && <button className="secondary" disabled={busy} onClick={() => run(() => download(`${path}/pdf`, `${o.number}.pdf`))}>Télécharger le PDF</button>}
          {o.can_manage && <>
            {sendable && !mailing && <button className={o.status === "approved" ? "primary" : "secondary"} onClick={() => setMailing(true)}>Envoyer au fournisseur</button>}
            {o.status === "draft" && act("submit", "Envoyer pour validation", "primary")}
            {o.status === "approved" && act("order", "Marquer comme commandée")}
            {["draft", "rejected"].includes(o.status) && <button className="secondary" onClick={() => onEdit(o)}>Modifier</button>}
            {o.status === "partially_received" && act("close", "Clore sans attendre le reste")}
            {["draft", "submitted", "approved", "rejected", "ordered"].includes(o.status) && act("cancel", "Annuler la commande")}
          </>}
        </div>
      </div>
      <Alert>{error || actionError}</Alert>
      {projects && <ProjectLink base={base} kind="purchase_order" id={o.id} name={o.number} />}
      {o.can_decide && <section className="panel"><h2>Votre décision</h2><Decide path={path} subject={o.number} onDone={reload} /></section>}
      {mailing && <Send path={path} order={o} onDone={() => { setMailing(false); reload(); }} onCancel={() => setMailing(false)} />}
      {receiving && <Receive base={base} order={o} stock={stock} onDone={() => { setReceiving(false); reload(); }} onCancel={() => setReceiving(false)} />}
      <section className="panel">
        <dl className="facts">
          <div><dt>Fournisseur</dt><dd>{o.supplier}</dd></div>
          {entities.length > 1 && <div><dt>Société</dt><dd>{entities.find((e) => e.id === o.entity_id)?.name}</dd></div>}
          <div><dt>Date</dt><dd>{day(o.order_date)}</dd></div><div><dt>Livraison prévue</dt><dd>{day(o.expected_date)}</dd></div>
          <div><dt>Demandée par</dt><dd>{o.created_by ?? "—"}</dd></div>{o.decided_by && <div><dt>{o.status === "rejected" ? "Refusée par" : "Validée par"}</dt><dd>{o.decided_by}</dd></div>}
        </dl>
        {o.decision_comment && <p className="text">Motif : {o.decision_comment}</p>}
        <div className="table-wrap"><table>
          <thead><tr><th>Désignation</th><th className="num">Commandé</th><th className="num">Reçu</th><th className="num">Prix HT</th><th className="num">TVA</th><th className="num">Total HT</th></tr></thead>
          <tbody>{o.lines.map((l) => <tr key={l.id}><td className="text">{l.description}</td><td className="num">{quantity(l.quantity, l.unit)}</td><td className="num">{quantity(l.received_quantity)}</td><td className="num">{money(Number(l.unit_price))}</td><td className="num">{percent(l.vat_rate)}</td><td className="num">{money(l.quantity * Number(l.unit_price))}</td></tr>)}</tbody>
        </table></div>
        <p className="total">{money(o.total_ht)} HT · TVA {money(o.total - o.total_ht)} · <b>{money(o.total)} TTC</b></p>
        {o.notes && <p className="text">{o.notes}</p>}
      </section>
      {o.mails.length > 0 && <section className="panel"><h2>E-mails au fournisseur</h2><div className="table-wrap"><table>
        <thead><tr><th>Date</th><th>Destinataire</th><th>Statut</th></tr></thead>
        <tbody>{o.mails.map((m) => <tr key={m.id}><td>{moment(m.sent_at ?? m.created_at)}</td><td className="text">{m.recipient}</td><td><span className={`status ${MAIL_STATES[m.status][1]}`}>{MAIL_STATES[m.status][0]}</span></td></tr>)}</tbody>
      </table></div></section>}
      {o.receipts.length > 0 && <section className="panel"><h2>Réceptions</h2><div className="table-wrap"><table>
        <thead><tr><th>Date</th><th>Bon de livraison</th><th>Entrepôt</th><th>Reçu</th><th>Par</th></tr></thead>
        <tbody>{o.receipts.map((r) => <tr key={r.id}><td>{day(r.received_on)}</td><td>{r.reference || "—"}</td><td>{r.warehouse ?? "—"}</td><td>{r.lines.map((l) => `${l.description} : ${quantity(l.quantity, l.unit)}`).join(", ")}</td><td>{r.created_by ?? "—"}</td></tr>)}</tbody>
      </table></div></section>}
      {o.invoices.length > 0 && <section className="panel"><h2>Factures reçues</h2><ul className="entries">{o.invoices.map((i) => <li key={i.id}>{i.kind === "credit_note" && "Avoir "}{i.number} : {money(i.total)} TTC{i.status === "rejected" && " (refusée)"}</li>)}</ul></section>}
    </>
  );
}

function Send({ path, order, onDone, onCancel }: { path: string; order: Order; onDone: () => void; onCancel: () => void }) {
  const company = order.company ?? "";
  const [form, setForm] = useState({
    recipient: order.supplier_email, subject: `Bon de commande ${order.number}${company && ` - ${company}`}`,
    body: `Bonjour,\n\nVeuillez trouver ci-joint notre bon de commande ${order.number}, d'un montant de ${money(order.total)} TTC.${order.expected_date ? `\nLivraison souhaitée le ${day(order.expected_date)}.` : ""}\n\nMerci de nous confirmer sa bonne réception.\n\nCordialement,\n${company}`.trim(),
  });
  const { busy, error, run } = useAction();
  return (
    <form className="panel" onSubmit={(e) => { e.preventDefault(); run(async () => { await api(`${path}/mails`, form); onDone(); }); }}>
      <h2>Envoyer au fournisseur</h2>
      <Alert>{error}</Alert>
      <div className="fields">
        <Field label="Destinataire"><input type="email" required value={form.recipient} onChange={(e) => setForm({ ...form, recipient: e.target.value })} /></Field>
        <Field label="Objet"><input required maxLength={200} value={form.subject} onChange={(e) => setForm({ ...form, subject: e.target.value })} /></Field>
        <Field label="Message" wide><textarea required rows={9} maxLength={5000} value={form.body} onChange={(e) => setForm({ ...form, body: e.target.value })} /></Field>
      </div>
      <p className="muted">Le PDF {order.number} sera joint.{order.status === "approved" && " La commande passera à l'état « Commandée »."}</p>
      <div className="actions"><button disabled={busy}>Envoyer</button><button type="button" className="secondary" onClick={onCancel}>Annuler</button></div>
    </form>
  );
}

function Receive({ base, order, stock, onDone, onCancel }: { base: string; order: Order; stock: boolean; onDone: () => void; onCancel: () => void }) {
  const lines = order.lines.filter((l) => l.received_quantity < l.quantity);
  const needsWarehouse = lines.some((l) => l.product_id);
  const { warehouses } = useLoad<Stock>(needsWarehouse && stock ? `${base}/stock` : "").data ?? NO_STOCK;
  const [received, setReceived] = useState<Record<string, string>>(() => Object.fromEntries(lines.map((l) => [l.id, String(l.quantity - l.received_quantity).replace(".", ",")])));
  const { busy, error, run } = useAction();
  const submit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    const f = new FormData(event.currentTarget);
    run(async () => {
      await api(`${base}/purchase-orders/${order.id}/receipts`, {
        received_on: f.get("date"), reference: f.get("reference"), warehouse_id: f.get("warehouse") || null,
        lines: lines.map((l) => ({ line_id: l.id, quantity: decimal(received[l.id]) })).filter((l) => l.quantity && Number(l.quantity) !== 0),
      });
      onDone();
    });
  };
  return (
    <form className="panel" onSubmit={submit}>
      <h2>Recevoir la livraison</h2>
      <Alert>{error}</Alert>
      <div className="fields">
        <Field label="Date de réception"><input type="date" name="date" required max={today()} defaultValue={today()} /></Field>
        <Field label="N° du bon de livraison"><input name="reference" maxLength={100} /></Field>
        {needsWarehouse && <Field label="Entrepôt"><select name="warehouse" required>{warehouses.filter((w) => w.is_active && w.entity_id === order.entity_id).map((w) => <option key={w.id} value={w.id}>{w.name}</option>)}</select></Field>}
        {lines.map((l) => <Field key={l.id} label={`${l.description} (reste ${quantity(l.quantity - l.received_quantity, l.unit)})`}><input inputMode="decimal" value={received[l.id]} onChange={(e) => setReceived({ ...received, [l.id]: e.target.value })} /></Field>)}
      </div>
      <div className="actions"><button disabled={busy}>Enregistrer la réception</button><button type="button" className="secondary" onClick={onCancel}>Annuler</button></div>
    </form>
  );
}
