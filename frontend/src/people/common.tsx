import { useState } from "react";
import { api } from "../lib/api";
import { Alert, useAction } from "../lib/ui";

export const NO_FILE = "Votre compte n'est relié à aucune fiche salarié. Demandez-le à vos ressources humaines pour faire vos propres demandes.";

const STATUSES: Record<string, [label: string, tone: string]> = {
  draft: ["Brouillon", "neutral"], submitted: ["En attente", "info"], approved: ["Accepté", "good"], rejected: ["Refusé", "bad"],
  cancelled: ["Annulé", "neutral"], reimbursed: ["Remboursé", "good"],
};
export function Status({ value, comment }: { value: string; comment: string }) {
  const [label, tone] = STATUSES[value];
  return <><span className={`status ${tone}`}>{label}</span>{comment && <div className="muted">{comment}</div>}</>;
}

/** Accept, or refuse with a reason. */
export function Decide({ path, subject, onDone }: { path: string; subject: string; onDone: () => void }) {
  const [refusing, setRefusing] = useState(false);
  const [comment, setComment] = useState("");
  const { busy, error, run } = useAction();
  const send = (approved: boolean) => run(async () => { await api(`${path}/decision`, { approved, comment: approved ? "" : comment }); onDone(); });
  return (
    <div>
      <Alert>{error}</Alert>
      {refusing ? (
        <form className="row-actions" onSubmit={(e) => { e.preventDefault(); send(false); }}>
          <input required autoFocus maxLength={1000} aria-label={`Motif du refus : ${subject}`} placeholder="Motif du refus" value={comment} onChange={(e) => setComment(e.target.value)} />
          <button className="link-button" disabled={busy}>Confirmer le refus</button>
          <button type="button" className="link-button" onClick={() => setRefusing(false)}>Retour</button>
        </form>
      ) : (
        <div className="row-actions">
          <button className="link-button" disabled={busy} aria-label={`Accepter : ${subject}`} onClick={() => send(true)}>Accepter</button>
          <button className="link-button" aria-label={`Refuser : ${subject}`} onClick={() => setRefusing(true)}>Refuser</button>
        </div>
      )}
    </div>
  );
}
