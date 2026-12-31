export type Kind = keyof typeof KINDS;
export type StructureField = { code: string; label: string; kind: Kind; required: boolean; options: string[]; structure_id: string | null };
export type Structure = {
  name: string; description: string; fields: StructureField[]; amount_field: string | null; read_access: "author" | "roles" | "everyone"; read_roles: string[]; write_roles: string[]; is_active: boolean;
};
export type SavedStructure = Structure & { id: string; records: number; circuits: number };
export type Role = { id: string; name: string; code: string };

export const KINDS = {
  text: "Texte court", long_text: "Texte long", number: "Nombre", amount: "Montant (€)", date: "Date", boolean: "Oui ou non", choice: "Choix dans une liste", email: "E-mail", person: "Personne de l'entreprise", link: "Lien vers un autre objet",
};
