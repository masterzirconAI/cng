import { useEffect, useState } from "react";
import { day, money, percent } from "../billing/types";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";

type ReadField = { key: string; value: string | null; read_value: string | null; confidence: number | null; corrected: boolean };
type Result = {
  status: "queued" | "running" | "done" | "failed"; pages: number | null; confidence: number | null; document_type: string | null; error: string | null;
  review_status: "none" | "to_review" | "validated" | "rejected"; reviewed_by: string | null; text: string; fields: ReadField[];
};
const TYPES: Record<string, string> = {
  invoice: "Facture", credit_note: "Avoir", quote: "Devis", purchase_order: "Bon de commande", receipt: "Ticket ou reçu", contract: "Contrat", payslip: "Bulletin de paie", bank_details: "RIB", other: "Non reconnu",
};
const FIELDS: Record<string, string> = {
  number: "Numéro", invoice_date: "Date", due_date: "Échéance", total_ht: "Total HT", total_vat: "TVA", total_ttc: "Total TTC", siren: "SIREN", iban: "IBAN",
};
const REVIEWS: Record<string, [string, string]> = { to_review: ["À vérifier", "info"], validated: ["Validée", "good"], rejected: ["Refusée", "bad"] };
const show = (key: string, value: string | null) => (!value ? "—" : key.endsWith("_date") ? day(value) : key.startsWith("total_") ? money(Number(value)) : value);

/** What was read automatically from the current version, and its check by a person. */
export function Reading({ path, canManage }: { path: string; canManage: boolean }) {
  const { data, error, reload } = useLoad<Result | null>(path);
  const [values, setValues] = useState<Record<string, string> | null>(null);
  const { busy, error: actionError, run } = useAction();
  const waiting = data?.status === "queued" || data?.status === "running";
  useEffect(() => {
    if (!waiting) return;
    const timer = setInterval(reload, 4000);
    return () => clearInterval(timer);
  }, [waiting]);
  const act = (step: string, body: unknown = {}) => run(async () => { await api(`${path}/${step}`, body); setValues(null); reload(); });
  const invoice = data?.document_type === "invoice" || data?.document_type === "credit_note";
  const start = () => setValues(Object.fromEntries([...new Set([...(invoice ? Object.keys(FIELDS) : []), ...data!.fields.map((f) => f.key)])].map((k) => [k, data!.fields.find((f) => f.key === k)?.value ?? ""])));
  return (
    <section className="panel" aria-label="Lecture automatique">
      <div className="title-row"><h2>Lecture automatique{data && REVIEWS[data.review_status] && <> <span className={`status ${REVIEWS[data.review_status][1]}`}>{REVIEWS[data.review_status][0]}</span></>}</h2>
        {canManage && !waiting && !values && <div className="actions">
          {data?.status === "done" && <button className="secondary" onClick={start}>Vérifier</button>}
          {!error && <button className="secondary" disabled={busy} onClick={() => act("restart")}>{data ? "Relire le document" : "Lire le document"}</button>}
        </div>}
      </div>
      <Alert>{error || actionError}</Alert>
      {waiting && <p role="status">Le document est en attente de lecture. Le résultat s'affichera ici.</p>}
      {data?.status === "failed" && <p>{data.error ?? "La lecture a échoué."}</p>}
      {data?.status === "done" && <>
        <dl className="facts">
          <div><dt>Type reconnu</dt><dd>{TYPES[data.document_type ?? "other"]}</dd></div>
          <div><dt>Confiance dans le texte</dt><dd>{data.text ? percent(Math.round((data.confidence ?? 0) * 100)) : "aucun texte trouvé"}</dd></div>
          {data.reviewed_by && <div><dt>Vérifiée par</dt><dd>{data.reviewed_by}</dd></div>}
        </dl>
        {values ? (
          <form onSubmit={(e) => { e.preventDefault(); act("review", { validated: true, fields: values }); }}>
            {Object.keys(values).length ? <div className="fields">{Object.keys(values).map((k) => <Field key={k} label={FIELDS[k] ?? k}><input maxLength={500} type={k.endsWith("_date") ? "date" : "text"} value={values[k]} onChange={(e) => setValues({ ...values, [k]: e.target.value })} /></Field>)}</div> : <p>Comparez le texte ci-dessous avec le document.</p>}
            <div className="actions"><button disabled={busy}>Valider la lecture</button><button type="button" className="secondary" disabled={busy} onClick={() => act("review", { validated: false })}>Refuser la lecture</button><button type="button" className="secondary" onClick={() => setValues(null)}>Annuler</button></div>
          </form>
        ) : data.fields.length > 0 && <div className="table-wrap"><table>
          <thead><tr><th>Champ</th><th>Valeur</th><th>Confiance</th></tr></thead>
          <tbody>{data.fields.map((f) => <tr key={f.key}><td>{FIELDS[f.key] ?? f.key}</td><td>{show(f.key, f.value)}{f.corrected && f.read_value && <div className="muted">Lu : {show(f.key, f.read_value)}</div>}</td><td>{f.corrected ? "Corrigé" : percent(Math.round((f.confidence ?? 0) * 100))}</td></tr>)}</tbody>
        </table></div>}
        {data.text && <details><summary>Texte lu</summary><p className="text read-text">{data.text.split("\f").map((page, i, all) => (all.length > 1 ? `— Page ${i + 1} —\n${page.trim()}` : page)).join("\n\n")}</p></details>}
      </>}
    </section>
  );
}
