import { useState } from "react";
import { day, decimal, money } from "../billing/types";
import { api, download } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { ProjectLink } from "../projects/ProjectLink";
import { Decide, NO_FILE, Status } from "./common";

type Input = { expense_date: string; category: string; description: string; amount: number | string; vat_amount: number | string; vehicle_id: string | null; distance_km: number | string | null };
type Expense = Input & { id: string; employee: string; own: boolean; amount: number; vat_amount: number; recovered_vat: number; distance_km: number | null; vehicle: string | null; status: string; decision_comment: string; receipt: string | null; can_decide: boolean; can_reimburse: boolean };

const CATEGORIES: Record<string, string> = { transport: "Transport", meal: "Repas", lodging: "Hébergement", supplies: "Fournitures", fuel: "Carburant", toll: "Péage et stationnement", mileage: "Frais kilométriques", other: "Autre" };
/** The VAT on passenger transport, on an employee's hotel and on mileage is never recovered. */
const NO_VAT = ["transport", "lodging", "mileage"];
const NEW: Input = { expense_date: "", category: "transport", description: "", amount: "", vat_amount: "", vehicle_id: null, distance_km: null };
const typed = (n: number | null) => (n ? String(n).replace(".", ",") : "");
const pick = (x: Expense): Input => ({ expense_date: x.expense_date, category: x.category, description: x.description, amount: typed(x.amount), vat_amount: typed(x.vat_amount), vehicle_id: x.vehicle_id, distance_km: typed(x.distance_km) });
const km = (n: number) => `${n.toLocaleString("fr-FR")} km`;
type VehicleInput = { name: string; kind: string; power: number | string; is_electric: boolean; is_active: boolean };
type Vehicle = VehicleInput & { id: string };
type Overview = { me: string | null; items: Expense[]; vehicles: Vehicle[]; mileage_rate: number };
const VEHICLES: Record<string, string> = { car: "Voiture", motorcycle: "Moto ou scooter de plus de 50 cm³", moped: "Cyclomoteur" };

export function Expenses({ base, projects }: { base: string; projects: boolean }) {
  const { data, error, reload } = useLoad<Overview>(`${base}/expenses`);
  const [editing, setEditing] = useState<{ id?: string; form: Input; hasReceipt?: boolean } | null>(null);
  const [linking, setLinking] = useState<string | null>(null);
  const { busy, error: actionError, run } = useAction();
  if (!data) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  if (editing) return <Edit base={base} vehicles={data.vehicles} rate={data.mileage_rate} initial={editing} onClose={() => { setEditing(null); reload(); }} />;

  const showNames = data.items.some((x) => !x.own);
  const title = (x: Expense) => `${x.description}, ${x.employee}`;
  return (
    <>
      <div className="title-row"><h1>Notes de frais</h1>{data.me && <button className="primary" onClick={() => setEditing({ form: NEW })}>Nouvelle dépense</button>}</div>
      {!data.me && <div className="notice banner">{NO_FILE}</div>}
      <Alert>{error || actionError}</Alert>
      <section className="panel">
        <div className="table-wrap"><table>
          <thead><tr><th>Date</th>{showNames && <th>Salarié</th>}<th>Dépense</th><th>Catégorie</th><th className="num">Montant TTC</th><th>Justificatif</th><th>État</th><th /></tr></thead>
          <tbody>
            {data.items.map((x) => (
              <tr key={x.id}><td>{day(x.expense_date)}</td>{showNames && <td>{x.employee}</td>}<td className="text">{x.description}{x.vehicle && <div className="muted">{km(x.distance_km!)}, {x.vehicle}</div>}</td><td>{CATEGORIES[x.category] ?? x.category}</td><td className="num">{money(x.amount)}{x.recovered_vat > 0 && <div className="muted">dont TVA récupérée {money(x.recovered_vat)}</div>}</td>
                <td>{x.receipt ? <button className="link-button" disabled={busy} aria-label={`Télécharger le justificatif : ${title(x)}`} onClick={() => run(() => download(`${base}/expenses/${x.id}/receipt`, x.receipt!))}>Télécharger</button> : "Aucun"}</td>
                <td><Status value={x.status} comment={x.decision_comment} /></td>
                <td>{x.can_decide && <Decide path={`${base}/expenses/${x.id}`} subject={title(x)} onDone={reload} />}
                  {x.can_reimburse && <button className="link-button" disabled={busy} aria-label={`Marquer remboursée : ${title(x)}`} onClick={() => run(async () => { await api(`${base}/expenses/${x.id}/reimburse`, undefined, "POST"); reload(); })}>Marquer remboursée</button>}
                  {projects && <div className="row-actions"><button className="link-button" aria-expanded={linking === x.id} aria-label={`Projet de la dépense : ${title(x)}`} onClick={() => setLinking(linking === x.id ? null : x.id)}>Projet</button></div>}
                  {linking === x.id && <ProjectLink base={base} kind="expense" id={x.id} name={title(x)} />}
                  {x.own && ["draft", "rejected"].includes(x.status) && <div className="row-actions"><button className="link-button" aria-label={`Modifier : ${title(x)}`} onClick={() => setEditing({ id: x.id, form: pick(x), hasReceipt: !!x.receipt })}>Modifier</button>
                    {x.status === "draft" && <button className="link-button" disabled={busy} aria-label={`Supprimer : ${title(x)}`} onClick={() => run(async () => { await api(`${base}/expenses/${x.id}`, undefined, "DELETE"); reload(); })}>Supprimer</button>}</div>}</td></tr>
            ))}
            {!data.items.length && <tr><td colSpan={8}>Aucune dépense.</td></tr>}
          </tbody>
        </table></div>
      </section>
      {data.me && <Vehicles base={base} vehicles={data.vehicles} onDone={reload} />}
    </>
  );
}

function Edit({ base, vehicles, rate, initial, onClose }: { base: string; vehicles: Vehicle[]; rate: number; initial: { id?: string; form: Input; hasReceipt?: boolean }; onClose: () => void }) {
  const [id, setId] = useState(initial.id);
  const [form, setForm] = useState(initial.form);
  const [file, setFile] = useState<File | null>(null);
  const { busy, error, run } = useAction();
  const set = (change: Partial<Input>) => setForm({ ...form, ...change });
  const mileage = form.category === "mileage";
  const usable = vehicles.filter((v) => v.is_active || v.id === form.vehicle_id);
  const distance = decimal(form.distance_km ?? "");
  // The receipt goes in before the expense is sent, since a sent expense can no longer change.
  const save = (submit: boolean) => run(async () => {
    const body = mileage ? { ...form, amount: null, vat_amount: 0, distance_km: decimal(form.distance_km ?? "") }
      : { ...form, amount: decimal(form.amount), vat_amount: NO_VAT.includes(form.category) ? 0 : decimal(form.vat_amount) || 0, vehicle_id: null, distance_km: null };
    let saved = id;
    if (saved) await api(`${base}/expenses/${saved}`, { ...body, submit: submit && !file }, "PUT");
    else { saved = (await api<{ id: string }>(`${base}/expenses`, { ...body, submit: submit && !file })).id; setId(saved); }
    if (file) {
      const receipt = new FormData();
      receipt.set("file", file);
      await api(`${base}/expenses/${saved}/receipt`, receipt, "PUT");
      setFile(null);
      if (submit) await api(`${base}/expenses/${saved}`, { ...body, submit }, "PUT");
    }
    onClose();
  });
  return (
    <form className="panel" onSubmit={(e) => { e.preventDefault(); save(true); }}>
      <h2>{initial.id ? "Modifier la dépense" : "Nouvelle dépense"}</h2>
      <Alert>{error}</Alert>
      <div className="fields">
        <Field label="Date"><input type="date" required value={form.expense_date} onChange={(e) => set({ expense_date: e.target.value })} /></Field>
        <Field label="Catégorie"><select value={form.category} onChange={(e) => set({ category: e.target.value })}>{Object.entries(CATEGORIES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>
        <Field label="Description"><input required maxLength={200} value={form.description} onChange={(e) => set({ description: e.target.value })} /></Field>
        {mileage ? <>
          <Field label="Véhicule"><select required value={form.vehicle_id ?? ""} onChange={(e) => set({ vehicle_id: e.target.value || null })}><option value="">Choisir…</option>{usable.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}</select></Field>
          <Field label="Distance (km)"><input required inputMode="decimal" value={form.distance_km ?? ""} onChange={(e) => set({ distance_km: e.target.value })} /></Field>
        </> : <Field label="Montant TTC (€)"><input required inputMode="decimal" value={form.amount} onChange={(e) => set({ amount: e.target.value })} /></Field>}
        {!NO_VAT.includes(form.category) && <Field label="Dont TVA (€), si le justificatif l'indique"><input inputMode="decimal" value={form.vat_amount} onChange={(e) => set({ vat_amount: e.target.value })} /></Field>}
        <Field label={initial.hasReceipt ? "Remplacer le justificatif" : "Justificatif"} wide><input type="file" accept=".pdf,.png,.jpg,.jpeg" onChange={(e) => setFile(e.target.files?.[0] ?? null)} /></Field>
      </div>
      {mileage && !usable.length && <p className="muted">Ajoutez d'abord votre véhicule dans « Mes véhicules », en bas de la page des notes de frais.</p>}
      {mileage && form.vehicle_id && form.expense_date && Number(distance) > 0 && <Trip path={`${base}/expenses/mileage?vehicle_id=${form.vehicle_id}&expense_date=${form.expense_date}&distance_km=${distance}${id ? `&expense_id=${id}` : ""}`} rate={rate} />}
      <div className="actions">
        <button disabled={busy}>Envoyer pour validation</button>
        <button type="button" className="secondary" disabled={busy} onClick={(e) => e.currentTarget.form!.reportValidity() && save(false)}>Enregistrer le brouillon</button>
        <button type="button" className="secondary" onClick={onClose}>Annuler</button>
      </div>
    </form>
  );
}

function Trip({ path, rate }: { path: string; rate: number }) {
  const { data, error } = useLoad<{ amount: number }>(path);
  return <><Alert>{error}</Alert>{data && !error && <p role="status"><b>Remboursement : {money(data.amount)}</b> <span className="muted">{rate > 0 ? `${rate.toLocaleString("fr-FR")} € par kilomètre.` : "Barème officiel, selon les kilomètres déjà déclarés cette année avec ce véhicule."}</span></p>}</>;
}

const NEW_VEHICLE: VehicleInput = { name: "", kind: "car", power: 5, is_electric: false, is_active: true };

function Vehicles({ base, vehicles, onDone }: { base: string; vehicles: Vehicle[]; onDone: () => void }) {
  const [editing, setEditing] = useState<{ id?: string; form: VehicleInput } | null>(null);
  const { busy, error, run } = useAction();
  const set = (change: Partial<VehicleInput>) => setEditing({ ...editing!, form: { ...editing!.form, ...change } });
  return (
    <section className="panel" aria-label="Mes véhicules">
      <h2>Mes véhicules</h2>
      <p className="muted">Pour les trajets professionnels faits avec votre propre véhicule. La puissance fiscale est au repère P.6 de la carte grise.</p>
      <Alert>{error}</Alert>
      <ul className="entries">{vehicles.map(({ id, ...v }) => <li key={id}>{v.name} : {VEHICLES[v.kind].toLowerCase()}{v.kind !== "moped" && `, ${v.power} CV`}{v.is_electric && ", électrique"}{!v.is_active && " (ne sert plus)"} <button className="link-button" aria-label={`Modifier le véhicule ${v.name}`} onClick={() => setEditing({ id, form: v })}>Modifier</button></li>)}</ul>
      {!editing ? <div className="actions"><button className="secondary" onClick={() => setEditing({ form: NEW_VEHICLE })}>Ajouter un véhicule</button></div> : (
        <form onSubmit={(e) => { e.preventDefault(); run(async () => { await api(`${base}/expenses/vehicles${editing.id ? `/${editing.id}` : ""}`, editing.form, editing.id ? "PUT" : "POST"); setEditing(null); onDone(); }); }}>
          <div className="fields">
            <Field label="Nom"><input required maxLength={100} placeholder="Clio" value={editing.form.name} onChange={(e) => set({ name: e.target.value })} /></Field>
            <Field label="Type de véhicule"><select value={editing.form.kind} onChange={(e) => set({ kind: e.target.value })}>{Object.entries(VEHICLES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>
            {editing.form.kind !== "moped" && <Field label="Puissance fiscale (CV)"><input type="number" required min={1} max={100} value={editing.form.power} onChange={(e) => set({ power: e.target.value })} /></Field>}
          </div>
          <label className="check"><input type="checkbox" checked={editing.form.is_electric} onChange={(e) => set({ is_electric: e.target.checked })} /> Électrique (barème majoré de 20 %)</label>
          {editing.id && <label className="check"><input type="checkbox" checked={editing.form.is_active} onChange={(e) => set({ is_active: e.target.checked })} /> Ce véhicule sert encore</label>}
          <div className="actions"><button disabled={busy}>Enregistrer le véhicule</button><button type="button" className="secondary" onClick={() => setEditing(null)}>Annuler</button></div>
        </form>
      )}
    </section>
  );
}
