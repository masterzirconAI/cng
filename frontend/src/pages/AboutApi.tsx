import { useEffect, useState } from "react";
import { baseUrl } from "../lib/api";
import { endpoints, jsonSchema, resolve, sample, typeName, type Contract, type Endpoint, type Schema } from "../lib/openapi";

const AUTH_URL = `${(import.meta.env.VITE_SUPABASE_URL as string | undefined) ?? "https://<project>.supabase.co"}/auth/v1/token?grant_type=password`;

const EXAMPLES: Record<string, string> = {
  cURL: `# 1. Sign in (the publishable key is the one used by the web application)
TOKEN=$(curl -s '${AUTH_URL}' \\
  -H "apikey: $CNG_PUBLISHABLE_KEY" -H 'Content-Type: application/json' \\
  -d "{\\"email\\": \\"$CNG_EMAIL\\", \\"password\\": \\"$CNG_PASSWORD\\"}" | jq -r .access_token)

# 2. Call the API
curl '${baseUrl}/api/v1/me' -H "Authorization: Bearer $TOKEN"`,
  Python: `import os, httpx

session = httpx.post("${AUTH_URL}",
    headers={"apikey": os.environ["CNG_PUBLISHABLE_KEY"]},
    json={"email": os.environ["CNG_EMAIL"], "password": os.environ["CNG_PASSWORD"]}).raise_for_status().json()

api = httpx.Client(base_url="${baseUrl}", headers={"Authorization": f"Bearer {session['access_token']}"})
print(api.get("/api/v1/me").raise_for_status().json())`,
  TypeScript: `const { CNG_PUBLISHABLE_KEY, CNG_EMAIL, CNG_PASSWORD } = process.env;

const session = await fetch("${AUTH_URL}", {
  method: "POST",
  headers: { apikey: CNG_PUBLISHABLE_KEY!, "Content-Type": "application/json" },
  body: JSON.stringify({ email: CNG_EMAIL, password: CNG_PASSWORD }),
}).then((r) => r.json());

const response = await fetch("${baseUrl}/api/v1/me", {
  headers: { Authorization: \`Bearer \${session.access_token}\` },
});
console.log(await response.json());`,
  "C#": `using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;

string Env(string name) => Environment.GetEnvironmentVariable(name)!;
using var http = new HttpClient();

var signIn = new HttpRequestMessage(HttpMethod.Post, "${AUTH_URL}")
{
    Content = JsonContent.Create(new { email = Env("CNG_EMAIL"), password = Env("CNG_PASSWORD") })
};
signIn.Headers.Add("apikey", Env("CNG_PUBLISHABLE_KEY"));
var session = await (await http.SendAsync(signIn)).Content.ReadFromJsonAsync<JsonElement>();

http.DefaultRequestHeaders.Authorization =
    new AuthenticationHeaderValue("Bearer", session.GetProperty("access_token").GetString());
Console.WriteLine(await http.GetStringAsync("${baseUrl}/api/v1/me"));`,
};

const LAYERS = [
  ["Clients", "Web application, scripts and integrations"],
  ["CNG API (FastAPI)", "Access token check, permissions, licensed modules, validation, request id"],
  ["Business rules (PostgreSQL functions)", "Rights checked again, transactions, numbering, audit log"],
  ["Data (Supabase)", "Isolation by company and legal entity with Row Level Security"],
];

const CHANGELOG = [
  ["0.12.0", "Automatic reading of documents: text search, invoice fields, human review, and supplier invoices filled in from their file."],
  ["0.11.0", "Reports on every module, on screen and as CSV."],
  ["0.10.0", "CRM (leads, contacts, opportunities, activities, quotes from an opportunity) and projects (tasks, milestones, team, time charged from timesheets)."],
  ["0.9.0", "General ledger: chart of accounts, entries, imports from other modules, matching, closing and FEC export."],
  ["0.8.0", "Suppliers, purchase orders, receipts, supplier invoices and stock."],
  ["0.7.0", "Employees, departments, leave, timesheets and expenses with receipts."],
  ["0.6.0", "Central document storage: upload, versions, download, archive and integrity check."],
  ["0.5.0", "Endpoints moved from /v1 to /api/v1. Single error format, request ids, OpenAPI contract with required permissions."],
  ["0.4.0", "Legal entities, several roles per member, custom roles. Billing documents belong to an entity."],
];

export function AboutApi() {
  const [contract, setContract] = useState<Contract | null>(null);
  const [failed, setFailed] = useState(false);
  const [search, setSearch] = useState("");
  const [domain, setDomain] = useState("");
  const [language, setLanguage] = useState("cURL");

  useEffect(() => {
    document.title = "CNG API";
    fetch(`${baseUrl}/openapi.json`).then((r) => (r.ok ? r.json() : Promise.reject())).then(setContract).catch(() => setFailed(true));
  }, []);

  const all = contract ? endpoints(contract) : [];
  const words = search.toLowerCase().split(/\s+/).filter(Boolean);
  const shown = all.filter((e) => (!domain || e.domain === domain)
    && words.every((w) => `${e.method} ${e.path} ${e.summary} ${e.domain} ${e["x-permission"] ?? ""}`.toLowerCase().includes(w)));

  return (
    <main className="portal" lang="en">
      <header className="title-row">
        <h1>CNG API</h1>
        <a href="/">Back to CNG</a>
      </header>
      <p>Everything the CNG web application does goes through this REST API, so an integration has the same features, rules and rights as a user.
        It exchanges JSON and is versioned in the path, currently <code>/api/v1</code>.</p>

      <section className="panel">
        <h2>Architecture</h2>
        <ol className="layers">{LAYERS.map(([name, role]) => <li key={name}><b>{name}</b><span>{role}</span></li>)}</ol>
      </section>

      <section className="panel">
        <h2>Quick start</h2>
        <ol>
          <li>Ask a company administrator to invite you to CNG, then choose your password.</li>
          <li>Sign in to get an access token. It is valid for a limited time and carries your own rights.</li>
          <li>Call <code>/api/v1/me</code> to list your companies, legal entities and permissions.</li>
        </ol>
        <p className="muted">API keys for unattended integrations are not available yet.</p>
        <div className="tabs" role="group" aria-label="Language">{Object.keys(EXAMPLES).map((l) => <button key={l} className={l === language ? "active" : ""} aria-pressed={l === language} onClick={() => setLanguage(l)}>{l}</button>)}</div>
        <pre tabIndex={0}>{EXAMPLES[language]}</pre>
      </section>

      <section className="panel">
        <h2>Errors</h2>
        <p>Every error has the same shape. Give the <code>request_id</code> to support: it identifies the call in the logs and in the audit log.</p>
        <pre tabIndex={0}>{JSON.stringify({ detail: "Accès refusé.", code: "forbidden", request_id: "5f0c…" }, null, 2)}</pre>
        <p className="muted">Messages for users are in French. Rely on the HTTP status and on <code>code</code>. For an invalid request, <code>detail</code> can be the list of invalid fields.</p>
      </section>

      <section className="panel">
        <h2>API catalog</h2>
        <p className="muted">Read live from the running API{contract && `, version ${contract.info.version}`}.</p>
        <p className="links">
          <a href={`${baseUrl}/docs`}>Swagger UI</a><a href={`${baseUrl}/redoc`}>ReDoc</a>
          <a href={`${baseUrl}/openapi.json`}>OpenAPI JSON</a><a href={`${baseUrl}/openapi.yaml`}>OpenAPI YAML</a>
        </p>
        {failed && <div className="error banner" role="alert">The API cannot be reached, so the catalog is unavailable.</div>}
        {contract && <>
          <div className="filters">
            <input type="search" aria-label="Search endpoints" placeholder="Search endpoints" value={search} onChange={(e) => setSearch(e.target.value)} />
            <select aria-label="Business domain" value={domain} onChange={(e) => setDomain(e.target.value)}>
              <option value="">All domains</option>
              {[...new Set(all.map((e) => e.domain))].map((d) => <option key={d}>{d}</option>)}
            </select>
            <span role="status">{shown.length} endpoint{shown.length === 1 ? "" : "s"}</span>
          </div>
          {shown.map((e) => <EndpointDetails key={e.id} contract={contract} endpoint={e} />)}
        </>}
      </section>

      <section className="panel">
        <h2>Changelog</h2>
        <dl className="changelog">{CHANGELOG.map(([version, text]) => <div key={version}><dt>{version}</dt><dd>{text}</dd></div>)}</dl>
      </section>
    </main>
  );
}

function Fields({ contract, schema }: { contract: Contract; schema: Schema }) {
  const s = resolve(contract, schema);
  if (!s.properties) return <p>{typeName(contract, schema)}</p>;
  return (
    <div className="table-wrap"><table>
      <thead><tr><th>Field</th><th>Type</th><th>Required</th></tr></thead>
      <tbody>{Object.entries(s.properties).map(([name, field]) => (
        <tr key={name}><td><code>{name}</code></td><td>{typeName(contract, field)}</td><td>{s.required?.includes(name) ? "Yes" : "No"}</td></tr>
      ))}</tbody>
    </table></div>
  );
}

function EndpointDetails({ contract, endpoint: e }: { contract: Contract; endpoint: Endpoint }) {
  const body = jsonSchema(e.requestBody);
  return (
    <details className="endpoint">
      <summary><b className={`method ${e.method.toLowerCase()}`}>{e.method}</b> <code>{e.path}</code> <span>{e.summary}</span>{e.deprecated && <em> Deprecated</em>}</summary>
      {e.description && <p>{e.description}</p>}
      <dl className="facts">
        <div><dt>Domain</dt><dd>{e.domain}</dd></div>
        <div><dt>Authentication</dt><dd>{e.security ? "Bearer token" : "None"}</dd></div>
        {e["x-permission"] && <div><dt>Permission</dt><dd>{e["x-permission"]}</dd></div>}
        {e["x-feature"] && <div><dt>Licensed module</dt><dd>{e["x-feature"]}</dd></div>}
      </dl>
      {!!e.parameters?.length && <>
        <h3>Parameters</h3>
        <div className="table-wrap"><table>
          <thead><tr><th>Name</th><th>In</th><th>Type</th><th>Required</th></tr></thead>
          <tbody>{e.parameters.map((p) => <tr key={p.name}><td><code>{p.name}</code></td><td>{p.in}</td><td>{typeName(contract, p.schema)}</td><td>{p.required ? "Yes" : "No"}</td></tr>)}</tbody>
        </table></div>
      </>}
      {body && <>
        <h3>Request body</h3>
        <Fields contract={contract} schema={body} />
        <h3>Example body</h3>
        <p className="muted">Generated from the schema, with placeholder values.</p>
        <pre tabIndex={0}>{JSON.stringify(sample(contract, body), null, 2)}</pre>
      </>}
      <h3>Responses</h3>
      <div className="table-wrap"><table>
        <thead><tr><th>Status</th><th>Meaning</th></tr></thead>
        <tbody>{Object.entries(e.responses).map(([status, r]) => <tr key={status}><td>{status}</td><td>{r.description}</td></tr>)}</tbody>
      </table></div>
    </details>
  );
}
