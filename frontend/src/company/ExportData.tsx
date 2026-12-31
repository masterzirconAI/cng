import { useState } from "react";
import { download } from "../lib/api";
import { Alert, useAction } from "../lib/ui";

/** Everything the company put in CNG, to keep a copy or to move to another software. */
export function ExportData({ base }: { base: string }) {
  const { busy, error, run } = useAction();
  const [notice, setNotice] = useState("");
  const data = () => run(async () => { setNotice("Préparation de l'archive…"); try { await download(`${base}/export`, undefined, {}); setNotice("Archive des données téléchargée."); } catch (e) { setNotice(""); throw e; } });
  const files = () => run(async () => {
    try {
      let next: string | null = null, part = 0;
      do {
        part += 1;
        setNotice(`Fichiers : partie ${part} en cours…`);
        next = await download(`${base}/export/files${next ? `?after=${next}` : ""}`, `cng-fichiers-${part}.zip`);
      } while (next);
      setNotice(`Fichiers téléchargés, en ${part} partie${part > 1 ? "s" : ""}.`);
    } catch (e) { setNotice(""); throw e; }
  });
  return (
    <section className="panel" aria-label="Exporter toutes les données">
      <h2>Exporter toutes les données</h2>
      <p className="muted">Une archive lisible par un autre logiciel : clients, factures, comptabilité, RH, documents… Il faut tous les droits sur l'entreprise, car elle contient les salaires. Chaque export est écrit dans le journal d'audit.</p>
      <Alert>{error}</Alert>
      {notice && <div className="success banner" role="status">{notice}</div>}
      <div className="actions"><button className="secondary" disabled={busy} onClick={data}>Télécharger les données</button><button className="secondary" disabled={busy} onClick={files}>Télécharger les fichiers</button></div>
    </section>
  );
}
