export const STATUSES = {
  queued: ["En attente", "info"], running: ["En cours", "info"], done: ["Terminée", ""], failed: ["Échec", "bad"], cancelled: ["Annulée", "neutral"],
} as const;

/** The cost of one question is often below a cent. */
export const euros = (n: number) => Number(n).toLocaleString("fr-FR", { style: "currency", currency: "EUR", maximumFractionDigits: n > 0 && n < 1 ? 4 : 2 });
