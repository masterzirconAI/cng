import { useState } from "react";
import { decimal, money } from "../billing/types";
import { api, type EntityAccess } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { quantity, type Stock as Data, type StockItem, type Supplier, type Warehouse } from "../purchasing/types";

type Movement = {
  id: string; occurred_at: string; type: string; quantity: number; unit: string; unit_cost: number; reason: string; product: string; sku: string;
  from_warehouse: string | null; to_warehouse: string | null; order_number: string | null; created_by: string | null;
};
const TYPES: Record<string, string> = { receipt: "Réception", entry: "Entrée", issue: "Sortie", transfer: "Transfert", adjustment: "Inventaire" };
const ACTIONS = { entry: "Entrée", issue: "Sortie", transfer: "Transfert", count: "Inventaire" };
type ItemForm = { id?: string; sku: string; name: string; unit: string; min_quantity: number | string; supplier_id: string | null; order_quantity: number | string; is_active: boolean };
type PlaceForm = Omit<Warehouse, "id" | "can_manage" | "can_order"> & { id?: string };

export function Stock({ base, entities, licensed, suppliers, onImport, onOrders }: { base: string; entities: EntityAccess[]; licensed: boolean; suppliers: string; onImport?: () => void; onOrders: () => void }) {
  const { data, error, reload } = useLoad<Data>(`${base}/stock`);
  const sellers = useLoad<{ items: Supplier[] }>(suppliers).data?.items ?? [];
  const [item, setItem] = useState<ItemForm | null>(null);
  const [moving, setMoving] = useState(false);
  const [search, setSearch] = useState("");
  const [version, setVersion] = useState(0);
  const { busy, error: saveError, run } = useAction();
  const writable = licensed ? entities.filter((e) => e.permissions.includes("inventory.manage")) : [];
  const { busy: restocking, error: restockError, run: runRestock } = useAction();
  const orderers = entities.filter((e) => data?.warehouses.some((w) => w.entity_id === e.id && w.is_active && w.can_order));
  const refresh = () => { reload(); setVersion(version + 1); };
  if (!data) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  const usable = data.warehouses.filter((w) => w.is_active && w.can_manage);
  const products = data.products.filter((p) => `${p.sku} ${p.name}`.toLowerCase().includes(search.toLowerCase()));
  const low = data.products.filter((p) => p.is_low).length;
  return (
    <>
      <div className="title-row"><h1>Stock</h1>{writable.length > 0 && <div className="actions">
        {data.products.length > 0 && usable.length > 0 && !moving && <button className="primary" onClick={() => setMoving(true)}>Mouvement de stock</button>}
        <button className="secondary" onClick={() => setItem({ sku: "", name: "", unit: "unité", min_quantity: 0, supplier_id: null, order_quantity: 0, is_active: true })}>Nouvel article</button>{onImport && <button className="secondary" onClick={onImport}>Importer</button>}</div>}</div>
      <Alert>{error}</Alert>
      <div className="metrics">
        <article className="metric"><span>Valeur du stock</span><strong>{money(data.products.reduce((sum, p) => sum + p.value, 0))}</strong><small>au coût moyen pondéré</small></article>
        <article className="metric"><span>Articles à réapprovisionner</span><strong>{low}</strong><small>sous leur seuil</small></article>
      </div>
      {low > 0 && orderers.length > 0 && <section className="panel"><h2>Réapprovisionner</h2><Alert>{restockError}</Alert>
        <p className="muted">CNG prépare un brouillon de commande par fournisseur habituel, pour les articles sous leur seuil, moins ce qui est déjà en commande. Vous relisez avant d'envoyer.</p>
        <div className="actions">{orderers.map((e) => <button key={e.id} className="secondary" disabled={restocking} onClick={() => runRestock(async () => { await api(`${base}/purchase-orders/restock`, { entity_id: e.id }); onOrders(); })}>Préparer les commandes{orderers.length > 1 && ` : ${e.name}`}</button>)}</div>
      </section>}
      {moving && <Move base={base} products={data.products.filter((p) => p.is_active)} warehouses={usable} onDone={() => { setMoving(false); refresh(); }} onCancel={() => setMoving(false)} />}
      {item && <form className="panel" onSubmit={(e) => { e.preventDefault(); const { id, ...body } = item; run(async () => { await api(`${base}/stock/items${id ? `/${id}` : ""}`, { ...body, min_quantity: decimal(body.min_quantity) || "0", order_quantity: decimal(body.order_quantity) || "0" }, id ? "PUT" : "POST"); setItem(null); reload(); }); }}>
        <h2>{item.id ? "Modifier l'article" : "Nouvel article"}</h2>
        <Alert>{saveError}</Alert>
        <div className="fields">
          <Field label="Référence"><input required maxLength={20} pattern="[A-Za-z0-9_\-]+" value={item.sku} onChange={(e) => setItem({ ...item, sku: e.target.value })} /></Field>
          <Field label="Désignation"><input required value={item.name} onChange={(e) => setItem({ ...item, name: e.target.value })} /></Field>
          <Field label="Unité"><input required value={item.unit} onChange={(e) => setItem({ ...item, unit: e.target.value })} /></Field>
          <Field label="Seuil d'alerte"><input inputMode="decimal" value={item.min_quantity} onChange={(e) => setItem({ ...item, min_quantity: e.target.value })} /></Field>
          {sellers.length > 0 && <Field label="Fournisseur habituel"><select value={item.supplier_id ?? ""} onChange={(e) => setItem({ ...item, supplier_id: e.target.value || null })}><option value="">Aucun</option>{sellers.filter((s) => s.is_active || s.id === item.supplier_id).map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></Field>}
          {sellers.length > 0 && <Field label="Quantité à commander au moins"><input inputMode="decimal" value={item.order_quantity} onChange={(e) => setItem({ ...item, order_quantity: e.target.value })} /></Field>}
        </div>
        {item.id && <label className="check"><input type="checkbox" checked={!item.is_active} onChange={(e) => setItem({ ...item, is_active: !e.target.checked })} /> Inactif</label>}
        <div className="actions"><button disabled={busy}>Enregistrer l'article</button><button type="button" className="secondary" onClick={() => setItem(null)}>Annuler</button></div>
      </form>}
      <section className="panel">
        <h2>Articles</h2>
        <div className="filters"><input type="search" aria-label="Rechercher un article" placeholder="Rechercher…" value={search} onChange={(e) => setSearch(e.target.value)} /></div>
        <div className="table-wrap"><table>
          <thead><tr><th>Référence</th><th>Article</th><th>Par entrepôt</th><th className="num">Quantité</th><th className="num">Valeur</th><th /></tr></thead>
          <tbody>
            {products.map((p) => <tr key={p.id}><td>{p.sku}</td><td>{p.name}{!p.is_active && <> <span className="status neutral">Inactif</span></>}</td>
              <td>{p.stock.map((s) => `${data.warehouses.find((w) => w.id === s.warehouse_id)?.name} : ${quantity(s.quantity)}`).join(", ") || "—"}</td>
              <td className="num">{quantity(p.quantity, p.unit)}{p.is_low && <> <span className="status bad">Bas</span></>}{p.on_order > 0 && <div className="muted">{quantity(p.on_order)} en commande</div>}</td><td className="num">{money(p.value)}</td>
              <td>{writable.length > 0 && <button className="link-button" aria-label={`Modifier l'article ${p.name}`} onClick={() => setItem({ id: p.id, sku: p.sku, name: p.name, unit: p.unit, min_quantity: p.min_quantity, supplier_id: p.supplier_id, order_quantity: p.order_quantity, is_active: p.is_active })}>Modifier</button>}</td></tr>)}
            {!products.length && <tr><td colSpan={6}>Aucun article.</td></tr>}
          </tbody>
        </table></div>
      </section>
      <Movements key={version} base={base} />
      <Warehouses base={base} items={data.warehouses} entities={entities} writable={writable} onChange={reload} />
    </>
  );
}

function Move({ base, products, warehouses, onDone, onCancel }: { base: string; products: StockItem[]; warehouses: Warehouse[]; onDone: () => void; onCancel: () => void }) {
  const [form, setForm] = useState({ type: "entry" as keyof typeof ACTIONS, product_id: products[0].id, warehouse_id: warehouses[0].id, to_warehouse_id: "", quantity: "", unit_cost: "", reason: "" });
  const { busy, error, run } = useAction();
  const set = (change: Partial<typeof form>) => setForm({ ...form, ...change });
  const product = products.find((p) => p.id === form.product_id)!;
  const here = product.stock.find((s) => s.warehouse_id === form.warehouse_id)?.quantity ?? 0;
  const targets = warehouses.filter((w) => w.id !== form.warehouse_id && w.entity_id === warehouses.find((x) => x.id === form.warehouse_id)?.entity_id);
  return (
    <form className="panel" onSubmit={(e) => { e.preventDefault(); run(async () => {
      await api(`${base}/stock/movements`, { ...form, to_warehouse_id: form.type === "transfer" ? form.to_warehouse_id : null, quantity: decimal(form.quantity), unit_cost: form.type === "entry" ? decimal(form.unit_cost) : null });
      onDone();
    }); }}>
      <h2>Mouvement de stock</h2>
      <Alert>{error}</Alert>
      <div className="fields">
        <Field label="Mouvement"><select value={form.type} onChange={(e) => set({ type: e.target.value as keyof typeof ACTIONS })}>{Object.entries(ACTIONS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>
        <Field label="Article"><select value={form.product_id} onChange={(e) => set({ product_id: e.target.value })}>{products.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></Field>
        <Field label={form.type === "transfer" ? "Depuis" : "Entrepôt"}><select value={form.warehouse_id} onChange={(e) => set({ warehouse_id: e.target.value, to_warehouse_id: "" })}>{warehouses.map((w) => <option key={w.id} value={w.id}>{w.name}</option>)}</select></Field>
        {form.type === "transfer" && <Field label="Vers"><select required value={form.to_warehouse_id} onChange={(e) => set({ to_warehouse_id: e.target.value })}><option value="">Sélectionner…</option>{targets.map((w) => <option key={w.id} value={w.id}>{w.name}</option>)}</select></Field>}
        <Field label={form.type === "count" ? "Quantité comptée" : "Quantité"}><input required inputMode="decimal" value={form.quantity} onChange={(e) => set({ quantity: e.target.value })} /></Field>
        {form.type === "entry" && <Field label="Coût unitaire HT (€)"><input required inputMode="decimal" value={form.unit_cost} onChange={(e) => set({ unit_cost: e.target.value })} /></Field>}
        <Field label="Raison"><input required maxLength={200} value={form.reason} onChange={(e) => set({ reason: e.target.value })} /></Field>
      </div>
      <p className="muted">En stock dans cet entrepôt : {quantity(here, product.unit)}</p>
      <div className="actions"><button disabled={busy}>Enregistrer le mouvement</button><button type="button" className="secondary" onClick={onCancel}>Annuler</button></div>
    </form>
  );
}

function Movements({ base }: { base: string }) {
  const path = `${base}/stock/movements`;
  const { data, error } = useLoad<{ items: Movement[]; has_more: boolean }>(path);
  const [more, setMore] = useState<typeof data>(null);
  const { busy, error: moreError, run } = useAction();
  const items = [...(data?.items ?? []), ...(more?.items ?? [])];
  return (
    <section className="panel">
      <h2>Mouvements</h2>
      <Alert>{error || moreError}</Alert>
      <div className="table-wrap"><table>
        <thead><tr><th>Date</th><th>Type</th><th>Article</th><th className="num">Quantité</th><th>De</th><th>Vers</th><th>Raison</th><th>Par</th></tr></thead>
        <tbody>
          {items.map((m) => <tr key={m.id}><td>{new Date(m.occurred_at).toLocaleString("fr-FR", { dateStyle: "short", timeStyle: "short" })}</td><td>{TYPES[m.type]}</td><td>{m.product}</td><td className="num">{quantity(m.quantity, m.unit)}</td>
            <td>{m.from_warehouse ?? "—"}</td><td>{m.to_warehouse ?? "—"}</td><td>{m.order_number ?? m.reason}</td><td>{m.created_by ?? "—"}</td></tr>)}
          {!items.length && <tr><td colSpan={8}>{data ? "Aucun mouvement." : "Chargement…"}</td></tr>}
        </tbody>
      </table></div>
      {(more ?? data)?.has_more && <button className="secondary" disabled={busy} onClick={() => run(async () => {
        const next = await api<NonNullable<typeof data>>(`${path}?offset=${items.length}`);
        setMore({ items: [...(more?.items ?? []), ...next.items], has_more: next.has_more });
      })}>Afficher plus</button>}
    </section>
  );
}

function Warehouses({ base, items, entities, writable, onChange }: { base: string; items: Warehouse[]; entities: EntityAccess[]; writable: EntityAccess[]; onChange: () => void }) {
  const blank = (): PlaceForm => ({ entity_id: writable[0]?.id, code: "", name: "", is_active: true });
  const [form, setForm] = useState<PlaceForm>(blank);
  const { busy, error, run } = useAction();
  return (
    <section className="panel">
      <h2>Entrepôts</h2>
      <Alert>{error}</Alert>
      <div className="table-wrap"><table>
        <thead><tr><th>Code</th><th>Nom</th>{entities.length > 1 && <th>Société</th>}<th /></tr></thead>
        <tbody>
          {items.map(({ can_manage, can_order: _, ...w }) => <tr key={w.id}><td>{w.code}</td><td>{w.name}{!w.is_active && <> <span className="status neutral">Inactif</span></>}</td>{entities.length > 1 && <td>{entities.find((e) => e.id === w.entity_id)?.name}</td>}
            <td>{writable.length > 0 && can_manage && <button className="link-button" aria-label={`Modifier l'entrepôt ${w.name}`} onClick={() => setForm(w)}>Modifier</button>}</td></tr>)}
          {!items.length && <tr><td colSpan={4}>Aucun entrepôt.</td></tr>}
        </tbody>
      </table></div>
      {writable.length > 0 && <form onSubmit={(e) => { e.preventDefault(); const { id, ...body } = form; run(async () => { await api(`${base}/stock/warehouses${id ? `/${id}` : ""}`, body, id ? "PUT" : "POST"); setForm(blank()); onChange(); }); }}>
        <div className="fields">
          {writable.length > 1 && <Field label="Société de l'entrepôt"><select disabled={!!form.id} value={form.entity_id} onChange={(e) => setForm({ ...form, entity_id: e.target.value })}>{writable.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}</select></Field>}
          <Field label="Code de l'entrepôt"><input required maxLength={20} pattern="[A-Za-z0-9_\-]+" value={form.code} onChange={(e) => setForm({ ...form, code: e.target.value })} /></Field>
          <Field label="Nom de l'entrepôt"><input required value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></Field>
        </div>
        {form.id && <label className="check"><input type="checkbox" checked={!form.is_active} onChange={(e) => setForm({ ...form, is_active: !e.target.checked })} /> Inactif</label>}
        <div className="actions"><button disabled={busy}>{form.id ? "Enregistrer l'entrepôt" : "Ajouter l'entrepôt"}</button>{form.id && <button type="button" className="secondary" onClick={() => setForm(blank())}>Annuler</button>}</div>
      </form>}
    </section>
  );
}
