import { useState, type FormEvent } from "react";
import { api, type EntityAccess } from "../lib/api";
import { decimal, KINDS, money, NO_VAT, percent, VAT_RATES, type Customer, type Document, type ItemKind, type Kind, type Line, type Product, type Profile } from "./types";
import { Alert, Field, useAction, useLoad } from "../lib/ui";

type Row = Line & { key: number };
let nextKey = 0;
const row = (line?: Partial<Line>): Row => ({
  description: "", item_kind: "service", quantity: 1, unit: "unité", unit_price: "", discount_percent: 0, vat_rate: 20, product_id: null, ...line, key: nextKey++,
});

/** Preview only: the database computes the real totals when the draft is saved. */
function preview(rows: Row[], exempt: boolean) {
  const bases = new Map<number, number>();
  for (const r of rows) {
    const total = Math.round(Number(decimal(r.quantity)) * Number(decimal(r.unit_price)) * (100 - Number(decimal(r.discount_percent)))) / 100;
    bases.set(r.vat_rate, (bases.get(r.vat_rate) ?? 0) + (total || 0));
  }
  let ht = 0, vat = 0;
  bases.forEach((base, rate) => { ht += base; vat += exempt ? 0 : Math.round(base * rate) / 100; });
  return { ht, vat };
}

export function Editor({ base, kind, document, entities, onSaved, onCancel }: {
  base: string; kind: Kind; document?: Document; entities: EntityAccess[]; onSaved: (id: string) => void; onCancel: () => void;
}) {
  const customers = useLoad<{ items: Customer[] }>(`${base}/customers`);
  const products = useLoad<{ items: Product[] }>(`${base}/products`);
  const [entity, setEntity] = useState(entities[0].id);
  const profile = useLoad<Profile | null>(`${base}/profile?entity_id=${entity}`);
  const [form, setForm] = useState({
    customer_id: document?.customer_id ?? "", service_date: document?.service_date ?? "", purchase_order: document?.purchase_order ?? "",
    vat_category: document?.vat_category ?? "E", vat_note: document?.vat_note ?? "", notes: document?.notes ?? "",
  });
  const [rows, setRows] = useState<Row[]>(() => document?.lines.length
    ? document.lines.map(({ description, item_kind, quantity, unit, unit_price, discount_percent, vat_rate, product_id }) => row({ description, item_kind, quantity, unit, unit_price, discount_percent, vat_rate, product_id }))
    : [row()]);
  const { busy, error, run } = useAction();
  const set = (change: Partial<typeof form>) => setForm({ ...form, ...change });
  const update = (key: number, change: Partial<Line>) => setRows(rows.map((r) => (r.key === key ? { ...r, ...change } : r)));
  // A credit note keeps the VAT of its invoice.
  const exempt = kind !== "credit_note" && !!profile.data?.vat_exempt;
  const total = preview(rows, exempt);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      const body = {
        ...form, service_date: form.service_date || null,
        lines: rows.map(({ key: _, ...r }) => ({ ...r, quantity: decimal(r.quantity), unit_price: decimal(r.unit_price), discount_percent: decimal(r.discount_percent) || "0" })),
      };
      const saved = document
        ? await api<{ id: string }>(`${base}/documents/${document.id}`, body, "PUT")
        : await api<{ id: string }>(`${base}/documents`, { ...body, kind, entity_id: entity });
      onSaved(saved.id);
    });
  };

  return (
    <form onSubmit={submit}>
      <h1>{KINDS[kind]} : brouillon</h1>
      <Alert>{error || customers.error || products.error}</Alert>
      <section className="panel">
        <div className="fields">
          {entities.length > 1 && <Field label="Société"><select value={entity} onChange={(e) => setEntity(e.target.value)}>{entities.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}</select></Field>}
          <Field label="Client">
            <select required disabled={kind === "credit_note"} value={form.customer_id} onChange={(e) => set({ customer_id: e.target.value })}>
              <option value="">Sélectionner…</option>
              {customers.data?.items.filter((c) => !c.archived || c.id === form.customer_id).map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </select>
          </Field>
          <Field label="Date de livraison ou de prestation"><input type="date" value={form.service_date} onChange={(e) => set({ service_date: e.target.value })} /></Field>
          <Field label="N° de bon de commande"><input value={form.purchase_order} onChange={(e) => set({ purchase_order: e.target.value })} /></Field>
        </div>
      </section>
      <section className="panel">
        <h2>Lignes</h2>
        {rows.map((r, i) => (
          <fieldset className="line" key={r.key} aria-label={`Ligne ${i + 1}`}>
            <Field label="Désignation" wide><textarea required rows={1} value={r.description} onChange={(e) => update(r.key, { description: e.target.value })} /></Field>
            <Field label="Type"><select value={r.item_kind} onChange={(e) => update(r.key, { item_kind: e.target.value as ItemKind })}><option value="service">Service</option><option value="goods">Bien</option></select></Field>
            <Field label="Quantité"><input required inputMode="decimal" value={r.quantity} onChange={(e) => update(r.key, { quantity: e.target.value })} /></Field>
            <Field label="Unité"><input required value={r.unit} onChange={(e) => update(r.key, { unit: e.target.value })} /></Field>
            <Field label="Prix HT (€)"><input required inputMode="decimal" value={r.unit_price} onChange={(e) => update(r.key, { unit_price: e.target.value })} /></Field>
            <Field label="Remise %"><input inputMode="decimal" value={r.discount_percent} onChange={(e) => update(r.key, { discount_percent: e.target.value })} /></Field>
            {!exempt && <Field label="TVA"><select value={r.vat_rate} onChange={(e) => update(r.key, { vat_rate: Number(e.target.value) })}>{VAT_RATES.map((v) => <option key={v} value={v}>{percent(v)}</option>)}</select></Field>}
            <button type="button" className="link-button" aria-label={`Supprimer la ligne ${i + 1}`} onClick={() => setRows(rows.filter((x) => x.key !== r.key))}>Supprimer</button>
          </fieldset>
        ))}
        <div className="filters">
          <button type="button" className="secondary" onClick={() => setRows([...rows, row()])}>Ajouter une ligne</button>
          <select aria-label="Ajouter un produit" value="" onChange={(e) => {
            const p = products.data?.items.find((x) => x.id === e.target.value);
            if (p) setRows([...rows.filter((r) => r.description || r.unit_price), row({ description: p.name, item_kind: p.item_kind, unit: p.unit, unit_price: p.unit_price, vat_rate: p.vat_rate, product_id: p.id })]);
          }}>
            <option value="">Ajouter un produit…</option>
            {products.data?.items.filter((p) => !p.archived).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
          </select>
        </div>
        <p className="total">{money(total.ht)} HT · TVA {money(total.vat)} · <b>{money(total.ht + total.vat)} TTC</b></p>
      </section>
      <section className="panel">
        <div className="fields">
          {!exempt && rows.some((r) => r.vat_rate === 0) && <Field label="Raison des lignes sans TVA"><select value={form.vat_category} onChange={(e) => set({ vat_category: e.target.value, vat_note: NO_VAT[e.target.value][1] })}>{Object.entries(NO_VAT).map(([k, [label]]) => <option key={k} value={k}>{label}</option>)}</select></Field>}
          {!exempt && rows.some((r) => r.vat_rate === 0) && <Field label="Motif d'exonération (lignes sans TVA)" wide><input value={form.vat_note} onChange={(e) => set({ vat_note: e.target.value })} /></Field>}
          <Field label="Note affichée sur le document" wide><textarea rows={2} value={form.notes} onChange={(e) => set({ notes: e.target.value })} /></Field>
        </div>
        <div className="actions"><button disabled={busy}>Enregistrer le brouillon</button><button type="button" className="secondary" onClick={onCancel}>Annuler</button></div>
      </section>
    </form>
  );
}
