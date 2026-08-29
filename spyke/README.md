# Spyke Prospection

Portage de l'outil de prospection Spyke (prototype HTML autonome) vers une
application déployée : Next.js App Router sur Vercel, Supabase pour la base et
l'authentification, TypeScript.

> **Ce dossier est indépendant du reste du dépôt.** Il a été posé ici parce que
> c'est le dépôt attaché à la session ; il est déplaçable tel quel vers son
> propre dépôt, il ne partage rien avec `apps/`, `extension/` ou `packages/`.

## État

- **Étape 1 — schéma, RLS, tests de sécurité** : terminée. 62 tests passants.
- **Étape 2 — authentification et gestion de l'équipe** : terminée. Le build
  Next.js et le lint passent, l'écran de connexion a été vérifié dans un
  navigateur.
- **Étape 3 — port de l'interface** : à venir.

À lire : **[`docs/SCHEMA.md`](docs/SCHEMA.md)**, qui explique les choix, les
trois écarts par rapport au schéma du brief, et les décisions arrêtées.

### Ce qui bloque une mise en service réelle

Il faut un projet Supabase, que je ne peux pas créer à ta place : c'est ton
compte et ta facturation. Une fois créé, il faut appliquer les migrations,
renseigner `.env.local` d'après `.env.example`, et laisser l'inscription
ouverte le temps de créer le premier compte — celui-là devient responsable, les
suivants ne reçoivent rien sans passer par l'écran Réglages.

L'écran équipe n'a donc pas encore été essayé contre une vraie base : sa
logique est couverte côté base par les tests, pas encore de bout en bout.

## Contenu

```
src/app/connexion/                        écran d'entrée (e-mail + mot de passe)
src/app/equipe/                           Réglages › L'équipe, réservé au responsable
src/app/globals.css                       CSS du prototype, repris tel quel
src/lib/supabase/                         clients navigateur, serveur, service
src/proxy.ts                              session rafraîchie, application fermée

supabase/migrations/0001_schema.sql       tables, types, déduplication téléphone
supabase/migrations/0002_rls.sql          policies + triggers de garde
supabase/migrations/0003_file_agenda.sql  file d'appel, créneaux, commissions
supabase/migrations/0004_rgpd.sql         conservation, effacement, droit d'accès
supabase/migrations/0005_realtime.sql     publication Realtime sur leads
supabase/migrations/0006_depart_equipe.sql départ d'un commercial, comptes désactivés
supabase/migrations/0007_amorcage.sql     qui a le droit d'obtenir un accès
supabase/tests/00_local_stub.sql          Supabase simulé pour un Postgres nu
supabase/tests/rls_test.sql               62 tests de sécurité des règles
```

## Vérifier

```bash
cd supabase
psql -v ON_ERROR_STOP=1 \
  -f tests/00_local_stub.sql \
  -f migrations/0001_schema.sql -f migrations/0002_rls.sql \
  -f migrations/0003_file_agenda.sql -f migrations/0004_rgpd.sql \
  -f migrations/0005_realtime.sql -f migrations/0006_depart_equipe.sql \
  -f migrations/0007_amorcage.sql \
  -f tests/rls_test.sql
```

Sortie non nulle si un seul test échoue. Vérifié sur PostgreSQL 16 : 62/62.

Et pour l'application :

```bash
npm install
cp .env.example .env.local   # renseigner le projet Supabase
npm run build
```

## Suite prévue

3. Port de l'interface existante sur la base (design et comportement inchangés)
4. Import des six CSV et amorçage
5. PWA, service worker, IndexedDB, file d'écritures rejouée
6. RGPD et pages légales
