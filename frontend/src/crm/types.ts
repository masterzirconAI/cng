import type { Document, DocumentRow } from "../billing/types";

export type Stage = "qualification" | "proposal" | "negotiation" | "won" | "lost";
export type Choice = { id: string; name: string; city: string; archived: boolean };
export type Person = { id: string; email: string };
export type Choices = { customers: Choice[]; owners: Person[] };
export type Opportunity = {
  id: string; entity_id: string; customer_id: string; customer: string; name: string; stage: Stage; expected_value: number; probability: number; expected_close: string | null;
  owner_user_id: string | null; owner: string | null; lost_reason: string; notes: string; closed_at: string | null; can_manage: boolean; can_quote: boolean;
  quotes: { id: string; number: string | null; status: DocumentRow["status"]; total_ht: number }[];
};
export type Lead = {
  id: string; company_name: string; contact_name: string; email: string; phone: string; source: string; notes: string; status: "new" | "contacted" | "converted" | "lost";
  owner_user_id: string | null; owner: string | null; customer_id: string | null; created_at: string;
};
export type ActivityKind = "call" | "email" | "meeting" | "task" | "note";
export type Activity = {
  id: string; kind: ActivityKind; subject: string; notes: string; due_on: string; done_at: string | null; customer_id: string | null; lead_id: string | null; opportunity_id: string | null;
  assigned_to: string | null; assignee: string | null; about: string; opportunity: string | null; is_late: boolean; is_mine: boolean;
};
export type Contact = { id: string; first_name: string; last_name: string; job_title: string; email: string; phone: string; notes: string; is_active: boolean };
export type CustomerCard = {
  id: string; name: string; email: string; phone: string; address: string; postal_code: string; city: string; siren: string; can_manage: boolean;
  contacts: Contact[]; opportunities: Opportunity[]; activities: Activity[];
  documents: Pick<Document, "id" | "kind" | "status" | "number" | "issue_date" | "total_ht" | "total_ttc">[];
};

export const STAGES: Record<Stage, [label: string, tone: string, probability: number]> = {
  qualification: ["À qualifier", "neutral", 20], proposal: ["Proposition", "info", 40], negotiation: ["Négociation", "info", 70], won: ["Gagnée", "good", 100], lost: ["Perdue", "bad", 0],
};
export const LEAD_STATUSES: Record<Lead["status"], [label: string, tone: string]> = {
  new: ["Nouveau", "info"], contacted: ["Contacté", "info"], converted: ["Devenu client", "good"], lost: ["Sans suite", "neutral"],
};
export const ACTIVITY_KINDS: Record<ActivityKind, string> = { call: "Appel", email: "E-mail", meeting: "Rendez-vous", task: "Tâche", note: "Note" };
