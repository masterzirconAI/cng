import type { MAIL_STATES } from "../billing/types";

export type Supplier = {
  id: string; code: string; name: string; email: string; phone: string; siren: string; vat_number: string; iban: string; address: string;
  postal_code: string; city: string; country_code: string; payment_terms_days: number; vat_on_payment: boolean; is_active: boolean;
};
export type OrderStatus = "draft" | "submitted" | "approved" | "rejected" | "ordered" | "partially_received" | "received" | "cancelled";
export type OrderRow = {
  id: string; entity_id: string; number: string; supplier_id: string; supplier: string; order_date: string; expected_date: string | null; total_ht: number; total: number;
  status: OrderStatus; can_decide: boolean;
};
export type OrderLine = { product_id: string | null; description: string; quantity: number | string; unit: string; unit_price: number | string; vat_rate: number };
export type Order = OrderRow & {
  notes: string; decision_comment: string; created_by: string | null; decided_by: string | null; can_manage: boolean; can_receive: boolean;
  lines: (OrderLine & { id: string; received_quantity: number; quantity: number })[];
  receipts: { id: string; received_on: string; reference: string; warehouse: string | null; created_by: string | null; lines: { description: string; quantity: number; unit: string }[] }[];
  invoices: { id: string; number: string; total: number; status: string; kind: string }[];
  supplier_email: string; company: string | null; mails: { id: string; recipient: string; status: keyof typeof MAIL_STATES; created_at: string; sent_at: string | null }[];
};
export type StockItem = {
  id: string; sku: string; name: string; unit: string; min_quantity: number; is_active: boolean; quantity: number; value: number; is_low: boolean;
  supplier_id: string | null; order_quantity: number; on_order: number;
  stock: { warehouse_id: string; quantity: number; average_cost: number }[];
};
export type Warehouse = { id: string; entity_id: string; code: string; name: string; is_active: boolean; can_manage: boolean; can_order: boolean };
export type Stock = { warehouses: Warehouse[]; products: StockItem[] };

export const ORDER_STATUSES: Record<OrderStatus, [label: string, tone: string]> = {
  draft: ["Brouillon", "neutral"], submitted: ["À valider", "info"], approved: ["Validée", "good"], rejected: ["Refusée", "bad"], ordered: ["Commandée", "info"],
  partially_received: ["Reçue en partie", "info"], received: ["Reçue", "good"], cancelled: ["Annulée", "neutral"],
};
export const quantity = (n: number, unit = "") => `${n.toLocaleString("fr-FR", { maximumFractionDigits: 3 })} ${unit}`.trim();
export const today = () => new Intl.DateTimeFormat("sv-SE").format(new Date());
