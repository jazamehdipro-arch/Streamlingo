import { createClient } from "@supabase/supabase-js";

/**
 * Client de service : contourne la RLS. Réservé aux opérations que seul le
 * responsable déclenche et qui touchent aux comptes eux-mêmes — créer l'accès
 * d'un commercial, le lui couper. Chaque appel vérifie d'abord, avec le client
 * de session, que la personne connectée est bien responsable.
 *
 * N'est jamais importé depuis un composant client : la clé ne quitte pas le
 * serveur.
 */
export function createAdminClient() {
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!key) {
    throw new Error(
      "SUPABASE_SERVICE_ROLE_KEY manquante : la gestion de l'équipe est indisponible."
    );
  }
  return createClient(process.env.NEXT_PUBLIC_SUPABASE_URL!, key, {
    auth: { autoRefreshToken: false, persistSession: false },
  });
}
