import { createClient } from "@/lib/supabase/server";
import GateForm from "./GateForm";

/**
 * L'écran d'entrée du prototype, à l'identique — sauf que le prénom et le code
 * en clair deviennent un e-mail et un mot de passe.
 */
export default async function Connexion() {
  const supabase = await createClient();
  const { data } = await supabase.rpc("equipe_vide");
  const premierDemarrage = data === true;

  return (
    <div className="gate">
      <div className="gate-in">
        <div className="brand">
          <b style={{ fontSize: 21, letterSpacing: ".06em", color: "#fff" }}>SPYKE</b>
          <i
            style={{
              width: 6,
              height: 6,
              borderRadius: "50%",
              background: "#2F5BEA",
              display: "block",
              alignSelf: "center",
            }}
          />
          <span style={{ fontSize: 12, color: "#8FA6D8" }}>Prospection</span>
        </div>
        <GateForm premierDemarrage={premierDemarrage} />
      </div>
    </div>
  );
}
