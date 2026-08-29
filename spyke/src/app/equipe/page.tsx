import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
import { currentProfile } from "@/lib/auth";
import type { Profile } from "@/lib/types";
import TeamPanel from "./TeamPanel";

/** Écran Réglages › L'équipe. Réservé au responsable. */
export default async function Equipe() {
  const moi = await currentProfile();
  if (!moi) redirect("/connexion");
  if (moi.role !== "admin") redirect("/");

  const supabase = await createClient();
  const { data } = await supabase
    .from("profiles")
    .select("*")
    .order("created_at")
    .returns<Profile[]>();

  return (
    <>
      <div className="top">
        <div className="brand">
          <b>SPYKE</b>
          <i />
          <span>Prospection</span>
        </div>
        <div className="tabs" role="tablist">
          <button role="tab" aria-selected="true">
            Réglages
          </button>
        </div>
      </div>
      <div className="wrap">
        <TeamPanel moi={moi} equipe={data ?? []} />
      </div>
    </>
  );
}
