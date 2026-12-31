import { day, money } from "../billing/types";

export type Type = "text" | "date" | "month" | "money" | "number" | "integer";
export type Value = string | number | null;

export const isNumber = (type: Type) => ["money", "number", "integer"].includes(type);
export function show(value: Value, type: Type) {
  if (value === null || value === "") return "—";
  if (type === "money") return money(Number(value));
  if (isNumber(type)) return Number(value).toLocaleString("fr-FR");
  if (type === "date") return day(String(value));
  return type === "month" ? new Date(`${value}-01T12:00:00`).toLocaleDateString("fr-FR", { month: "long", year: "numeric" }) : String(value);
}
