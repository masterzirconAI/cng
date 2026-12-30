import { supabase } from "./supabase";

const baseUrl = (import.meta.env.VITE_API_URL as string | undefined) || "http://localhost:8000";

export type Tenant = { id: string; legal_name: string; slug: string; status: string; country_code: string };
export type Role = "tenant_admin" | "manager" | "employee" | "finance" | "hr";
export type Membership = { tenant: Tenant; role: Role; membership_status: "invited" | "active" | "suspended" };
export type Me = {
  user: { id: string; email: string | null };
  platform_role: "pilot_admin" | "pilot_support" | "pilot_auditor" | null;
  memberships: Membership[];
};

export async function api<T>(path: string, body?: unknown): Promise<T> {
  const token = (await supabase?.auth.getSession())?.data.session?.access_token;
  const response = await fetch(baseUrl + path, {
    method: body === undefined ? "GET" : "POST",
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${token ?? ""}` },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const data = await response.json().catch(() => ({}));
  if (!response.ok) throw new Error(typeof data.detail === "string" ? data.detail : `Erreur du serveur (${response.status})`);
  return data as T;
}

export const message = (error: unknown) => (error instanceof Error ? error.message : "Une erreur est survenue");
