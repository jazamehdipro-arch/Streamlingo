/** Types de la base — reflet de supabase/migrations. */

export type Role = "admin" | "commercial";
export type Prio = "A" | "B";
export type Statut =
  | "a_appeler"
  | "rappeler"
  | "chaud"
  | "tiede"
  | "rdv"
  | "no_show"
  | "refus"
  | "injoignable";

export type Profile = {
  id: string;
  nom: string;
  role: Role;
  actif: boolean;
  created_at: string;
};

/** Libellés du prototype, à l'identique. */
export const STATUS_LABEL: Record<Statut, string> = {
  a_appeler: "À appeler",
  rappeler: "À rappeler",
  chaud: "Chaud",
  tiede: "Tiède",
  rdv: "RDV calé",
  no_show: "Ne s'est pas présenté",
  refus: "Pas intéressé",
  injoignable: "Injoignable",
};
