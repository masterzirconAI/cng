import { useState } from "react";
import { day, decimal, money } from "../billing/types";
import { api, download } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { Decide, NO_FILE, Status } from "./common";

type Input = { expense_date: string; category: string; description: string; amount: number | string };
type Expense = Input & { id: string; employee: string; own: boolean; amount: number; status: string; decision_comment: string; receipt: string | null; can_decide: boolean; can_reimburse: boolean };

const CATEGORIES: Record<string, string> = { transport: "Transport", meal: "Repas", lodging: "Hébergement", supplies: "Fournitures", mileage: "Frais kilométriques", other: "Autre" };
const NEW: Input = { expense_date: "", category: "transport", description: "", amount: "" };
const pick = ({ expense_date, category, description, amount }: Expense): Input => ({ expense_date, category, description, amount: String(amount).replace(".", ",") });

export function Expenses({ base }: { base: string }) {
  const { data, error, reload } = useLoad<{ me: string | null; items: Expense[] }>(`${base}/expenses`);
  const [editing, setEditing] = useState<{ id?: string; form: Input; hasReceipt?: boolean } | null>(null);
  const { busy, error: actionError, run } = useAction();
  if (!data) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  if (editing) return <Edit base={base} initial={editing} onClose={() => { setEditing(null); reload(); }} />;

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
              <tr key={x.id}><td>{day(x.expense_date)}</td>{showNames && <td>{x.employee}</td>}<td>{x.description}</td><td>{CATEGORIES[x.category] ?? x.category}</td><td className="num">{money(x.amount)}</td>
                <td>{x.receipt ? <button className="link-button" disabled={busy} aria-label={`Télécharger le justificatif : ${title(x)}`} onClick={() => run(() => download(`${base}/expenses/${x.id}/receipt`, x.receipt!))}>Télécharger</button> : "Aucun"}</td>
                <td><Status value={x.status} comment={x.decision_comment} /></td>
                <td>{x.can_decide && <Decide path={`${base}/expenses/${x.id}`} subject={title(x)} onDone={reload} />}
                  {x.can_reimburse && <button className="link-button" disabled={busy} aria-label={`Marquer remboursée : ${title(x)}`} onClick={() => run(async () => { await api(`${base}/expenses/${x.id}/reimburse`, undefined, "POST"); reload(); })}>Marquer remboursée</button>}
                  {x.own && ["draft", "rejected"].includes(x.status) && <div className="row-actions"><button className="link-button" aria-label={`Modifier : ${title(x)}`} onClick={() => setEditing({ id: x.id, form: pick(x), hasReceipt: !!x.receipt })}>Modifier</button>
                    {x.status === "draft" && <button className="link-button" disabled={busy} aria-label={`Supprimer : ${title(x)}`} onClick={() => run(async () => { await api(`${base}/expenses/${x.id}`, undefined, "DELETE"); reload(); })}>Supprimer</button>}</div>}</td></tr>
            ))}
            {!data.items.length && <tr><td colSpan={8}>Aucune dépense.</td></tr>}
          </tbody>
        </table></div>
      </section>
    </>
  );
}

function Edit({ base, initial, onClose }: { base: string; initial: { id?: string; form: Input; hasReceipt?: boolean }; onClose: () => void }) {
  const [id, setId] = useState(initial.id);
  const [form, setForm] = useState(initial.form);
  const [file, setFile] = useState<File | null>(null);
  const { busy, error, run } = useAction();
  const set = (change: Partial<Input>) => setForm({ ...form, ...change });
  // The receipt goes in before the expense is sent, since a sent expense can no longer change.
  const save = (submit: boolean) => run(async () => {
    const body = { ...form, amount: decimal(form.amount) };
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
        <Field label="Montant TTC (€)"><input required inputMode="decimal" value={form.amount} onChange={(e) => set({ amount: e.target.value })} /></Field>
        <Field label={initial.hasReceipt ? "Remplacer le justificatif" : "Justificatif"} wide><input type="file" accept=".pdf,.png,.jpg,.jpeg" onChange={(e) => setFile(e.target.files?.[0] ?? null)} /></Field>
      </div>
      <div className="actions">
        <button disabled={busy}>Envoyer pour validation</button>
        <button type="button" className="secondary" disabled={busy} onClick={(e) => e.currentTarget.form!.reportValidity() && save(false)}>Enregistrer le brouillon</button>
        <button type="button" className="secondary" onClick={onClose}>Annuler</button>
      </div>
    </form>
  );
}
