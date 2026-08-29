import { cookies } from "next/headers";
import { createServerClient } from "@supabase/ssr";

/**
 * Client côté serveur, porteur de la session de la personne connectée.
 * Toutes ses lectures passent par la RLS : il n'y a pas de chemin privilégié
 * ici, c'est voulu.
 */
export async function createClient() {
  const cookieStore = await cookies();

  return createServerClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    {
      cookies: {
        getAll() {
          return cookieStore.getAll();
        },
        setAll(cookiesToSet) {
          try {
            for (const { name, value, options } of cookiesToSet) {
              cookieStore.set(name, value, options);
            }
          } catch {
            // Appelé depuis un Server Component : le middleware a déjà
            // rafraîchi la session, il n'y a rien à réécrire ici.
          }
        },
      },
    }
  );
}
