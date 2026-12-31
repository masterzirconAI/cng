export type Account = { id: string; code: string; name: string; is_active: boolean };
export type Journal = { id: string; code: string; name: string };
export type Year = {
  id: string; entity_id: string; code: string; starts_on: string; ends_on: string; status: "open" | "closed"; locked_until: string | null;
  drafts: number; posted: number; can_manage: boolean; can_post: boolean;
};
export type Setup = { accounts: Account[]; journals: Journal[]; years: Year[] };
export type EntryLine = { id: string; account: string; account_name: string; debit: number; credit: number; label: string; aux_code: string; aux_name: string; tax_code: string | null; letter: string | null };
export type Entry = {
  id: string; number: number | null; entry_date: string; piece_ref: string; description: string; status: "draft" | "posted"; source_type: string | null;
  journal_id: string; journal: string; lines: EntryLine[];
};
export type BalanceRow = { account_id: string; code: string; name: string; debit: number; credit: number; balance: number };
export type LedgerRow = {
  id: string; entry_date: string; number: number; journal: string; piece_ref: string; label: string; aux_code: string; aux_name: string;
  debit: number; credit: number; letter: string | null; balance: number;
};
const RATES = { "20": "20 %", "10": "10 %", "5.5": "5,5 %", "2.1": "2,1 %" };
const NO_VAT = { E: "Exonérée", AE: "Autoliquidation", K: "Livraison dans l'Union", G: "Export" };
/** What an account needs for the VAT return: a rate, or why a sale has no VAT. */
export const taxChoices = (account: string): Record<string, string> => (/^445(2|71)/.test(account) ? RATES : /^70/.test(account) ? NO_VAT : {});
export type VatReturn = { id: string; starts_on: string; ends_on: string; amounts: Record<string, number>; created_at: string; cancelled: boolean; entry_number: number | null; is_last: boolean };
export type VatReturns = { next_start: string | null; first: boolean; exempt: boolean; items: VatReturn[] };
export type VatPreview = {
  starts_on: string; ends_on: string; amounts: Record<string, number>; accounts: { code: string; name: string; balance: number; lines: number }[];
  without_rate: number; drafts: number; not_imported: number;
};
const amounts = new Intl.NumberFormat("fr-FR", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
export const amount = (n: number) => (n ? amounts.format(n) : "");
export const cents = (n: number) => Math.round(n * 100);

export type StatementRow = { kind: "section" | "line" | "subtotal" | "total"; label: string; gross?: number; depreciation?: number; amount?: number; previous?: number | null };
export type Statements = {
  code: string; starts_on: string; ends_on: string; closed: boolean; drafts: number; has_previous: boolean; waiting: number; unplaced: string[]; balanced: boolean;
  assets: StatementRow[]; liabilities: StatementRow[]; income: StatementRow[];
};
export type BankAccount = { id: string; name: string; iban: string; account: string; starts_on: string; is_active: boolean; last_line: string | null; to_match: number };
export type BankLine = {
  id: string; operation_date: string; label: string; amount: number;
  matches: { entry_id: string; number: number | null; entry_date: string; label: string }[] | null;
  candidates: { id: string; entry_date: string; label: string; piece_ref: string; amount: number }[] | null;
  invoices: { id: string; number: string; name: string; balance: number }[] | null; suggested_account: string | null;
};
export type BankReport = {
  until: string; bank_balance: number | null; ledger_balance: number; gap: number | null; drafts: number;
  entries: { id: string; entry_date: string; label: string; amount: number }[]; lines: { id: string; operation_date: string; label: string; amount: number }[];
};
export type BankRule = { id: string; contains: string; account: string; account_name: string };
