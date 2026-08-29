# Spyke Prospection

Portage de l'outil de prospection Spyke (prototype HTML autonome) vers une
application déployée : Next.js App Router sur Vercel, Supabase pour la base et
l'authentification, TypeScript.

> **Ce dossier est indépendant du reste du dépôt.** Il a été posé ici parce que
> c'est le dépôt attaché à la session ; il est déplaçable tel quel vers son
> propre dépôt, il ne partage rien avec `apps/`, `extension/` ou `packages/`.

## État

Étape 1 de l'ordre de travail du brief — **schéma, RLS et tests de sécurité** —
terminée et en attente de validation. L'interface n'est pas commencée : le
brief demande explicitement de valider le schéma avant.

À lire : **[`docs/SCHEMA.md`](docs/SCHEMA.md)**, qui explique les choix, les
trois écarts par rapport au schéma du brief, et les six points qui demandent
une décision.

## Contenu

```
supabase/migrations/0001_schema.sql       tables, types, déduplication téléphone
supabase/migrations/0002_rls.sql          policies + triggers de garde
supabase/migrations/0003_file_agenda.sql  file d'appel, créneaux, commissions
supabase/migrations/0004_rgpd.sql         conservation, effacement, droit d'accès
supabase/migrations/0005_realtime.sql     publication Realtime sur leads
supabase/tests/00_local_stub.sql          Supabase simulé pour un Postgres nu
supabase/tests/rls_test.sql               52 tests de sécurité des règles
```

## Vérifier

```bash
cd supabase
psql -v ON_ERROR_STOP=1 \
  -f tests/00_local_stub.sql \
  -f migrations/0001_schema.sql -f migrations/0002_rls.sql \
  -f migrations/0003_file_agenda.sql -f migrations/0004_rgpd.sql \
  -f migrations/0005_realtime.sql \
  -f tests/rls_test.sql
```

Sortie non nulle si un seul test échoue. Vérifié sur PostgreSQL 16 : 52/52.

## Suite prévue

2. Auth Supabase et gestion de l'équipe
3. Port de l'interface existante sur la base (design et comportement inchangés)
4. Import des six CSV et amorçage
5. PWA, service worker, IndexedDB, file d'écritures rejouée
6. RGPD et pages légales
