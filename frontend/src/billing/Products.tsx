import { useState, type FormEvent } from "react";
import { api } from "../lib/api";
import { decimal, money, percent, VAT_RATES, type ItemKind, type Product, type ProductInput } from "./types";
import type { Stock } from "../purchasing/types";
import { Alert, Field, useAction, useLoad } from "../lib/ui";

const empty: ProductInput = { name: "", item_kind: "service", unit: "unité", unit_price: "", vat_rate: 20, stock_item_id: null, archived: false };

export function Products({ base, stock, canWrite, onImport }: { base: string; stock: string; canWrite: boolean; onImport?: () => void }) {
  const { data, error, reload } = useLoad<{ items: Product[] }>(`${base}/products`);
  const items = useLoad<Stock>(stock).data?.products ?? [];
  const [editing, setEditing] = useState<{ id?: string; form: ProductInput } | null>(null);
  const [archived, setArchived] = useState(false);
  const { busy, error: saveError, run } = useAction();

  if (editing) {
    const { id, form } = editing;
    const set = (change: Partial<ProductInput>) => setEditing({ id, form: { ...form, ...change } });
    const submit = (event: FormEvent) => {
      event.preventDefault();
      run(async () => {
        await api(`${base}/products${id ? `/${id}` : ""}`, { ...form, unit_price: decimal(form.unit_price) }, id ? "PUT" : "POST");
        setEditing(null);
        reload();
      });
    };
    return (
      <form className="panel" onSubmit={submit}>
        <h2>{id ? "Modifier le produit" : "Nouveau produit ou service"}</h2>
        <Alert>{saveError}</Alert>
        <div className="fields">
          <Field label="Désignation" wide><input required value={form.name} onChange={(e) => set({ name: e.target.value })} /></Field>
          <Field label="Type"><select value={form.item_kind} onChange={(e) => set({ item_kind: e.target.value as ItemKind, stock_item_id: null })}><option value="service">Service</option><option value="goods">Bien</option></select></Field>
          <Field label="Unité"><input required value={form.unit} onChange={(e) => set({ unit: e.target.value })} /></Field>
          <Field label="Prix unitaire HT (€)"><input required inputMode="decimal" value={form.unit_price} onChange={(e) => set({ unit_price: e.target.value })} /></Field>
          <Field label="TVA"><select value={form.vat_rate} onChange={(e) => set({ vat_rate: Number(e.target.value) })}>{VAT_RATES.map((r) => <option key={r} value={r}>{percent(r)}</option>)}</select></Field>
          {form.item_kind === "goods" && items.length > 0 && <Field label="Article en stock (sort à l'émission de la facture)"><select value={form.stock_item_id ?? ""} onChange={(e) => set({ stock_item_id: e.target.value || null })}><option value="">Aucun</option>{items.filter((i) => i.is_active || i.id === form.stock_item_id).map((i) => <option key={i.id} value={i.id}>{i.name}</option>)}</select></Field>}
        </div>
        {id && <label className="check"><input type="checkbox" checked={form.archived} onChange={(e) => set({ archived: e.target.checked })} /> Archivé</label>}
        <div className="actions"><button disabled={busy}>Enregistrer</button><button type="button" className="secondary" onClick={() => setEditing(null)}>Annuler</button></div>
      </form>
    );
  }

  const rows = data?.items.filter((p) => p.archived === archived) ?? [];
  return (
    <>
      <div className="title-row"><h1>Produits et services</h1>{canWrite && <div className="actions">{onImport && <button className="secondary" onClick={onImport}>Importer</button>}<button className="primary" onClick={() => setEditing({ form: empty })}>Nouveau produit</button></div>}</div>
      <Alert>{error}</Alert>
      <section className="panel">
        <label className="check"><input type="checkbox" checked={archived} onChange={(e) => setArchived(e.target.checked)} /> Archivés</label>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Désignation</th><th>Type</th><th className="num">Prix HT</th><th className="num">TVA</th><th /></tr></thead>
            <tbody>
              {rows.map(({ id, name, item_kind, unit, unit_price, vat_rate, stock_item_id, archived }) => (
                <tr key={id}>
                  <td>{name}</td><td>{item_kind === "goods" ? "Bien" : "Service"}</td><td className="num">{money(Number(unit_price))} / {unit}</td><td className="num">{percent(vat_rate)}</td>
                  <td>{canWrite && <button className="link-button" onClick={() => setEditing({ id, form: { name, item_kind, unit, unit_price, vat_rate, stock_item_id, archived } })}>Modifier</button>}</td>
                </tr>
              ))}
              {!rows.length && <tr><td colSpan={5}>{data ? "Aucun produit." : "Chargement…"}</td></tr>}
            </tbody>
          </table>
        </div>
      </section>
    </>
  );
}
