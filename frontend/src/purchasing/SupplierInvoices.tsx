import { useState } from "react";
import { day, decimal, money } from "../billing/types";
import { api, download, type EntityAccess } from "../lib/api";
import { Alert, Field, useAction, useLoad, useTarget } from "../lib/ui";
import { Decide } from "../people/common";
import { today, type OrderRow, type Supplier } from "./types";

type Row = {
  id: string; entity_id: string; supplier_id: string; supplier: string; number: string; invoice_date: string; due_date: string; total_ht: number; total: number; status: string;
  decision_comment: string; paid_on: string | null; purchase_order_id: string | null; order_number: string | null; is_overdue: boolean;
  order_invoiced_ht: number | null; order_received_ht: number | null; file_name: string | null; can_manage: boolean; can_decide: boolean; can_pay: boolean;
};
type Form = { entity_id: string; supplier_id: string; order_id: string; number: string; invoice_date: string; due_date: string; total_ht: string; total: string };

const STATUSES: Record<string, [string, string]> = { received: ["À valider", "info"], approved: ["À payer", "info"], rejected: ["Refusée", "bad"], paid: ["Payée", "good"] };
const comma = (n: number) => String(n).replace(".", ",");
const pick = (i: Row): Form => ({ entity_id: i.entity_id, supplier_id: i.supplier_id, order_id: i.purchase_order_id ?? "", number: i.number, invoice_date: i.invoice_date, due_date: i.due_date, total_ht: comma(i.total_ht), total: comma(i.total) });

export function SupplierInvoices({ base, entities, writable, target }: { base: string; entities: EntityAccess[]; writable: EntityAccess[]; target?: string | null }) {
  const { data, error, reload } = useLoad<{ items: Row[] }>(`${base}/supplier-invoices`);
  const [editing, setEditing] = useState<{ id?: string; form: Form } | null>(null);
  const [status, setStatus] = useState("");
  const [search, setSearch] = useState("");
  useTarget(target, data?.items, (i) => setSearch(i.number));
  const { busy, error: actionError, run } = useAction();
  if (editing) return <Edit base={base} writable={writable} initial={editing} onClose={() => { setEditing(null); reload(); }} />;
  const rows = data?.items.filter((i) => (!status || i.status === status) && `${i.number} ${i.supplier}`.toLowerCase().includes(search.toLowerCase())) ?? [];
  const blank: Form = { entity_id: writable[0]?.id, supplier_id: "", order_id: "", number: "", invoice_date: "", due_date: "", total_ht: "", total: "" };
  return (
    <>
      <div className="title-row"><h1>Factures fournisseurs</h1>{writable.length > 0 && <button className="primary" onClick={() => setEditing({ form: blank })}>Enregistrer une facture</button>}</div>
      <Alert>{error || actionError}</Alert>
      <section className="panel">
        <div className="filters"><input type="search" aria-label="Rechercher une facture" placeholder="Rechercher…" value={search} onChange={(e) => setSearch(e.target.value)} /><select aria-label="État" value={status} onChange={(e) => setStatus(e.target.value)}><option value="">Tous les états</option>{Object.entries(STATUSES).map(([k, [label]]) => <option key={k} value={k}>{label}</option>)}</select></div>
        <div className="table-wrap"><table>
          <thead><tr><th>Facture</th><th>Fournisseur</th>{entities.length > 1 && <th>Société</th>}<th>Échéance</th><th className="num">Total TTC</th><th>État</th><th /></tr></thead>
          <tbody>
            {rows.map((i) => (
              <tr key={i.id}><td>{i.number}<div className="muted">{day(i.invoice_date)}{i.order_number && ` · ${i.order_number}`}</div></td><td>{i.supplier}</td>
                {entities.length > 1 && <td>{entities.find((e) => e.id === i.entity_id)?.name}</td>}
                <td>{day(i.due_date)}{i.is_overdue && <> <span className="status bad">En retard</span></>}</td><td className="num">{money(i.total)}<div className="muted">{money(i.total_ht)} HT</div></td>
                <td><span className={`status ${STATUSES[i.status][1]}`}>{STATUSES[i.status][0]}</span>{i.paid_on && <div className="muted">le {day(i.paid_on)}</div>}{i.decision_comment && <div className="muted">{i.decision_comment}</div>}
                  {i.status === "received" && i.order_received_ht !== null && i.order_invoiced_ht! > i.order_received_ht && <div className="warning">Facturé {money(i.order_invoiced_ht!)} HT, reçu {money(i.order_received_ht)} HT</div>}</td>
                <td><div className="row-actions">
                  {i.file_name && <button className="link-button" disabled={busy} aria-label={`Télécharger la facture ${i.number}`} onClick={() => run(() => download(`${base}/supplier-invoices/${i.id}/file`, i.file_name!))}>Télécharger</button>}
                  {i.can_manage && writable.length > 0 && <button className="link-button" aria-label={`Modifier la facture ${i.number}`} onClick={() => setEditing({ id: i.id, form: pick(i) })}>Modifier</button>}
                  {i.can_decide && <Decide path={`${base}/supplier-invoices/${i.id}`} subject={`facture ${i.number}`} onDone={reload} />}
                  {i.can_pay && <Pay path={`${base}/supplier-invoices/${i.id}`} number={i.number} onDone={reload} />}
                </div></td></tr>
            ))}
            {!rows.length && <tr><td colSpan={7}>{data ? "Aucune facture." : "Chargement…"}</td></tr>}
          </tbody>
        </table></div>
      </section>
    </>
  );
}

function Pay({ path, number, onDone }: { path: string; number: string; onDone: () => void }) {
  const [open, setOpen] = useState(false);
  const { busy, error, run } = useAction();
  if (!open) return <button className="link-button" aria-label={`Marquer payée : ${number}`} onClick={() => setOpen(true)}>Marquer payée</button>;
  return (
    <form className="row-actions" onSubmit={(e) => { e.preventDefault(); const paid_on = new FormData(e.currentTarget).get("paid_on"); run(async () => { await api(`${path}/payment`, { paid_on }); onDone(); }); }}>
      <Alert>{error}</Alert>
      <input type="date" name="paid_on" required max={today()} defaultValue={today()} aria-label={`Date du paiement de ${number}`} />
      <button className="link-button" disabled={busy}>Confirmer</button>
    </form>
  );
}

function Edit({ base, writable, initial, onClose }: { base: string; writable: EntityAccess[]; initial: { id?: string; form: Form }; onClose: () => void }) {
  const suppliers = useLoad<{ items: Supplier[] }>(`${base}/suppliers`);
  const orders = useLoad<{ items: OrderRow[] }>(`${base}/purchase-orders`);
  const [id, setId] = useState(initial.id);
  const [form, setForm] = useState(initial.form);
  const [file, setFile] = useState<File | null>(null);
  const { busy, error, run } = useAction();
  const set = (change: Partial<Form>) => setForm({ ...form, ...change });
  const supplier = suppliers.data?.items.find((s) => s.id === form.supplier_id);
  const choices = orders.data?.items.filter((o) => o.supplier_id === form.supplier_id && o.entity_id === form.entity_id && ["ordered", "partially_received", "received"].includes(o.status)) ?? [];
  const [found, setFound] = useState("");
  const { busy: reading, error: readError, run: runRead } = useAction();
  // Fills only what is still empty: a value typed by hand is never replaced.
  const read = (chosen: File) => runRead(async () => {
    setFound("");
    const f = new FormData();
    f.set("file", chosen);
    const { fields: r, supplier_id } = await api<{ supplier_id: string | null; fields: Record<string, { value: string; confidence: number }> }>(`${base}/supplier-invoices/read`, f);
    const amount = (key: string) => r[key]?.value.replace(".", ",") ?? "";
    setForm((now) => ({
      ...now, supplier_id: now.supplier_id || supplier_id || "", number: now.number || r.number?.value || "", invoice_date: now.invoice_date || r.invoice_date?.value || "",
      due_date: now.due_date || r.due_date?.value || "", total_ht: now.total_ht || amount("total_ht"), total: now.total || amount("total_ttc"),
    }));
    setFound(Object.keys(r).length ? "Champs remplis à partir du fichier. Vérifiez-les avant d'enregistrer." : "Aucune information de facture n'a été trouvée dans ce fichier.");
  });
  const save = () => run(async () => {
    const body = { ...form, order_id: form.order_id || null, due_date: form.due_date || null, total_ht: decimal(form.total_ht), total: decimal(form.total) };
    let saved = id;
    if (saved) await api(`${base}/supplier-invoices/${saved}`, body, "PUT");
    else { saved = (await api<{ id: string }>(`${base}/supplier-invoices`, body)).id; setId(saved); }
    if (file) { const f = new FormData(); f.set("file", file); await api(`${base}/supplier-invoices/${saved}/file`, f, "PUT"); }
    onClose();
  });
  return (
    <form className="panel" onSubmit={(e) => { e.preventDefault(); save(); }}>
      <h2>{initial.id ? "Modifier la facture" : "Enregistrer une facture reçue"}</h2>
      <Alert>{error || suppliers.error || orders.error}</Alert>
      {readError && <div className="notice banner">{readError}</div>}
      {(reading || found) && <div className="notice banner" role="status">{reading ? "Lecture du fichier…" : found}</div>}
      <div className="fields">
        <Field label="Fichier de la facture" wide><input type="file" accept=".pdf,.png,.jpg,.jpeg,.xml" onChange={(e) => { const chosen = e.target.files?.[0] ?? null; setFile(chosen); if (chosen && !id) read(chosen); }} /></Field>
        {writable.length > 1 && <Field label="Société"><select value={form.entity_id} onChange={(e) => set({ entity_id: e.target.value, order_id: "" })}>{writable.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}</select></Field>}
        <Field label="Fournisseur"><select required value={form.supplier_id} onChange={(e) => set({ supplier_id: e.target.value, order_id: "" })}><option value="">Sélectionner…</option>{suppliers.data?.items.filter((s) => s.is_active || s.id === form.supplier_id).map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></Field>
        <Field label="Commande"><select value={form.order_id} onChange={(e) => set({ order_id: e.target.value })}><option value="">Aucune</option>{choices.map((o) => <option key={o.id} value={o.id}>{o.number} ({money(o.total)} TTC)</option>)}</select></Field>
        <Field label="N° de la facture"><input required maxLength={100} value={form.number} onChange={(e) => set({ number: e.target.value })} /></Field>
        <Field label="Date de la facture"><input type="date" required max={today()} value={form.invoice_date} onChange={(e) => set({ invoice_date: e.target.value })} /></Field>
        <Field label={supplier ? `Échéance (vide : ${supplier.payment_terms_days} jours)` : "Échéance"}><input type="date" min={form.invoice_date} value={form.due_date} onChange={(e) => set({ due_date: e.target.value })} /></Field>
        <Field label="Total HT (€)"><input required inputMode="decimal" value={form.total_ht} onChange={(e) => set({ total_ht: e.target.value })} /></Field>
        <Field label="Total TTC (€)"><input required inputMode="decimal" value={form.total} onChange={(e) => set({ total: e.target.value })} /></Field>
      </div>
      <div className="actions"><button disabled={busy || reading}>Enregistrer</button><button type="button" className="secondary" onClick={onClose}>Annuler</button></div>
    </form>
  );
}
