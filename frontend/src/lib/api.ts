import { supabase } from "./supabase";

export const baseUrl = (import.meta.env.VITE_API_URL as string | undefined) ?? "http://localhost:8000";

export type Tenant = { id: string; legal_name: string; slug: string; status: string; country_code: string };
export type EntityAccess = { id: string; code: string; name: string; is_active: boolean; permissions: string[] };
/** Permissions for the whole company, and for each legal entity the user has access to. */
export type Access = { permissions: string[]; entities: EntityAccess[] };
export type Membership = { tenant: Tenant; access: Access | null; membership_status: "invited" | "active" | "suspended" | "revoked"; features: string[]; needs_two_factor: boolean };
export type Me = {
  user: { id: string; email: string | null; full_name: string | null; phone: string | null };
  is_operator: boolean;
  operator_needs_two_factor: boolean;
  memberships: Membership[];
};

async function send(path: string, method: string, body?: unknown): Promise<Response> {
  const token = (await supabase?.auth.getSession())?.data.session?.access_token;
  const response = await fetch(baseUrl + path, {
    method,
    // The browser sets the content type of a form itself, with its boundary.
    headers: { ...(body instanceof FormData ? {} : { "Content-Type": "application/json" }), Authorization: `Bearer ${token ?? ""}` },
    body: body === undefined || body instanceof FormData ? body : JSON.stringify(body),
  }).catch(() => {
    throw new Error("Le serveur ne répond pas. Vérifiez votre connexion.");
  });
  if (response.ok) return response;
  const { detail } = await response.json().catch(() => ({ detail: null }));
  if (typeof detail === "string") throw new Error(detail);
  // Validation errors: [{ loc: ["body", "siren"], msg: "Value error, …" }]
  if (Array.isArray(detail)) throw new Error(detail.map((d) => `${d.loc.slice(1).join(" > ")} : ${d.msg.replace("Value error, ", "")}`).join("\n"));
  throw new Error(`Erreur du serveur (${response.status})`);
}

type Method = "GET" | "POST" | "PUT" | "DELETE";

export async function api<T = void>(path: string, body?: unknown, method: Method = body === undefined ? "GET" : "POST"): Promise<T> {
  const response = await send(path, method, body);
  return (response.status === 204 ? undefined : await response.json()) as T;
}

/** Without a name, uses the one given by the server. Gives back the header `X-Next`, for what comes by parts. */
export async function download(path: string, name?: string, body?: unknown): Promise<string | null> {
  const response = await send(path, body ? "POST" : "GET", body);
  const filename = name ?? /filename=([\w.-]+)/.exec(response.headers.get("Content-Disposition") ?? "")?.[1] ?? "export";
  const url = URL.createObjectURL(await response.blob());
  const link = document.createElement("a");
  link.href = url;
  link.download = filename;
  link.click();
  setTimeout(() => URL.revokeObjectURL(url), 10_000);
  return response.headers.get("X-Next");
}

export const message = (error: unknown) => (error instanceof Error ? error.message : "Une erreur est survenue");
