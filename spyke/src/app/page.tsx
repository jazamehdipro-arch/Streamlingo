import { redirect } from "next/navigation";
import { currentProfile } from "@/lib/auth";

/**
 * La file d'appel arrive à l'étape 3 du portage. En attendant, le responsable
 * atterrit sur la gestion de l'équipe, et un commercial sur un écran d'attente.
 */
export default async function Accueil() {
  const moi = await currentProfile();
  if (!moi) redirect("/connexion");
  if (moi.role === "admin") redirect("/equipe");

  return (
    <>
      <div className="top">
        <div className="brand">
          <b>SPYKE</b>
          <i />
          <span>Prospection</span>
          <span className="who">
            <b>{moi.nom}</b>
          </span>
        </div>
      </div>
      <div className="wrap">
        <div className="empty">
          <b>Bonjour {moi.nom}</b>
          <p>
            Ton accès est en place. La file d&apos;appel arrive à la prochaine
            étape du déploiement.
          </p>
        </div>
      </div>
    </>
  );
}
