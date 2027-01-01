import { useState } from "react";
import { day, decimal, METHODS, money } from "../billing/types";
import { api, download, type EntityAccess } from "../lib/api";
import { Alert, Field, useAction, useLoad, useTarget } from "../lib/ui";
import { ProjectLink } from "../projects/ProjectLink";
import { Decide } from "../people/common";
import { today, type OrderRow, type Supplier } from "./types";

type Payment = { id: string; amount: number; paid_on: string; method: string; reference: string; credit_note: string | null; invoice: string | null };
type Row = {
  kind: "invoice" | "credit_note"; rest: number; payments: Payment[]; can_void: boolean;
  id: string; entity_id: string; supplier_id: string; supplier: string; number: string; invoice_date: string; due_date: string; total_ht: number; total: number; status: string;
  decision_comment: string; paid_on: string | null; purchase_order_id: string | null; order_number: string | null; is_overdue: boolean;
  order_invoiced_ht: number | null; order_received_ht: number | null; file_name: string | null; can_manage: boolean; can_decide: boolean; can_pay: boolean;
};
type Form = { entity_id: string; supplier_id: string; order_id: string; number: string; invoice_date: string; due_date: string; total_ht: string; total: string; kind: Row["kind"] };

const STATUSES: Record<string, [string, string]> = { received: ["À valider", "info"], approved: ["À payer", "info"], rejected: ["Refusée", "bad"], paid: ["Payée", "good"] };
const comma = (n: number) => String(n).replace(".", ",");
const pick = (i: Row): Form => ({ entity_id: i.entity_id, supplier_id: i.supplier_id, order_id: i.purchase_order_id ?? "", number: i.number, invoice_date: i.invoice_date, due_date: i.due_date, total_ht: comma(i.total_ht), total: comma(i.total), kind: i.kind });
const badge = (i: Row): [string, string] => i.status === "approved" && i.rest < i.total ? [i.kind === "invoice" ? "Payée en partie" : "Utilisé en partie", "info"]
  : i.kind === "invoice" ? STATUSES[i.status] : { received: ["À valider", "info"], approved: ["À utiliser", "info"], rejected: ["Refusé", "bad"], paid: ["Soldé", "good"] }[i.status] as [string, string];

export function SupplierInvoices({ base, entities, writable, projects, target }: { base: string; entities: EntityAccess[]; writable: EntityAccess[]; projects: boolean; target?: string | null }) {
  const { data, error, reload } = useLoad<{ items: Row[] }>(`${base}/supplier-invoices`);
  const [editing, setEditing] = useState<{ id?: string; form: Form } | null>(null);
  const [status, setStatus] = useState("");
  const [search, setSearch] = useState("");
  useTarget(target, data?.items, (i) => setSearch(i.number));
  const [shown, setShown] = useState<string | null>(null);
  const [linking, setLinking] = useState<string | null>(null);
  const { busy, error: actionError, run } = useAction();
  if (editing) return <Edit base={base} writable={writable} initial={editing} onClose={() => { setEditing(null); reload(); }} />;
  const rows = data?.items.filter((i) => (!status || i.status === status) && `${i.number} ${i.supplier}`.toLowerCase().includes(search.toLowerCase())) ?? [];
  const blank: Form = { entity_id: writable[0]?.id, supplier_id: "", order_id: "", number: "", invoice_date: "", due_date: "", total_ht: "", total: "", kind: "invoice" };
  return (
    <>
      <div className="title-row"><h1>Factures fournisseurs</h1>{writable.length > 0 && <div className="actions"><button className="primary" onClick={() => setEditing({ form: blank })}>Enregistrer une facture</button><button className="secondary" onClick={() => setEditing({ form: { ...blank, kind: "credit_note" } })}>Enregistrer un avoir</button></div>}</div>
      <Alert>{error || actionError}</Alert>
      <section className="panel">
        <div className="filters"><input type="search" aria-label="Rechercher une facture" placeholder="Rechercher…" value={search} onChange={(e) => setSearch(e.target.value)} /><select aria-label="État" value={status} onChange={(e) => setStatus(e.target.value)}><option value="">Tous les états</option>{Object.entries(STATUSES).map(([k, [label]]) => <option key={k} value={k}>{label}</option>)}</select></div>
        <div className="table-wrap"><table>
          <thead><tr><th>Facture</th><th>Fournisseur</th>{entities.length > 1 && <th>Société</th>}<th>Échéance</th><th className="num">Total TTC</th><th>État</th><th /></tr></thead>
          <tbody>
            {rows.map((i) => (
              <tr key={i.id}><td>{i.kind === "credit_note" && "Avoir "}{i.number}<div className="muted">{day(i.invoice_date)}{i.order_number && ` · ${i.order_number}`}</div></td><td>{i.supplier}</td>
                {entities.length > 1 && <td>{entities.find((e) => e.id === i.entity_id)?.name}</td>}
                <td>{i.kind === "invoice" ? day(i.due_date) : "—"}{i.is_overdue && <> <span className="status bad">En retard</span></>}</td><td className="num">{money(i.kind === "invoice" ? i.total : -i.total)}<div className="muted">{i.status === "approved" && i.rest < i.total ? `reste ${money(i.rest)}` : `${money(i.total_ht)} HT`}</div></td>
                <td><span className={`status ${badge(i)[1]}`}>{badge(i)[0]}</span>{i.paid_on && <div className="muted">le {day(i.paid_on)}</div>}{i.decision_comment && <div className="muted">{i.decision_comment}</div>}
                  {i.kind === "invoice" && i.status === "received" && i.order_received_ht !== null && i.order_invoiced_ht! > i.order_received_ht && <div className="warning">Facturé {money(i.order_invoiced_ht!)} HT, reçu {money(i.order_received_ht)} HT</div>}</td>
                <td><div className="row-actions">
                  {i.file_name && <button className="link-button" disabled={busy} aria-label={`Télécharger la facture ${i.number}`} onClick={() => run(() => download(`${base}/supplier-invoices/${i.id}/file`, i.file_name!))}>Télécharger</button>}
                  {i.can_manage && writable.length > 0 && <button className="link-button" aria-label={`Modifier la facture ${i.number}`} onClick={() => setEditing({ id: i.id, form: pick(i) })}>Modifier</button>}
                  {i.can_decide && <Decide path={`${base}/supplier-invoices/${i.id}`} subject={`facture ${i.number}`} onDone={reload} />}
                  {i.can_pay && <Pay path={`${base}/supplier-invoices/${i.id}`} invoice={i} onDone={reload} />}
                  {i.can_pay && i.kind === "credit_note" && <UseCredit path={`${base}/supplier-invoices/${i.id}`} credit={i} invoices={data!.items} onDone={reload} />}
                  {projects && <button className="link-button" aria-expanded={linking === i.id} aria-label={`Projet de la facture ${i.number}`} onClick={() => setLinking(linking === i.id ? null : i.id)}>Projet</button>}
                  {i.payments.length > 0 && <button className="link-button" aria-expanded={shown === i.id} aria-label={`Paiements de ${i.number}`} onClick={() => setShown(shown === i.id ? null : i.id)}>Paiements</button>}
                </div>
                {linking === i.id && <ProjectLink base={base} kind="supplier_invoice" id={i.id} name={i.number} />}
                {shown === i.id && <ul className="entries">{i.payments.map((p) => <li key={p.id}>{day(p.paid_on)} : {money(p.amount)}, {p.invoice ? `facture ${p.invoice}` : p.credit_note ? `avoir ${p.credit_note}` : METHODS[p.method].toLowerCase()}{p.reference && ` (${p.reference})`}
                  {i.can_void && <> <button className="link-button" disabled={busy} aria-label={`Annuler le paiement de ${money(p.amount)}`} onClick={() => run(async () => { await api(`${base}/supplier-payments/${p.id}`, undefined, "DELETE"); reload(); })}>Annuler</button></>}</li>)}</ul>}</td></tr>
            ))}
            {!rows.length && <tr><td colSpan={7}>{data ? "Aucune facture." : "Chargement…"}</td></tr>}
          </tbody>
        </table></div>
      </section>
    </>
  );
}

function Pay({ path, invoice, onDone }: { path: string; invoice: Row; onDone: () => void }) {
  const [open, setOpen] = useState(false);
  const { busy, error, run } = useAction();
  const { number, rest } = invoice, label = invoice.kind === "invoice" ? "Enregistrer un paiement" : "Remboursement reçu";
  if (!open) return <button className="link-button" aria-label={`${label} : ${number}`} onClick={() => setOpen(true)}>{label}</button>;
  return (
    <form className="fields" onSubmit={(e) => { e.preventDefault(); const f = Object.fromEntries(new FormData(e.currentTarget)); run(async () => { await api(`${path}/payment`, { ...f, amount: decimal(String(f.amount)) }); setOpen(false); onDone(); }); }}>
      <Alert>{error}</Alert>
      <Field label="Montant (€)"><input name="amount" required inputMode="decimal" defaultValue={comma(rest)} /></Field>
      <Field label="Date du paiement"><input type="date" name="paid_on" required max={today()} defaultValue={today()} /></Field>
      <Field label="Moyen"><select name="method">{Object.entries(METHODS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>
      <Field label="Référence"><input name="reference" maxLength={200} /></Field>
      <div className="row-actions"><button className="link-button" disabled={busy}>Confirmer</button><button type="button" className="link-button" onClick={() => setOpen(false)}>Annuler</button></div>
    </form>
  );
}

function UseCredit({ path, credit, invoices, onDone }: { path: string; credit: Row; invoices: Row[]; onDone: () => void }) {
  const { busy, error, run } = useAction();
  const choices = invoices.filter((i) => i.kind === "invoice" && i.status === "approved" && i.supplier_id === credit.supplier_id && i.entity_id === credit.entity_id);
  if (!choices.length) return null;
  return (
    <><Alert>{error}</Alert>
      <select disabled={busy} value="" aria-label={`Déduire l'avoir ${credit.number} d'une facture`} onChange={(e) => { const invoice_id = e.target.value; run(async () => { await api(`${path}/credit`, { invoice_id }); onDone(); }); }}>
        <option value="">Déduire d'une facture…</option>{choices.map((i) => <option key={i.id} value={i.id}>{i.number} (reste {money(i.rest)})</option>)}
      </select></>
  );
}

function Edit({ base, writable, initial, onClose }: { base: string; writable: EntityAccess[]; initial: { id?: string; form: Form }; onClose: () => void }) {
  const suppliers = useLoad<{ items: Supplier[] }>(`${base}/suppliers`);
  const orders = useLoad<{ items: OrderRow[] }>(`${base}/purchase-orders`);
  const [id, setId] = useState(initial.id);
  const [form, setForm] = useState(initial.form);
  const credit = form.kind === "credit_note";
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
      <h2>{credit ? (initial.id ? "Modifier l'avoir" : "Enregistrer un avoir reçu") : initial.id ? "Modifier la facture" : "Enregistrer une facture reçue"}</h2>
      {credit && <p className="muted">Écrivez les montants sans signe moins : CNG les déduira.</p>}
      <Alert>{error || suppliers.error || orders.error}</Alert>
      {readError && <div className="notice banner">{readError}</div>}
      {(reading || found) && <div className="notice banner" role="status">{reading ? "Lecture du fichier…" : found}</div>}
      <div className="fields">
        <Field label={credit ? "Fichier de l'avoir" : "Fichier de la facture"} wide><input type="file" accept=".pdf,.png,.jpg,.jpeg,.xml" onChange={(e) => { const chosen = e.target.files?.[0] ?? null; setFile(chosen); if (chosen && !id) read(chosen); }} /></Field>
        {writable.length > 1 && <Field label="Société"><select value={form.entity_id} onChange={(e) => set({ entity_id: e.target.value, order_id: "" })}>{writable.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}</select></Field>}
        <Field label="Fournisseur"><select required value={form.supplier_id} onChange={(e) => set({ supplier_id: e.target.value, order_id: "" })}><option value="">Sélectionner…</option>{suppliers.data?.items.filter((s) => s.is_active || s.id === form.supplier_id).map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></Field>
        <Field label="Commande"><select value={form.order_id} onChange={(e) => set({ order_id: e.target.value })}><option value="">Aucune</option>{choices.map((o) => <option key={o.id} value={o.id}>{o.number} ({money(o.total)} TTC)</option>)}</select></Field>
        <Field label={credit ? "N° de l'avoir" : "N° de la facture"}><input required maxLength={100} value={form.number} onChange={(e) => set({ number: e.target.value })} /></Field>
        <Field label={credit ? "Date de l'avoir" : "Date de la facture"}><input type="date" required max={today()} value={form.invoice_date} onChange={(e) => set({ invoice_date: e.target.value })} /></Field>
        {!credit && <Field label={supplier ? `Échéance (vide : ${supplier.payment_terms_days} jours)` : "Échéance"}><input type="date" min={form.invoice_date} value={form.due_date} onChange={(e) => set({ due_date: e.target.value })} /></Field>}
        <Field label="Total HT (€)"><input required inputMode="decimal" value={form.total_ht} onChange={(e) => set({ total_ht: e.target.value })} /></Field>
        <Field label="Total TTC (€)"><input required inputMode="decimal" value={form.total} onChange={(e) => set({ total: e.target.value })} /></Field>
      </div>
      <div className="actions"><button disabled={busy || reading}>Enregistrer</button><button type="button" className="secondary" onClick={onClose}>Annuler</button></div>
    </form>
  );
}
