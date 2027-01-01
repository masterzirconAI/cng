import { useEffect, useState } from "react";
import { baseUrl } from "../lib/api";
import { endpoints, jsonSchema, resolve, sample, typeName, type Contract, type Endpoint, type Schema } from "../lib/openapi";

const EXAMPLES: Record<string, string> = {
  cURL: `# 1. Exchange the API key for an access token
TOKEN=$(curl -s '${baseUrl}/api/v1/token' -H 'Content-Type: application/json' \\
  -d "{\\"api_key\\": \\"$CNG_API_KEY\\"}" | jq -r .access_token)

# 2. Call the API
curl '${baseUrl}/api/v1/me' -H "Authorization: Bearer $TOKEN"`,
  Python: `import os, httpx

api = httpx.Client(base_url="${baseUrl}")
token = api.post("/api/v1/token", json={"api_key": os.environ["CNG_API_KEY"]}).raise_for_status().json()

api.headers["Authorization"] = f"Bearer {token['access_token']}"
print(api.get("/api/v1/me").raise_for_status().json())`,
  TypeScript: `const token = await fetch("${baseUrl}/api/v1/token", {
  method: "POST",
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify({ api_key: process.env.CNG_API_KEY }),
}).then((r) => r.json());

const response = await fetch("${baseUrl}/api/v1/me", {
  headers: { Authorization: \`Bearer \${token.access_token}\` },
});
console.log(await response.json());`,
  "C#": `using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;

using var http = new HttpClient { BaseAddress = new Uri("${baseUrl}") };

var answer = await http.PostAsJsonAsync("/api/v1/token", new { api_key = Environment.GetEnvironmentVariable("CNG_API_KEY") });
answer.EnsureSuccessStatusCode();
var token = await answer.Content.ReadFromJsonAsync<JsonElement>();

http.DefaultRequestHeaders.Authorization =
    new AuthenticationHeaderValue("Bearer", token.GetProperty("access_token").GetString());
Console.WriteLine(await http.GetStringAsync("/api/v1/me"));`,
};

const LAYERS = [
  ["Clients", "Web application, scripts and integrations"],
  ["CNG API (FastAPI)", "Access token check, permissions, licensed modules, validation, request id"],
  ["Business rules (PostgreSQL functions)", "Rights checked again, transactions, numbering, audit log"],
  ["Data (Supabase)", "Isolation by company and legal entity with Row Level Security"],
];

const CHANGELOG = [
  ["0.32.0", "A help page in the console, with one chapter for each page of the menu. Lists of more than 1,000 customers, products or companies are complete."],
  ["0.31.0", "Fixed assets with their depreciation and disposal, allocation of the result of a closed year, and custom reports sent by e-mail on their dates."],
  ["0.30.0", "Opportunities won when their quote is accepted, possible duplicates shown, projects with their income, costs and margin, and projects that can be copied."],
  ["0.29.0", "Expenses with their VAT, mileage paid at the official scale, a calendar of absences, approvals handed over during an absence, contracts signed at the end of the electronic signature."],
  ["0.28.0", "Supplier credit notes, payments by parts that can be cancelled, purchase orders as PDF sent by e-mail, low stock alerts, orders prepared for items running low, stock that leaves when an invoice is issued."],
  ["0.27.0", "Customers, products, suppliers, stock items, employees and leads loaded from CSV and Excel files. Excel exports. Search across the data of a company. Name and telephone of each person."],
  ["0.26.0", "Structures defined by each company, their records and approval circuits, prepared from a description by AI agents. Search of documents by words and meaning, numbered sources in the answers. Export of all the data of a company, limits for each address, smaller requests, agents that work at the same time."],
  ["0.25.0", "Reports built by users, search of documents by meaning, AI agents that consult other agents."],
  ["0.24.0", "Retention rules and permanent deletion of documents, antivirus, S3 and Azure storage, backups."],
  ["0.23.0", "Leave earned every month, and electronic signature of PDF documents by people with or without an account."],
  ["0.22.0", "VAT returns, balance sheet and income statement, bank statements and their reconciliation."],
  ["0.21.0", "Invoices sent by e-mail, automatic reminders, Factur-X invoices and reading of received electronic invoices."],
  ["0.20.0", "Two-factor authentication, optional or required by the Pilot or by a company, and security headers."],
  ["0.19.0", "Approval circuits for purchase orders, supplier invoices, expenses and leave."],
  ["0.18.0", "AI agents: providers, models and budgets for the Pilot; questions, proposals to approve and schedules for each person."],
  ["0.17.0", "Settings of the platform and of each company, packages and licences. Documents shared with colleagues and guests, comments and approvals."],
  ["0.16.0", "Payroll preparation: elements of the month, approval, CSV export and payslips."],
  ["0.15.0", "Notifications of the caller, with e-mail for what stays unread."],
  ["0.14.0", "Employment contracts, with the signed file, and salary history."],
  ["0.13.0", "API keys for integrations, exchanged for a one hour token. Limit of requests per minute and usage figures."],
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
          <li>Ask a company administrator to create an API key in Administration, API. The key has its own roles and an end date, and is shown only once.</li>
          <li>Exchange the key for an access token. The token carries the rights of the key and lasts for <code>expires_in</code> seconds: then ask for a new one.</li>
          <li>Call <code>/api/v1/me</code> to list your companies, legal entities and permissions.</li>
        </ol>
        <p className="muted">Keep the key on a server, never in a web page or a mobile application. Too many requests in a minute get a <code>429</code> answer: wait for the number of seconds given in <code>Retry-After</code>.</p>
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
