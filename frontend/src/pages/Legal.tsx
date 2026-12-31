import { useEffect, useState } from "react";
import { baseUrl } from "../lib/api";

const FIELDS = { publisher: "Éditeur", address: "Adresse du siège", registration: "Immatriculation", director: "Directeur de la publication", contact: "Contact", host: "Hébergeur" };

/** Public. The identity comes from Administration, Réglages. The rest describes what CNG really does. */
export function Legal() {
  const [notice, setNotice] = useState<Record<string, string> | null>(null);
  useEffect(() => { fetch(`${baseUrl}/api/v1/legal`).then((r) => (r.ok ? r.json() : {})).catch(() => ({})).then(setNotice); }, []);
  const missing = "Non renseigné";
  return (
    <main className="legal">
      <a className="link-button back" href="/">← CNG</a>
      <h1>Mentions légales et données personnelles</h1>
      <section className="panel"><h2>Mentions légales</h2>
        {notice ? <dl>{Object.entries(FIELDS).map(([k, label]) => <div key={k}><dt>{label}</dt><dd>{notice[k] || missing}</dd></div>)}</dl> : <p>Chargement…</p>}
      </section>
      <section className="panel"><h2>Vos données personnelles</h2>
        <p>Chaque entreprise cliente décide de ce qu'elle enregistre dans CNG et de l'usage qu'elle en fait : elle est responsable du traitement. L'éditeur de CNG agit pour elle, comme sous-traitant.</p>
        <p>CNG enregistre les comptes (adresse e-mail, rôle), un journal des actions sensibles, le nombre d'appels à l'API, et ce que l'entreprise saisit : clients, fournisseurs, salariés, documents. Pour une signature électronique, l'heure, l'adresse IP et le navigateur sont gardés comme preuve.</p>
        <p>CNG garde votre session dans votre navigateur pour vous laisser connecté. Il n'y a ni publicité, ni mesure d'audience, ni traceur.</p>
        <p>Pour consulter, corriger, effacer ou récupérer vos données, écrivez d'abord à l'entreprise qui vous a donné accès. Pour joindre l'éditeur : {notice?.privacy_contact || notice?.contact || missing.toLowerCase()}. Vous pouvez aussi saisir la <a href="https://www.cnil.fr/fr/plaintes">CNIL</a>.</p>
      </section>
      <section className="panel"><h2>Intelligence artificielle</h2>
        <p>Les « Agents IA » sont des programmes, pas des personnes. Ils peuvent se tromper : vérifiez ce qui compte. Ils sont éteints tant que l'éditeur et votre entreprise ne les ont pas activés.</p>
        <p>Un agent lit seulement ce que la personne qui l'interroge peut lire. Il ne modifie rien sans son accord. Votre question et les données nécessaires à la réponse sont envoyées au fournisseur du modèle, dont le nom est affiché sous chaque réponse. Les documents confidentiels, la paie et les ressources humaines en sont exclus, sauf accord de votre entreprise.</p>
      </section>
    </main>
  );
}
