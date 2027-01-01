export type Profile = {
  legal_name: string; legal_form: string; share_capital: string; siren: string; rcs: string; vat_number: string;
  address: string; postal_code: string; city: string; country_code: string; email: string; phone: string; iban: string;
  einvoice_address: string; vat_exempt: boolean; vat_exempt_note: string; vat_on_debits: boolean; payment_terms_days: number; late_penalty: string;
};
export type CustomerInput = {
  kind: "company" | "individual"; name: string; email: string; phone: string; siren: string; vat_number: string;
  address: string; postal_code: string; city: string; country_code: string; delivery_address: string; einvoice_address: string;
  payment_terms_days: number | null; archived: boolean;
};
export type Customer = CustomerInput & { id: string };
export type ItemKind = "goods" | "service";
export type ProductInput = { name: string; item_kind: ItemKind; unit: string; unit_price: number | string; vat_rate: number; stock_item_id: string | null; archived: boolean };
export type Product = ProductInput & { id: string };
export type Line = {
  description: string; item_kind: ItemKind; quantity: number | string; unit: string;
  unit_price: number | string; discount_percent: number | string; vat_rate: number; product_id: string | null;
};
export type Kind = "quote" | "invoice" | "credit_note";
export type Status = "draft" | "issued" | "accepted" | "refused";
export type PaymentStatus = "unpaid" | "partial" | "overdue" | "settled" | "to_refund" | null;
export type DocumentRow = {
  id: string; entity_id: string; kind: Kind; status: Status; number: string | null; customer_name: string; source_number: string | null;
  issue_date: string | null; due_date: string | null; total_ht: number; total_ttc: number; balance: number; payment_status: PaymentStatus;
};
export type Payment = { id: string; amount: number; paid_on: string; method: string; reference: string; voided_at: string | null };
export type Document = DocumentRow & {
  customer_id: string; source_id: string | null; service_date: string | null; purchase_order: string; vat_category: string; vat_note: string; einvoice_obstacle: string | null; notes: string;
  total_vat: number; paid: number; credited: number; vat_breakdown: { rate: number; base: number; vat: number }[];
  lines: (Line & { id: string; total_ht: number })[]; payments: Payment[];
  related: { id: string; kind: Kind; status: Status; number: string | null; total_ttc: number }[];
};

export const VAT_RATES = [20, 10, 5.5, 2.1, 0];
/** Reasons of the lines without VAT, with the note usually written on the invoice. */
export const NO_VAT: Record<string, [label: string, note: string]> = {
  E: ["Exonération prévue par la loi", ""], AE: ["Autoliquidation par le client", "Autoliquidation"],
  K: ["Livraison dans l'Union européenne", "Exonération de TVA, art. 262 ter I du CGI"], G: ["Exportation hors de l'Union européenne", "Exonération de TVA, art. 262 I du CGI"],
};
export const KINDS: Record<Kind, string> = { quote: "Devis", invoice: "Facture", credit_note: "Avoir" };
export const METHODS: Record<string, string> = {
  transfer: "Virement", card: "Carte", check: "Chèque", cash: "Espèces", direct_debit: "Prélèvement", other: "Autre",
};

export const MAIL_STATES = { queued: ["En attente", "info"], sending: ["En cours", "info"], sent: ["Envoyé", "good"], failed: ["Échec", "bad"], cancelled: ["Annulé", "neutral"] } as const;
export const moment = (value: string) => new Date(value).toLocaleString("fr-FR", { dateStyle: "short", timeStyle: "short" });

const euro = new Intl.NumberFormat("fr-FR", { style: "currency", currency: "EUR" });
export const money = (value: number) => euro.format(value);
export const day = (value: string | null) => (value ? value.split("-").reverse().join("/") : "—");
export const percent = (value: number | string) => `${Number(value).toLocaleString("fr-FR")} %`;
/** Accepts the French decimal comma. */
export const decimal = (value: number | string) => String(value).replace(/\s/g, "").replace(",", ".");

export function statusLabel(d: Pick<DocumentRow, "kind" | "status" | "payment_status">): [label: string, tone: string] {
  if (d.status === "draft") return ["Brouillon", "neutral"];
  if (d.status === "accepted") return ["Accepté", "good"];
  if (d.status === "refused") return ["Refusé", "bad"];
  switch (d.payment_status) {
    case "unpaid": return ["À payer", "info"];
    case "partial": return ["Payée en partie", "info"];
    case "overdue": return ["En retard", "bad"];
    case "settled": return ["Soldée", "good"];
    case "to_refund": return ["À rembourser", "bad"];
    default: return ["Émis", "info"];
  }
}
