import { useState, type FormEvent } from "react";
import { api } from "../lib/api";
import { Alert, Field, useAction, useLoad } from "../lib/ui";
import { euros, STATUSES } from "./labels";

type Provider = { id?: string; code: string; name: string; protocol: string; base_url: string; allows_confidential: boolean; is_active: boolean; has_key?: boolean };
type Model = {
  id?: string; purpose: "chat" | "embedding"; provider_id: string; model: string; name: string; is_free: boolean; input_price: number; output_price: number; context_tokens: number; supports_tools: boolean;
  quality: number; priority: number; daily_requests: number | null; query_prefix: string; document_prefix: string; min_closeness: number; is_active: boolean; checked_at?: string | null; check_ok?: boolean | null; check_message?: string | null; requests_today?: number;
};
type Agent = {
  id?: string; code: string; name: string; purpose: string; instructions: string; tools: string[]; helpers: string[]; strategy: string; min_quality: number; model_id: string | null;
  max_steps: number; max_output_tokens: number; is_active: boolean; version?: number;
};
type Registry = {
  enabled: boolean; paid_allowed: boolean; budget: number; spent: number; providers: Provider[]; models: Model[]; agents: Agent[]; tools: { code: string; label: string; writes: boolean }[];
  tenants: { name: string; runs: number; input_tokens: number; output_tokens: number; cost: number }[];
  runs: { id: string; tenant: string; agent: string; status: keyof typeof STATUSES; error: string | null; created_at: string; model: string | null; scheduled: boolean; seconds: number | null; cost: number }[];
};

const PROTOCOLS = { openai: "Compatible OpenAI (Mistral, Gemini, Groq, Ollama…)", anthropic: "Anthropic (Claude)" };
const QUALITIES = { 1: "Simple", 2: "Bonne", 3: "La meilleure" };
const STRATEGIES = { free_first: "Gratuit d'abord", cheapest: "Le moins cher", quality: "La meilleure qualité" };
const NEW_PROVIDER: Provider = { code: "", name: "", protocol: "openai", base_url: "", allows_confidential: false, is_active: false };
const NEW_MODEL: Model = { purpose: "chat", provider_id: "", model: "", name: "", is_free: true, input_price: 0, output_price: 0, context_tokens: 128000, supports_tools: true, quality: 2, priority: 100, daily_requests: null, query_prefix: "", document_prefix: "", min_closeness: 0, is_active: false };
const NEW_AGENT: Agent = { code: "", name: "", purpose: "", instructions: "", tools: [], helpers: [], strategy: "free_first", min_quality: 1, model_id: null, max_steps: 8, max_output_tokens: 8000, is_active: false };
const number = (n: number) => n.toLocaleString("fr-FR");
const State = ({ on }: { on: boolean }) => <span className={`status ${on ? "" : "neutral"}`}>{on ? "Actif" : "Inactif"}</span>;
type FormProps<T> = { value: T; busy: boolean; onSave: (value: T) => void; onCancel: () => void };

const Buttons = ({ busy, onCancel }: { busy: boolean; onCancel: () => void }) =>
  <div className="actions"><button disabled={busy}>Enregistrer</button><button type="button" className="secondary" onClick={onCancel}>Annuler</button></div>;

/** What the Pilot decides: who can answer, at what price, and what each agent may do. */
export function AgentsAdmin() {
  const root = "/api/v1/ai";
  const { data, error, reload } = useLoad<Registry>(`${root}/registry`);
  const [provider, setProvider] = useState<Provider | null>(null);
  const [model, setModel] = useState<Model | null>(null);
  const [agent, setAgent] = useState<Agent | null>(null);
  const [notice, setNotice] = useState("");
  const { busy, error: saveError, run } = useAction();
  const save = (kind: string, value: { id?: string }, close: () => void) => run(async () => {
    setNotice("");
    await api(`${root}/${kind}${value.id ? `/${value.id}` : ""}`, value, value.id ? "PUT" : "POST");
    close();
    setNotice("Enregistré.");
    reload();
  });
  const check = (m: Model) => run(async () => {
    setNotice("");
    const r = await api<{ ok: boolean; ms: number; message: string }>(`${root}/models/${m.id}/check`, {});
    reload();
    if (!r.ok) throw new Error(`${m.name} : ${r.message}`);
    setNotice(`${m.name} a répondu en ${number(r.ms)} ms.`);
  });
  const providerName = (id: string) => data?.providers.find((p) => p.id === id)?.name;
  return (
    <>
      <h1>Agents IA</h1>
      <p className="muted">Les agents répondent avec les droits de la personne qui pose la question. Ils ne modifient rien sans son accord.</p>
      <Alert>{error || saveError}</Alert>
      {notice && <div className="success banner" role="status">{notice}</div>}
      {data && !data.enabled && <div className="notice banner">Les agents sont désactivés pour tout le monde. Vous pouvez les activer dans Réglages.</div>}
      {data && <dl className="facts">
        <div><dt>Modèles payants</dt><dd>{data.paid_allowed ? "Autorisés" : "Interdits"}</dd></div>
        <div><dt>Dépensé ce mois-ci</dt><dd>{euros(data.spent)}</dd></div>
        <div><dt>Budget du mois</dt><dd>{euros(data.budget)}</dd></div>
      </dl>}

      <section className="panel" aria-label="Fournisseurs">
        <div className="title-row"><h2>Fournisseurs</h2>{!provider && <button className="secondary" onClick={() => setProvider(NEW_PROVIDER)}>Ajouter un fournisseur</button>}</div>
        <p className="muted">La clé d'un fournisseur se place sur le serveur, jamais dans cet écran.</p>
        {provider && <ProviderForm value={provider} busy={busy} onCancel={() => setProvider(null)} onSave={(v) => save("providers", v, () => setProvider(null))} />}
        <div className="table-wrap"><table>
          <thead><tr><th>Fournisseur</th><th>Code</th><th>Type</th><th>Clé</th><th>Données confidentielles</th><th>État</th><th /></tr></thead>
          <tbody>
            {data?.providers.map((p) => <tr key={p.id}><td>{p.name}</td><td>{p.code}</td><td>{p.protocol === "anthropic" ? "Anthropic" : "Compatible OpenAI"}</td><td>{p.has_key ? "Présente" : "Absente"}</td>
              <td>{p.allows_confidential ? "Acceptées" : "Refusées"}</td><td><State on={p.is_active} /></td>
              <td><button className="link-button" aria-label={`Modifier le fournisseur ${p.name}`} onClick={() => setProvider(p)}>Modifier</button></td></tr>)}
            {data && !data.providers.length && <tr><td colSpan={7}>Aucun fournisseur pour le moment.</td></tr>}
          </tbody>
        </table></div>
      </section>

      <section className="panel" aria-label="Modèles">
        <div className="title-row"><h2>Modèles</h2>{!model && !!data?.providers.length && <button className="secondary" onClick={() => setModel({ ...NEW_MODEL, provider_id: data.providers[0].id! })}>Ajouter un modèle</button>}</div>
        {model && data && <ModelForm value={model} providers={data.providers} busy={busy} onCancel={() => setModel(null)} onSave={(v) => save("models", v, () => setModel(null))} />}
        <div className="table-wrap"><table>
          <thead><tr><th>Modèle</th><th>Prix du million de jetons</th><th>Qualité</th><th className="num">Appels du jour</th><th>Dernier essai</th><th>État</th><th /></tr></thead>
          <tbody>
            {data?.models.map((m) => <tr key={m.id}><td className="text">{m.name}<small className="sub muted">{m.model}, {providerName(m.provider_id)}</small></td>
              <td className="text">{m.is_free ? "Gratuit" : `${euros(m.input_price)} lus, ${euros(m.output_price)} écrits`}</td><td>{m.purpose === "embedding" ? "Recherche par le sens" : QUALITIES[m.quality as 1]}</td>
              <td className="num">{number(m.requests_today ?? 0)}{m.daily_requests && ` / ${number(m.daily_requests)}`}</td>
              <td className="text">{!m.checked_at ? "Jamais" : m.check_ok ? "Réussi" : m.check_message}</td><td><State on={m.is_active} /></td>
              <td className="row-actions"><button className="link-button" disabled={busy} aria-label={`Essayer ${m.name}`} onClick={() => check(m)}>Essayer</button>
                <button className="link-button" aria-label={`Modifier le modèle ${m.name}`} onClick={() => setModel(m)}>Modifier</button></td></tr>)}
            {data && !data.models.length && <tr><td colSpan={7}>Aucun modèle pour le moment.</td></tr>}
          </tbody>
        </table></div>
      </section>

      <section className="panel" aria-label="Agents">
        <div className="title-row"><h2>Agents</h2>{!agent && <button className="secondary" onClick={() => setAgent(NEW_AGENT)}>Créer un agent</button>}</div>
        {agent && data && <AgentForm key={agent.id} value={agent} registry={data} busy={busy} onCancel={() => setAgent(null)} onSave={(v) => save("agents", v, () => setAgent(null))} />}
        <div className="table-wrap"><table>
          <thead><tr><th>Agent</th><th>Outils</th><th>Choix du modèle</th><th className="num">Version</th><th>État</th><th /></tr></thead>
          <tbody>{data?.agents.map((a) => <tr key={a.id}><td className="text">{a.name}<small className="sub muted">{a.purpose}</small></td>
            <td className="text">{a.tools.map((t) => data.tools.find((x) => x.code === t)?.label ?? t).join(", ") || "Aucun"}{a.helpers.length > 0 && <small className="sub muted">Consulte : {a.helpers.map((h) => data.agents.find((x) => x.id === h)?.name).join(", ")}</small>}</td>
            <td>{a.model_id ? data.models.find((m) => m.id === a.model_id)?.name : STRATEGIES[a.strategy as "quality"]}</td><td className="num">{a.version}</td><td><State on={a.is_active} /></td>
            <td><button className="link-button" aria-label={`Modifier l'agent ${a.name}`} onClick={() => setAgent(a)}>Modifier</button></td></tr>)}</tbody>
        </table></div>
      </section>

      <section className="panel" aria-label="Consommation du mois">
        <h2>Consommation du mois</h2>
        <div className="table-wrap"><table>
          <thead><tr><th>Entreprise</th><th className="num">Demandes</th><th className="num">Jetons lus</th><th className="num">Jetons écrits</th><th className="num">Coût</th></tr></thead>
          <tbody>
            {data?.tenants.map((t) => <tr key={t.name}><td>{t.name}</td><td className="num">{number(t.runs)}</td><td className="num">{number(t.input_tokens)}</td><td className="num">{number(t.output_tokens)}</td><td className="num">{euros(t.cost)}</td></tr>)}
            {data && !data.tenants.length && <tr><td colSpan={5}>Aucune demande ce mois-ci.</td></tr>}
          </tbody>
        </table></div>
      </section>

      <section className="panel" aria-label="Dernières demandes">
        <h2>Dernières demandes</h2>
        <p className="muted">Le contenu des échanges n'est visible que par la personne qui les a eus.</p>
        <div className="table-wrap"><table>
          <thead><tr><th>Date</th><th>Entreprise</th><th>Agent</th><th>Modèle</th><th className="num">Durée</th><th className="num">Coût</th><th>État</th></tr></thead>
          <tbody>
            {data?.runs.map((r) => <tr key={r.id}><td>{new Date(r.created_at).toLocaleString("fr-FR", { dateStyle: "short", timeStyle: "short" })}{r.scheduled && <small className="sub muted">Planifiée</small>}</td>
              <td>{r.tenant}</td><td>{r.agent}</td><td>{r.model}</td><td className="num">{r.seconds != null && `${number(r.seconds)} s`}</td><td className="num">{euros(r.cost)}</td>
              <td className="text"><span className={`status ${STATUSES[r.status][1]}`}>{STATUSES[r.status][0]}</span>{r.error && <small className="sub">{r.error}</small>}</td></tr>)}
            {data && !data.runs.length && <tr><td colSpan={7}>Aucune demande pour le moment.</td></tr>}
          </tbody>
        </table></div>
      </section>
    </>
  );
}

function useForm<T>({ value, onSave }: FormProps<T>) {
  const [form, setForm] = useState(value);
  return { form, set: (change: Partial<T>) => setForm({ ...form, ...change }), submit: (e: FormEvent) => { e.preventDefault(); onSave(form); } };
}

function ProviderForm(props: FormProps<Provider>) {
  const { form, set, submit } = useForm(props);
  return (
    <form onSubmit={submit} aria-label="Fournisseur">
      <div className="fields">
        <Field label="Nom du fournisseur"><input required minLength={2} maxLength={80} value={form.name} onChange={(e) => set({ name: e.target.value })} /></Field>
        <Field label="Code (nom de sa clé sur le serveur)"><input required pattern="[a-z][a-z0-9_]{1,29}" value={form.code} onChange={(e) => set({ code: e.target.value.toLowerCase() })} /></Field>
        <Field label="Type d'API"><select value={form.protocol} onChange={(e) => set({ protocol: e.target.value })}>{Object.entries(PROTOCOLS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>
        <Field label="Adresse de l'API"><input type="url" required={form.protocol === "openai"} placeholder={form.protocol === "openai" ? "https://…/v1" : "Celle d'Anthropic par défaut"} value={form.base_url} onChange={(e) => set({ base_url: e.target.value })} /></Field>
      </div>
      <label className="check"><input type="checkbox" checked={form.allows_confidential} onChange={(e) => set({ allows_confidential: e.target.checked })} /> Peut recevoir des données confidentielles, si l'entreprise l'accepte aussi</label>
      <label className="check"><input type="checkbox" checked={form.is_active} onChange={(e) => set({ is_active: e.target.checked })} /> Utiliser ce fournisseur</label>
      <Buttons {...props} />
    </form>
  );
}

function ModelForm(props: FormProps<Model> & { providers: Provider[] }) {
  const { form, set, submit } = useForm<Model>(props);
  return (
    <form onSubmit={submit} aria-label="Modèle">
      <div className="fields">
        <Field label="Fournisseur du modèle"><select value={form.provider_id} onChange={(e) => set({ provider_id: e.target.value })}>{props.providers.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></Field>
        <Field label="Usage"><select value={form.purpose} onChange={(e) => set({ purpose: e.target.value as Model["purpose"] })}><option value="chat">Répondre aux questions</option><option value="embedding">Recherche par le sens dans les documents</option></select></Field>
        <Field label="Identifiant chez le fournisseur"><input required maxLength={200} value={form.model} onChange={(e) => set({ model: e.target.value })} /></Field>
        <Field label="Nom affiché"><input required minLength={2} maxLength={80} value={form.name} onChange={(e) => set({ name: e.target.value })} /></Field>
        <Field label="Tarif"><select value={form.is_free ? "free" : "paid"} onChange={(e) => set({ is_free: e.target.value === "free" })}><option value="free">Gratuit</option><option value="paid">Payant</option></select></Field>
        {!form.is_free && <>
          <Field label="Prix d'un million de jetons lus (€)"><input type="number" required min={0} max={10000} step="0.0001" value={form.input_price} onChange={(e) => set({ input_price: Number(e.target.value) })} /></Field>
          <Field label="Prix d'un million de jetons écrits (€)"><input type="number" required min={0} max={10000} step="0.0001" value={form.output_price} onChange={(e) => set({ output_price: Number(e.target.value) })} /></Field>
        </>}
        <Field label="Contexte maximal (jetons)"><input type="number" required min={1000} max={10000000} value={form.context_tokens} onChange={(e) => set({ context_tokens: Number(e.target.value) })} /></Field>
        {form.purpose === "chat" && <Field label="Qualité"><select value={form.quality} onChange={(e) => set({ quality: Number(e.target.value) })}>{Object.entries(QUALITIES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>}
        <Field label="Priorité (1 passe en premier)"><input type="number" required min={1} max={1000} value={form.priority} onChange={(e) => set({ priority: Number(e.target.value) })} /></Field>
        <Field label="Appels par jour au maximum (vide : sans limite)"><input type="number" min={1} max={10000000} value={form.daily_requests ?? ""} onChange={(e) => set({ daily_requests: e.target.value ? Number(e.target.value) : null })} /></Field>
      </div>
      {form.purpose === "embedding" && <>
        <div className="fields">
          <Field label="Texte ajouté avant une question"><input maxLength={500} value={form.query_prefix} onChange={(e) => set({ query_prefix: e.target.value })} /></Field>
          <Field label="Texte ajouté avant un passage"><input maxLength={500} value={form.document_prefix} onChange={(e) => set({ document_prefix: e.target.value })} /></Field>
          <Field label="Proximité minimale (0 à 1)"><input type="number" required min={0} max={1} step="0.001" value={form.min_closeness} onChange={(e) => set({ min_closeness: Number(e.target.value) })} /></Field>
        </div>
        <p className="muted">Certains modèles demandent ces textes : « query: » et « passage: » pour la famille E5, avec une espace à la fin. La proximité minimale écarte ce qui n'a rien à voir : elle dépend du modèle, et l'écran « Qualité de la recherche » d'une entreprise aide à la choisir. Un seul modèle sert à la fois : le premier par priorité. En changer prépare à nouveau tous les documents.</p>
      </>}
      {form.purpose === "chat" && <label className="check"><input type="checkbox" checked={form.supports_tools} onChange={(e) => set({ supports_tools: e.target.checked })} /> Sait utiliser des outils</label>}
      <label className="check"><input type="checkbox" checked={form.is_active} onChange={(e) => set({ is_active: e.target.checked })} /> Utiliser ce modèle</label>
      <Buttons {...props} />
    </form>
  );
}

function AgentForm(props: FormProps<Agent> & { registry: Registry }) {
  const { form, set, submit } = useForm<Agent>(props);
  return (
    <form onSubmit={submit} aria-label="Agent">
      <div className="fields">
        <Field label="Nom de l'agent"><input required minLength={2} maxLength={80} value={form.name} onChange={(e) => set({ name: e.target.value })} /></Field>
        <Field label="Code de l'agent"><input required pattern="[a-z][a-z0-9_]{1,29}" value={form.code} onChange={(e) => set({ code: e.target.value.toLowerCase() })} /></Field>
        <Field label="Rôle, visible par les utilisateurs" wide><input required minLength={5} maxLength={300} value={form.purpose} onChange={(e) => set({ purpose: e.target.value })} /></Field>
        <Field label="Consignes" wide><textarea required minLength={5} maxLength={10000} rows={6} value={form.instructions} onChange={(e) => set({ instructions: e.target.value })} /></Field>
      </div>
      <fieldset className="choices"><legend>Outils</legend>
        {props.registry.tools.map((t) => <label className="check" key={t.code}><input type="checkbox" checked={form.tools.includes(t.code)} onChange={(e) => set({ tools: e.target.checked ? [...form.tools, t.code] : form.tools.filter((x) => x !== t.code) })} /> {t.label}{t.writes && " (avec l'accord de la personne)"}</label>)}
      </fieldset>
      <fieldset className="choices"><legend>Autres agents qu'il peut consulter</legend>
        {props.registry.agents.filter((a) => a.id !== form.id).map((a) => <label className="check" key={a.id}><input type="checkbox" checked={form.helpers.includes(a.id!)} onChange={(e) => set({ helpers: e.target.checked ? [...form.helpers, a.id!] : form.helpers.filter((x) => x !== a.id) })} /> {a.name}{!a.is_active && " (inactif)"}</label>)}
      </fieldset>
      <div className="fields">
        <Field label="Modèle"><select value={form.model_id ?? ""} onChange={(e) => set({ model_id: e.target.value || null })}><option value="">Choix automatique</option>{props.registry.models.filter((m) => m.purpose === "chat").map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}</select></Field>
        {!form.model_id && <Field label="Choix automatique"><select value={form.strategy} onChange={(e) => set({ strategy: e.target.value })}>{Object.entries(STRATEGIES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>}
        <Field label="Qualité minimale"><select value={form.min_quality} onChange={(e) => set({ min_quality: Number(e.target.value) })}>{Object.entries(QUALITIES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></Field>
        <Field label="Étapes par demande"><input type="number" required min={1} max={30} value={form.max_steps} onChange={(e) => set({ max_steps: Number(e.target.value) })} /></Field>
        <Field label="Longueur maximale d'une réponse (jetons)"><input type="number" required min={500} max={64000} value={form.max_output_tokens} onChange={(e) => set({ max_output_tokens: Number(e.target.value) })} /></Field>
      </div>
      <label className="check"><input type="checkbox" checked={form.is_active} onChange={(e) => set({ is_active: e.target.checked })} /> Proposer cet agent aux entreprises</label>
      <Buttons {...props} />
    </form>
  );
}
