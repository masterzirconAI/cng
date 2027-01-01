import { useState } from "react";
import { day, decimal, money } from "../billing/types";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { today } from "../purchasing/types";
import type { Year } from "./types";

type Result = {
  result: number; carried: number; legal_reserve: number; capital: number; legal_minimum: number; available: number; next_year: string | null; next_starts_on: string | null; next_ends_on: string | null;
  entry: { id: string; status: string; entry_date: string } | null;
};
const plain = (text: string) => Number(decimal(text)) || 0;
const typed = (n: number) => (n ? n.toFixed(2).replace(".", ",") : "");

/** What the shareholders decide about the result of a closed year. */
export function ResultAllocation({ path, year, canWrite, onClose, onChange }: { path: string; year: Year; canWrite: boolean; onClose: () => void; onChange: () => void }) {
  const url = `${path}/fiscal-years/${year.id}/result`;
  const { data, error, reload } = useLoad<Result>(url);
  const [edited, setEdited] = useState<{ legal?: string; other?: string; dividends?: string }>({});
  const { busy, error: actionError, run } = useAction();
  if (!data) return error ? <Alert>{error}</Alert> : <p>Chargement…</p>;
  const values = { legal: edited.legal ?? typed(data.legal_minimum), other: edited.other ?? "", dividends: edited.dividends ?? "" };
  const rest = data.result + data.carried - plain(values.legal) - plain(values.other) - plain(values.dividends);
  const limit = data.next_ends_on && data.next_ends_on < today() ? data.next_ends_on : today();
  const save = (date: FormDataEntryValue | null) => run(async () => {
    await api(url, { date, legal_reserve: plain(values.legal).toFixed(2), other_reserves: plain(values.other).toFixed(2), dividends: plain(values.dividends).toFixed(2) });
    reload(); onChange();
  });
  return (
    <section className="panel" aria-label="Affectation du résultat">
      <div className="title-row"><h2>Résultat : {year.code}</h2><button className="link-button" onClick={onClose}>Fermer</button></div>
      <Alert>{actionError}</Alert>
      <div className="table-wrap"><table><tbody>
        <tr><th>{data.result < 0 ? "Perte de l'exercice" : "Bénéfice de l'exercice"}</th><td className="num">{money(Math.abs(data.result))}</td></tr>
        {data.carried !== 0 && <tr><th>{data.carried < 0 ? "Pertes des années d'avant" : "Report des années d'avant"}</th><td className="num">{money(data.carried)}</td></tr>}
        {data.result > 0 && <><tr><th>Capital</th><td className="num">{money(data.capital)}</td></tr><tr><th>Réserve légale déjà constituée</th><td className="num">{money(data.legal_reserve)}</td></tr></>}
      </tbody></table></div>
      {data.entry ? <p>{data.entry.status === "draft" ? "L'affectation est en brouillon dans Écritures" : "L'affectation est validée"}, au {day(data.entry.entry_date)}.</p>
        : data.result !== 0 && canWrite && <form onSubmit={(e) => { e.preventDefault(); save(new FormData(e.currentTarget).get("date")); }}>
          <div className="fields">
            <Field label="Date de l'assemblée"><input type="date" name="date" required min={data.next_starts_on ?? undefined} max={data.next_ends_on ?? undefined} defaultValue={limit} /></Field>
            {data.available > 0 && <>
              <Field label="Réserve légale"><input inputMode="decimal" value={values.legal} onChange={(e) => setEdited({ ...edited, legal: e.target.value })} /></Field>
              <Field label="Autres réserves"><input inputMode="decimal" value={values.other} onChange={(e) => setEdited({ ...edited, other: e.target.value })} /></Field>
              <Field label="Dividendes"><input inputMode="decimal" value={values.dividends} onChange={(e) => setEdited({ ...edited, dividends: e.target.value })} /></Field>
            </>}
          </div>
          <p>Reporté à nouveau : <strong>{money(rest)}</strong></p>
          {data.result > 0 && <p className="muted">Dans une SARL, une SAS ou une SA, un vingtième du bénéfice va à la réserve légale tant qu'elle n'atteint pas un dixième du capital. Les autres formes de société n'y sont pas toujours tenues. Votre expert-comptable confirme ces montants.</p>}
          <div className="actions"><button disabled={busy}>Écrire l'affectation en brouillon</button></div>
        </form>}
    </section>
  );
}
