export type Account = { id: string; code: string; name: string; is_active: boolean };
export type Journal = { id: string; code: string; name: string };
export type Year = {
  id: string; entity_id: string; code: string; starts_on: string; ends_on: string; status: "open" | "closed"; locked_until: string | null;
  drafts: number; posted: number; can_manage: boolean; can_post: boolean;
};
export type Setup = { accounts: Account[]; journals: Journal[]; years: Year[] };
export type EntryLine = { id: string; account: string; account_name: string; debit: number; credit: number; label: string; aux_code: string; aux_name: string; letter: string | null };
export type Entry = {
  id: string; number: number | null; entry_date: string; piece_ref: string; description: string; status: "draft" | "posted"; source_type: string | null;
  journal_id: string; journal: string; lines: EntryLine[];
};
export type BalanceRow = { account_id: string; code: string; name: string; debit: number; credit: number; balance: number };
export type LedgerRow = {
  id: string; entry_date: string; number: number; journal: string; piece_ref: string; label: string; aux_code: string; aux_name: string;
  debit: number; credit: number; letter: string | null; balance: number;
};
const amounts = new Intl.NumberFormat("fr-FR", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
export const amount = (n: number) => (n ? amounts.format(n) : "");
export const cents = (n: number) => Math.round(n * 100);
