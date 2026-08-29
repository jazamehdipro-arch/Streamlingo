# Spyke Prospection — schéma et policies, à valider

Étape 1 de l'ordre de travail du brief : le schéma Supabase, la RLS, et les
tests de sécurité des règles. Les décisions de business sont prises (§7) ;
l'interface vient ensuite.

Tout ce qui suit est appliqué et testé sur PostgreSQL 16 : les sept migrations
passent, et les 62 tests de sécurité passent (`supabase/tests/rls_test.sql`).

---

## 1. Les tables

| Table | Rôle | Écriture |
|---|---|---|
| `profiles` | prénom, rôle (`admin` / `commercial`), actif | admin ; chacun son prénom |
| `leads` | la fiche prospect, son statut, son propriétaire | admin ; commercial sur ses fiches et le vivier |
| `activities` | l'historique daté et signé | ajout seul, signé par le serveur |
| `deals` | l'argent : audit, projet, abonnement, versé | **admin uniquement** |
| `availability` | la grille hebdomadaire du responsable | admin |
| `settings` | clé/valeur (date de dernier export) | admin |
| `rgpd_erasures` | registre des effacements | admin |

Les huit statuts du prototype sont conservés à l'identique, en type énuméré :
`a_appeler`, `rappeler`, `chaud`, `tiede`, `rdv`, `no_show`, `refus`,
`injoignable`.

Trois écarts par rapport au schéma proposé dans le brief, chacun pour une
raison précise — ce sont les trois premiers points à valider.

### a. `honore` passe de `deals` à `leads.rdv_honore`

Le brief demande deux choses incompatibles : « le commercial ne peut rien
écrire dans `deals` », et le prototype lui fait pourtant cliquer
« Rendez-vous honoré » / « Client absent », ce qui écrit `deal.honore`.

La présence au rendez-vous n'est pas un montant, c'est un résultat d'appel.
Elle vit donc sur `leads` avec le reste du travail du commercial, et `deals`
reste intégralement fermé en écriture. Le taux de présence et le tunnel se
calculent pareil.

### b. `leads` gagne `lease_by` / `lease_until`

Le critère d'acceptation 2 — « deux commerciaux connectés en même temps ne
voient jamais la même fiche » — **n'est pas vrai dans le prototype**. Le vivier
commun est servi à tout le monde dans le même ordre : deux commerciaux qui
ouvrent la file au même moment tombent sur la même fiche et appellent le même
cabinet.

Le correctif est une réservation courte : la fiche servie est prêtée
20 minutes à celui qui l'a demandée, et un `for update skip locked` écarte les
demandes simultanées. Un bail ne s'approprie pas la fiche — seul le travail
(appel passé, statut posé) le fait.

### c. `leads` gagne `last_contact_at` et une normalisation du téléphone

`last_contact_at` est le point de départ du délai de conservation RGPD, mis à
jour par le serveur à chaque activité.

Pour la déduplication : le prototype réduit le numéro à ses chiffres, si bien
que `01 11 11 11 11` et `+33 1 11 11 11 11` donnent deux clés différentes et
donc deux fiches pour le même cabinet. Les six CSV venant de sources
différentes, les deux formes y cohabitent. `tel_normalise()` ramène tout à la
forme internationale, et un index unique interdit le doublon **en base**, pas
seulement dans le code d'import.

---

## 2. Le modèle de droits

Une seule idée : rien n'est visible par défaut. Chaque policy est écrite
`to authenticated`, et le rôle `anon` (la clé publique sans session) est
révoqué de toutes les tables. Un appel API sans session ne lit rien.

**Lecture d'une fiche** — la sienne, ou le vivier commun (`owner_id` nul).
L'admin voit tout.

**Écriture d'une fiche** — même règle, avec deux garde-fous :

- une fiche du vivier réservée par un autre commercial est intouchable tant que
  le bail court ;
- `guard_lead_write()` décide seul de la valeur de `owner_id`. Un commercial ne
  peut ni s'emparer d'une fiche déjà prise, ni céder une des siennes, ni la
  relâcher au vivier. Le même trigger fige les colonnes issues du CSV : au
  téléphone on remplit un statut, des notes, un interlocuteur — on ne réécrit
  pas le numéro ni le secteur.

**L'appropriation** est posée par le serveur, pas déclarée par le client :
écrire un statut, une note, un rappel, ou passer un premier appel prend la
fiche. Le brief le demande, le prototype le faisait côté écran seulement.

**`deals`** — lecture sur ses propres fiches, écriture jamais. Testé en
attaquant la table en direct.

**`activities`** — ajout seul. Le client fournit l'`id` (voir hors ligne
ci-dessous) mais pas la signature : `author_nom` est écrit par le serveur
depuis `profiles`. On ne peut pas signer une action au nom d'un collègue.

**`profiles`** — un commercial ne voit que sa propre ligne et ne peut pas
changer son rôle.

### Les fonctions qui contournent la RLS, et pourquoi

Trois fonctions sont en `security definer`, chacune expose le strict minimum :

- `is_admin()` — sinon la policy de `profiles` s'interroge elle-même.
- `next_lead()` — doit poser un bail sans s'approprier la fiche ; refait le
  filtre de visibilité à la main.
- `booked_slots(from, to)` — **le point à ne pas manquer.** Un commercial ne
  voit pas les fiches des autres ; sans cette fonction, un créneau pris par un
  collègue lui apparaîtrait *libre*, il le proposerait au client et se ferait
  refuser au moment d'enregistrer. La fonction ne renvoie que des horaires
  occupés : pas de nom de cabinet, pas de fiche, pas de commercial.

---

## 3. Les critères d'acceptation, et ce qui les tient

| # | Critère | Ce qui le garantit | Test |
|---|---|---|---|
| 1 | Appel horodaté depuis le téléphone | `activities` + `stamp_activity()` | ok |
| 2 | Jamais la même fiche pour deux commerciaux | bail + `for update skip locked` | ok |
| 3 | L'API en direct ne montre pas la fiche d'un autre | policies `leads` | ok |
| 4 | Coupure réseau, tout remonte | `id` client sur `activities`, écritures ciblées | étape 5 |
| 5 | Aucun montant modifiable par un commercial | policies `deals` | ok |
| 6 | Un RDV calé bloque le créneau immédiatement | index unique partiel + `book_slot()` | ok |
| 7 | Les six CSV donnent ~450 lignes sans doublon | `tel_normalise()` + index unique | étape 4 |

Les critères 3, 5 et 6 sont testés en se faisant passer pour un commercial et
en attaquant la base directement, sans passer par l'interface :
`supabase/tests/rls_test.sql`.

---

## 4. Ce qui est conservé à l'identique

L'ordre de la file est repris tel quel dans `lead_rank()` : rappels dus,
chauds, absents à relancer, priorité A jamais appelés, tièdes, injoignables,
priorité B. Rang ≥ 90 = sorti de la file (RDV calés, refus).

Le calcul des commissions est en base (`v_commissions`), sur l'encaissé et
jamais sur le signé, avec le compteur d'abonnement plafonné à 12 mois — même
formule que `moisAbo()` et `comm()` du prototype. La vue est en
`security_invoker`, donc elle hérite du cloisonnement : un commercial n'y lit
que ses affaires.

Rien n'est ajouté : pas d'objectif d'appels, pas de gamification, pas de
classement.

---

## 5. Hors ligne : ce que le schéma prépare

- **`activities.id` est fourni par le client.** Le rejeu se fait en
  `insert … on conflict (id) do nothing` : une action mise en file dans la
  voiture est écrite une fois et une seule, même si le réseau revient en plein
  envoi. Le prototype dédupliquait sur `date|libellé|auteur`, ce qui écrasait
  deux appels distincts passés le même jour au même cabinet — pas ici.
- **Les écritures sont ciblées**, colonne par colonne : deux commerciaux qui
  modifient deux fiches ne s'écrasent plus, le problème de fusion disparaît.
- **Une seule opération peut légitimement échouer au retour du réseau** : caler
  un créneau pris entre-temps. L'index unique la rejette avec un message
  explicite (« Ce créneau vient d'être pris »), et l'interface devra le
  présenter comme une action à refaire, pas comme une erreur technique. C'est
  le seul cas à traiter à la main à l'étape 5.

---

## 6. RGPD

- **Base légale** : intérêt légitime, prospection B2B. À écrire dans la page de
  politique de confidentialité (étape 6).
- **Conservation** : `purge_stale_leads(3)`, à planifier une fois par jour.
  Trois ans sans contact et la fiche part, historique compris. Une fiche jamais
  appelée part trois ans après son import.
  Deux exceptions : un RDV calé, et **une fiche sur laquelle de l'argent a été
  encaissé**. Un client qui a payé n'est plus un prospect ; ses pièces relèvent
  de l'obligation comptable et non de l'intérêt légitime de prospection. Sans
  cette exception, la purge effacerait la commission avec la fiche.
- **Droit d'effacement** : `forget_lead()`, réservé au responsable, efface la
  fiche, son historique et son affaire d'un bloc, et laisse une ligne au
  registre — un hachage du numéro, ce qui prouve l'effacement et évite de
  réimporter la personne au CSV suivant, sans conserver de donnée
  identifiante.
- **Droit d'accès** : `export_lead()` renvoie tout ce que la base sait de la
  personne, notes libres et historique compris.
- **L'avertissement au-dessus du champ Notes** est une affaire d'interface,
  posée à l'étape 3. Le rappeler ici : ce qui est écrit là est communicable à
  la personne concernée si elle le demande.

---

## 7. Décisions prises

Les quatre questions de business sont tranchées, et le schéma les applique.

| Décision | Ce qui est en place |
|---|---|
| **Taux de commission figés** (20 / 15 / 10 %, 12 mois) | Écrits dans `v_commissions`. Rien à régler, rien à maintenir. Les rendre modifiables plus tard reste possible mais demandera de conserver le taux appliqué sur chaque affaire déjà calculée. |
| **Une seule grille de disponibilités**, la tienne | `availability` n'a pas de colonne propriétaire. C'est le point le moins réversible : si quelqu'un d'autre doit faire passer des audits un jour, il faudra reprendre l'unicité des créneaux. |
| **Un commercial qui part est désactivé, pas supprimé** | `retire_member()` : son compte ne lit plus rien, ses fiches encore en prospection repartent au vivier, son prénom reste dans l'historique. Les fiches qui ont abouti (RDV calé, argent encaissé) lui restent attachées — sinon ses commissions dues disparaîtraient du tableau au moment même où il faut les lui verser. |
| **Les commerciaux ne voient rien les uns des autres** | Chacun ne lit que sa propre ligne de `profiles`. L'agenda leur montre « créneau pris », sans dire par qui. |

Deux choix techniques que j'ai tranchés moi-même, tous deux réversibles en une
ligne si tu veux en changer à l'usage :

- **La présence au rendez-vous (`rdv_honore`) vit sur la fiche, pas sur
  l'argent.** C'était le seul moyen de garder à la fois « le commercial clôture
  son RDV » et « le commercial n'écrit rien dans l'argent », deux exigences du
  brief qui se contredisaient.
- **Le bail sur une fiche servie dure 20 minutes.** Trop court, le collègue
  récupère la fiche pendant un appel qui s'éternise ; trop long, une fiche
  reste bloquée après une fermeture d'onglet. Vingt minutes couvre un appel et
  sa saisie.

---

## Rejouer les tests

```bash
cd spyke/supabase
psql -v ON_ERROR_STOP=1 \
  -f tests/00_local_stub.sql \
  -f migrations/0001_schema.sql -f migrations/0002_rls.sql \
  -f migrations/0003_file_agenda.sql -f migrations/0004_rgpd.sql \
  -f migrations/0005_realtime.sql -f migrations/0006_depart_equipe.sql \
  -f migrations/0007_amorcage.sql \
  -f tests/rls_test.sql
```

`00_local_stub.sql` reproduit le strict nécessaire de Supabase (rôles `anon` /
`authenticated`, schéma `auth`, `auth.uid()`, privilèges par défaut) pour
rejouer tout ça sur un Postgres nu. Ce n'est pas une migration : sur Supabase,
seul le contenu de `migrations/` est appliqué.
