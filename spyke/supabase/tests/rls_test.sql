-- Spyke Prospection — tests de sécurité des règles RLS
-- « Sans RLS, la séparation des espaces est décorative. » Ce fichier attaque la
-- base comme le ferait un commercial qui appelle l'API en direct.
--
--   psql -f tests/00_local_stub.sql -f migrations/000*.sql -f tests/rls_test.sql
--
-- Sortie non nulle si un seul test échoue.

\set ON_ERROR_STOP on
\set QUIET on

drop schema if exists t cascade;
create schema t;
grant usage on schema t to public;

create table t.results (
  id     serial primary key,
  label  text not null,
  passed boolean not null,
  detail text
);
grant all on t.results, t.results_id_seq to public;

create function t.check(p_label text, p_passed boolean, p_detail text default null)
returns void language sql as $$
  insert into t.results (label, passed, detail) values (p_label, p_passed, p_detail);
$$;

-- ---------------------------------------------------------------- jeu d'essai

-- Mehdi est le premier compte : il devient responsable de lui-même.
-- Alice et Bob sont créés par lui, avec la clé de service (app_metadata).
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data) values
  ('11111111-1111-1111-1111-111111111111', 'mehdi@spyke.fr', '{"nom":"Mehdi"}', '{}'),
  ('22222222-2222-2222-2222-222222222222', 'alice@spyke.fr', '{"nom":"Alice"}', '{"spyke_role":"commercial"}'),
  ('33333333-3333-3333-3333-333333333333', 'bob@spyke.fr',   '{"nom":"Bob"}',   '{"spyke_role":"commercial"}');

insert into public.leads (id, secteur, nom, tel, ville, prio, statut) values
  ('aaaaaaaa-0000-0000-0000-000000000001', 'Notaires',  'Étude Alpha',  '01 11 11 11 11', 'Lyon',  'A', 'a_appeler'),
  ('aaaaaaaa-0000-0000-0000-000000000002', 'Notaires',  'Étude Beta',   '01 22 22 22 22', 'Lyon',  'A', 'a_appeler'),
  ('aaaaaaaa-0000-0000-0000-000000000003', 'Avocats',   'Cabinet Gamma','01 33 33 33 33', 'Paris', 'B', 'a_appeler'),
  ('aaaaaaaa-0000-0000-0000-000000000004', 'Avocats',   'Cabinet Delta','01 44 44 44 44', 'Paris', 'A', 'chaud');

-- Delta appartient à Bob, Gamma à Alice.
update public.leads set owner_id = '33333333-3333-3333-3333-333333333333'
  where id = 'aaaaaaaa-0000-0000-0000-000000000004';
update public.leads set owner_id = '22222222-2222-2222-2222-222222222222'
  where id = 'aaaaaaaa-0000-0000-0000-000000000003';

insert into public.deals (lead_id, audit, audit_in) values
  ('aaaaaaaa-0000-0000-0000-000000000004', 500, 500);

insert into public.availability (weekday, heure)
select d, h from generate_series(1, 5) d,
  unnest(array['09:00','10:00','11:00','14:00','15:00','16:00','17:00']) h;

-- ---------------------------------------------------------------- 1. rôles

do $$
begin
  perform t.check(
    'Le premier inscrit devient responsable',
    (select role from public.profiles where id = '11111111-1111-1111-1111-111111111111') = 'admin');
  perform t.check(
    'Les inscrits suivants sont commerciaux',
    (select count(*) from public.profiles where role = 'commercial') = 2);
end $$;

-- ---------------------------------------------------------------- 2. anon

do $$
declare n integer;
begin
  set local role anon;
  begin
    select count(*) into n from public.leads;
  exception when others then n := -1;
  end;
  perform t.check('anon ne lit aucune fiche', coalesce(n, -1) <= 0, 'lignes lues : ' || n);
  set local role postgres;
end $$;

-- ------------------------------------------- 3. critère 3 : cloisonnement lecture

do $$
declare n integer;
begin
  set local role authenticated;
  set local request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';

  select count(*) into n from public.leads
   where id = 'aaaaaaaa-0000-0000-0000-000000000004';
  perform t.check('Critère 3 — Alice ne lit pas la fiche de Bob', n = 0);

  select count(*) into n from public.leads;
  perform t.check('Alice voit le vivier commun + ses fiches', n = 3, n || ' fiches');

  select count(*) into n from public.activities;
  perform t.check('Aucune activité sur une fiche invisible', n = 0);

  set local role postgres;
end $$;

-- ------------------------------------------- 4. critère 3 : écriture cloisonnée

do $$
declare n integer;
begin
  set local role authenticated;
  set local request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';

  update public.leads set notes = 'piratage'
   where id = 'aaaaaaaa-0000-0000-0000-000000000004';
  get diagnostics n = row_count;
  perform t.check('Alice ne modifie pas la fiche de Bob', n = 0);

  set local role postgres;
  perform t.check('La note de Bob est intacte',
    (select notes from public.leads where id = 'aaaaaaaa-0000-0000-0000-000000000004') = '');
end $$;

-- ------------------------------------------- 5. appropriation automatique

do $$
declare v_owner uuid;
begin
  set local role authenticated;
  set local request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';

  update public.leads set statut = 'tiede', notes = 'rappeler après les congés'
   where id = 'aaaaaaaa-0000-0000-0000-000000000001';

  set local role postgres;
  select owner_id into v_owner from public.leads
   where id = 'aaaaaaaa-0000-0000-0000-000000000001';
  perform t.check('Poser un statut s''approprie la fiche du vivier',
    v_owner = '22222222-2222-2222-2222-222222222222');
end $$;

do $$
declare n integer; v_owner uuid;
begin
  set local role authenticated;
  set local request.jwt.claim.sub = '33333333-3333-3333-3333-333333333333';

  select count(*) into n from public.leads
   where id = 'aaaaaaaa-0000-0000-0000-000000000001';
  perform t.check('Une fiche appropriée disparaît du vivier des autres', n = 0);

  -- tentative de vol par écriture directe de owner_id
  update public.leads set owner_id = '33333333-3333-3333-3333-333333333333'
   where id = 'aaaaaaaa-0000-0000-0000-000000000001';

  set local role postgres;
  select owner_id into v_owner from public.leads
   where id = 'aaaaaaaa-0000-0000-0000-000000000001';
  perform t.check('Bob ne peut pas s''emparer d''une fiche d''Alice',
    v_owner = '22222222-2222-2222-2222-222222222222');
end $$;

do $$
declare v_owner uuid;
begin
  set local role authenticated;
  set local request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';
  update public.leads set owner_id = null, notes = 'je relâche'
   where id = 'aaaaaaaa-0000-0000-0000-000000000001';

  set local role postgres;
  select owner_id into v_owner from public.leads
   where id = 'aaaaaaaa-0000-0000-0000-000000000001';
  perform t.check('Un commercial ne remet pas une fiche au vivier lui-même',
    v_owner = '22222222-2222-2222-2222-222222222222');
end $$;

-- ------------------------------------------- 6. référentiel importé figé

do $$
begin
  set local role authenticated;
  set local request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';
  update public.leads set tel = '06 99 99 99 99', prio = 'B', secteur = 'Bidon'
   where id = 'aaaaaaaa-0000-0000-0000-000000000001';

  set local role postgres;
  perform t.check('Le commercial ne réécrit pas les données importées',
    (select tel = '01 11 11 11 11' and prio = 'A' and secteur = 'Notaires'
       from public.leads where id = 'aaaaaaaa-0000-0000-0000-000000000001'));
end $$;

-- ------------------------------------------- 7. critère 5 : l'argent

do $$
declare failed boolean := false;
begin
  set local role authenticated;
  set local request.jwt.claim.sub = '33333333-3333-3333-3333-333333333333';

  perform t.check('Bob lit la commission de son affaire',
    (select count(*) from public.deals
      where lead_id = 'aaaaaaaa-0000-0000-0000-000000000004') = 1);

  begin
    update public.deals set audit_in = 99999
     where lead_id = 'aaaaaaaa-0000-0000-0000-000000000004';
  exception when others then failed := true;
  end;

  set local role postgres;
  perform t.check('Critère 5 — un commercial ne touche pas aux montants',
    (select audit_in from public.deals
      where lead_id = 'aaaaaaaa-0000-0000-0000-000000000004') = 500);
end $$;

do $$
declare failed boolean := false;
begin
  set local role authenticated;
  set local request.jwt.claim.sub = '33333333-3333-3333-3333-333333333333';
  begin
    insert into public.deals (lead_id, audit_in)
    values ('aaaaaaaa-0000-0000-0000-000000000002', 5000);
  exception when others then failed := true;
  end;
  perform t.check('Critère 5 — un commercial ne crée pas d''affaire', failed);
  set local role postgres;
end $$;

do $$
declare n integer;
begin
  set local role authenticated;
  set local request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';
  select count(*) into n from public.deals;
  perform t.check('Alice ne lit pas les montants des affaires de Bob', n = 0);
  set local role postgres;
end $$;

-- ------------------------------------------- 8. profils et disponibilités

do $$
declare n integer; failed boolean := false;
begin
  set local role authenticated;
  set local request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';

  select count(*) into n from public.profiles;
  perform t.check('Un commercial ne voit que sa propre fiche d''équipe', n = 1);

  begin
    update public.profiles set role = 'admin'
     where id = '22222222-2222-2222-2222-222222222222';
  exception when others then failed := true;
  end;
  perform t.check('Un commercial ne peut pas se promouvoir responsable', failed);

  failed := false;
  begin
    insert into public.availability (weekday, heure) values (6, '20:00');
  exception when others then failed := true;
  end;
  perform t.check('Un commercial n''écrit pas dans les disponibilités', failed);

  perform t.check('Un commercial lit la grille pour caler un RDV',
    (select count(*) from public.availability) = 35);

  set local role postgres;
end $$;

-- ------------------------------------------- 9. import réservé à l'admin

do $$
declare failed boolean := false;
begin
  set local role authenticated;
  set local request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';
  begin
    insert into public.leads (secteur, nom, tel) values ('Syndics', 'Faux', '05 00 00 00 00');
  exception when others then failed := true;
  end;
  perform t.check('L''import de fiches est réservé au responsable', failed);

  failed := false;
  begin
    delete from public.leads where id = 'aaaaaaaa-0000-0000-0000-000000000002';
  exception when others then failed := true;
  end;
  set local role postgres;
  perform t.check('Un commercial ne supprime pas une fiche',
    (select count(*) from public.leads where id = 'aaaaaaaa-0000-0000-0000-000000000002') = 1);
end $$;

-- ------------------------------------------- 10. historique en ajout seul

do $$
declare failed boolean := false;
begin
  set local role authenticated;
  set local request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';

  insert into public.activities (id, lead_id, author_id, author_nom, label)
  values (gen_random_uuid(), 'aaaaaaaa-0000-0000-0000-000000000001',
          '22222222-2222-2222-2222-222222222222', 'PEU IMPORTE', 'Appel passé');

  perform t.check('Le nom d''auteur est posé par le serveur, pas par le client',
    (select author_nom from public.activities
      where lead_id = 'aaaaaaaa-0000-0000-0000-000000000001' limit 1) = 'Alice');

  begin
    insert into public.activities (id, lead_id, author_id, author_nom, label)
    values (gen_random_uuid(), 'aaaaaaaa-0000-0000-0000-000000000001',
            '33333333-3333-3333-3333-333333333333', 'Bob', 'Faux appel');
    failed := false;
  exception when others then failed := true;
  end;
  perform t.check('On ne signe pas une action au nom d''un autre', failed);

  set local role postgres;
  perform t.check('Le premier appel horodate la fiche',
    (select first_call is not null from public.leads
      where id = 'aaaaaaaa-0000-0000-0000-000000000001'));
end $$;

do $$
declare v_id uuid := gen_random_uuid(); n integer;
begin
  set local role authenticated;
  set local request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';
  insert into public.activities (id, lead_id, author_id, author_nom, label)
  values (v_id, 'aaaaaaaa-0000-0000-0000-000000000001',
          '22222222-2222-2222-2222-222222222222', 'Alice', 'Tiède');
  -- rejeu hors ligne de la même action
  insert into public.activities (id, lead_id, author_id, author_nom, label)
  values (v_id, 'aaaaaaaa-0000-0000-0000-000000000001',
          '22222222-2222-2222-2222-222222222222', 'Alice', 'Tiède')
  on conflict (id) do nothing;
  select count(*) into n from public.activities where id = v_id;
  perform t.check('Le rejeu hors ligne n''écrit pas deux fois la même action', n = 1);
  set local role postgres;
end $$;

-- ------------------------------------------- 11. critère 2 : file d'appel

do $$
declare a public.leads; b public.leads;
begin
  set local role authenticated;
  set local request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';
  a := public.next_lead();

  set local request.jwt.claim.sub = '33333333-3333-3333-3333-333333333333';
  b := public.next_lead();

  perform t.check('Critère 2 — deux commerciaux ne reçoivent pas la même fiche',
    a.id is not null and b.id is not null and a.id <> b.id,
    coalesce(a.nom, 'null') || ' / ' || coalesce(b.nom, 'null'));

  set local role postgres;
  perform t.check('La fiche servie est réservée au commercial qui la travaille',
    (select lease_by from public.leads where id = a.id) = '22222222-2222-2222-2222-222222222222');
  perform t.check('Le bail ne s''approprie pas la fiche',
    (select owner_id from public.leads where id = a.id) is null);
end $$;

do $$
declare a public.leads;
begin
  set local role authenticated;
  set local request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';
  a := public.next_lead();
  perform t.check('L''ordre de file sert les chauds avant les jamais appelés',
    a.statut in ('rappeler', 'chaud', 'no_show') or a.prio = 'A', coalesce(a.statut::text, 'null'));
  set local role postgres;
end $$;

-- ------------------------------------------- 12. critère 6 : créneaux

do $$
declare v_slot timestamptz;
        v_day  date := (select d::date from generate_series(current_date + 1, current_date + 9, interval '1 day') d
                        where extract(dow from d) between 1 and 5 limit 1);
        failed boolean := false;
        n integer;
begin
  v_slot := public.slot_at(v_day, '10:00');

  set local role authenticated;
  set local request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';
  perform public.book_slot('aaaaaaaa-0000-0000-0000-000000000001', v_slot);

  set local request.jwt.claim.sub = '33333333-3333-3333-3333-333333333333';
  begin
    perform public.book_slot('aaaaaaaa-0000-0000-0000-000000000002', v_slot);
  exception when others then failed := true;
  end;
  perform t.check('Critère 6 — un créneau calé est bloqué pour tout le monde', failed);

  -- Bob ne voit pas la fiche d'Alice, mais doit voir que l'heure est prise.
  select count(*) into n from public.booked_slots(v_slot - interval '1 hour', v_slot + interval '1 hour');
  perform t.check('L''occupation d''un créneau est visible sans la fiche', n = 1);

  failed := false;
  begin
    perform public.book_slot('aaaaaaaa-0000-0000-0000-000000000002',
                             public.slot_at(v_day, '13:00'));
  exception when others then failed := true;
  end;
  perform t.check('On ne cale pas un RDV hors de la grille du responsable', failed);

  failed := false;
  begin
    perform public.book_slot('aaaaaaaa-0000-0000-0000-000000000002',
                             public.slot_at(current_date - 7, '10:00'));
  exception when others then failed := true;
  end;
  perform t.check('On ne cale pas un RDV dans le passé', failed);

  set local role postgres;
  perform t.check('Une fiche avec RDV sort de la file',
    public.lead_rank('rdv', 'A', null, current_date) >= 90);
end $$;

-- ------------------------------------------- 13. déduplication téléphone

do $$
declare failed boolean := false;
begin
  begin
    insert into public.leads (secteur, nom, tel)
    values ('Syndics', 'Doublon', '+33 1 11 11 11 11');
  exception when unique_violation then failed := true;
  end;
  perform t.check('Le même numéro en +33 est reconnu comme doublon', failed);

  failed := false;
  begin
    insert into public.leads (secteur, nom, tel)
    values ('Syndics', 'Doublon 2', '0033 1 11 11 11 11');
  exception when unique_violation then failed := true;
  end;
  perform t.check('Le même numéro en 0033 est reconnu comme doublon', failed);

  perform t.check('Deux numéros différents restent deux fiches',
    public.tel_normalise('01 11 11 11 11') <> public.tel_normalise('01 22 22 22 22'));

  insert into public.leads (secteur, nom, tel) values ('Syndics', 'Sans numéro A', '');
  insert into public.leads (secteur, nom, tel) values ('Syndics', 'Sans numéro B', '');
  perform t.check('Plusieurs fiches sans numéro restent possibles',
    (select count(*) from public.leads where tel = '') = 2);
end $$;

-- ------------------------------------------- 14. commissions

do $$
declare v_lead uuid := 'aaaaaaaa-0000-0000-0000-000000000004';
begin
  update public.deals
     set audit_in = 500, projet_in = 4000, abo = 150,
         abo_start = current_date - interval '5 months'
   where lead_id = v_lead;

  perform t.check('Commission calculée sur l''encaissé',
    (select comm_audit = 100 and comm_projet = 600 from public.v_commissions where lead_id = v_lead));
  perform t.check('Compteur d''abonnement au bon mois',
    (select mois_abo = 6 from public.v_commissions where lead_id = v_lead),
    (select mois_abo::text from public.v_commissions where lead_id = v_lead));
  perform t.check('Compteur d''abonnement plafonné à 12 mois',
    public.abo_mois(150::numeric, (current_date - interval '4 years')::date, current_date) = 12);

  set local role authenticated;
  set local request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';
  perform t.check('La vue commissions hérite du cloisonnement',
    (select count(*) from public.v_commissions where lead_id = v_lead) = 0);
  set local role postgres;
end $$;

-- ------------------------------------------- 15. RGPD

do $$
declare v_lead uuid := 'aaaaaaaa-0000-0000-0000-000000000003';
        failed boolean := false;
        n integer;
begin
  set local role authenticated;
  set local request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';

  perform t.check('Un export de fiche répond à une demande d''accès',
    public.export_lead(v_lead) ? 'historique');

  begin
    perform public.forget_lead(v_lead);
  exception when others then failed := true;
  end;
  perform t.check('L''effacement RGPD est réservé au responsable', failed);

  set local request.jwt.claim.sub = '11111111-1111-1111-1111-111111111111';
  perform public.forget_lead(v_lead);
  set local role postgres;

  perform t.check('La fiche effacée a disparu',
    (select count(*) from public.leads where id = v_lead) = 0);
  perform t.check('L''effacement est tracé au registre',
    (select count(*) from public.rgpd_erasures where motif = 'demande') = 1);
  perform t.check('L''historique associé est parti avec la fiche',
    (select count(*) from public.activities where lead_id = v_lead) = 0);

  update public.leads set last_contact_at = current_date - interval '4 years'
   where id = 'aaaaaaaa-0000-0000-0000-000000000002';
  select public.purge_stale_leads(3) into n;
  perform t.check('Les fiches sans contact depuis 3 ans sont purgées', n >= 1, n || ' purgée(s)');
  perform t.check('La purge est tracée au registre',
    (select count(*) from public.rgpd_erasures where motif = 'conservation') >= 1);

  -- Une affaire encaissée survit à la durée de conservation prospection.
  update public.leads set last_contact_at = current_date - interval '5 years'
   where id = 'aaaaaaaa-0000-0000-0000-000000000004';
  perform public.purge_stale_leads(3);
  perform t.check('Une fiche avec de l''argent encaissé n''est pas purgée',
    (select count(*) from public.leads
      where id = 'aaaaaaaa-0000-0000-0000-000000000004') = 1);
end $$;

-- ------------------------------------------- 16. départ d'un commercial

do $$
declare n integer; failed boolean := false;
begin
  set local role authenticated;
  set local request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';
  begin
    perform public.retire_member('33333333-3333-3333-3333-333333333333');
  exception when others then failed := true;
  end;
  perform t.check('Un commercial ne retire personne de l''équipe', failed);

  set local request.jwt.claim.sub = '11111111-1111-1111-1111-111111111111';
  failed := false;
  begin
    perform public.retire_member('11111111-1111-1111-1111-111111111111');
  exception when others then failed := true;
  end;
  perform t.check('Le responsable ne peut pas se retirer lui-même', failed);

  perform public.retire_member('33333333-3333-3333-3333-333333333333');
  set local role postgres;

  perform t.check('Le commercial retiré est désactivé, pas supprimé',
    (select actif = false from public.profiles
      where id = '33333333-3333-3333-3333-333333333333'));
  perform t.check('Son nom reste lisible dans l''historique',
    not exists (select 1 from public.activities where author_nom is null));
  perform t.check('Ses affaires encaissées lui restent attachées',
    (select owner_id from public.leads
      where id = 'aaaaaaaa-0000-0000-0000-000000000004')
      = '33333333-3333-3333-3333-333333333333');
end $$;

do $$
declare n integer;
begin
  set local role authenticated;
  set local request.jwt.claim.sub = '33333333-3333-3333-3333-333333333333';
  select count(*) into n from public.leads;
  perform t.check('Un compte désactivé ne lit plus aucune fiche', n = 0, n || ' fiches');
  set local role postgres;
end $$;

-- ------------------------------------------- 17. amorçage des comptes

do $$
begin
  perform t.check('L''équipe n''est plus vide une fois le premier compte créé',
    public.equipe_vide() = false);

  -- Quelqu'un qui trouve l'URL et s'inscrit tout seul.
  insert into auth.users (id, email, raw_user_meta_data)
  values ('99999999-9999-9999-9999-999999999999', 'intrus@ailleurs.fr', '{"nom":"Intrus"}');

  perform t.check('Une inscription non invitée ne reçoit pas de fiche d''équipe',
    (select count(*) from public.profiles
      where id = '99999999-9999-9999-9999-999999999999') = 0);
end $$;

do $$
declare n integer;
begin
  set local role authenticated;
  set local request.jwt.claim.sub = '99999999-9999-9999-9999-999999999999';
  select count(*) into n from public.leads;
  perform t.check('Une inscription non invitée ne lit aucune fiche', n = 0, n || ' fiches');
  set local role postgres;
end $$;

do $$
begin
  -- Compte créé par le responsable avec la clé de service.
  insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
  values ('88888888-8888-8888-8888-888888888888', 'youcef@spyke.fr',
          '{"nom":"Youcef"}', '{"spyke_role":"commercial"}');

  perform t.check('Un compte créé par le responsable entre comme commercial',
    (select role = 'commercial' and nom = 'Youcef' from public.profiles
      where id = '88888888-8888-8888-8888-888888888888'));
end $$;

-- ------------------------------------------- 18. droits d'exécution

do $$
declare failed boolean := false; n integer;
begin
  -- Un commercial connecté ne doit pas pouvoir vider la base.
  set local role authenticated;
  set local request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';
  begin
    perform public.purge_stale_leads(0);
    failed := false;
  exception when others then failed := true;
  end;
  perform t.check('Un commercial ne peut pas déclencher la purge', failed);

  -- Ni quelqu'un qui n'est pas connecté du tout.
  set local role anon;
  failed := false;
  begin
    perform public.purge_stale_leads(0);
  exception when others then failed := true;
  end;
  perform t.check('Le rôle anon ne peut pas déclencher la purge', failed);

  failed := false;
  begin
    perform public.next_lead();
  exception when others then failed := true;
  end;
  perform t.check('Le rôle anon n''obtient pas de fiche de la file', failed);

  set local role postgres;
  perform t.check('Les fiches sont toujours là',
    (select count(*) from public.leads) > 0);
end $$;

-- ---------------------------------------------------------------- verdict

\pset format unaligned
\pset tuples_only on
select case when passed then '  ok   ' else '  ÉCHEC' end || '  ' || label
     || coalesce('  [' || detail || ']', '')
from t.results order by id;

select '' ;
select count(*) filter (where passed) || ' / ' || count(*) || ' tests passés'
from t.results;

do $$
declare n integer;
begin
  select count(*) into n from t.results where not passed;
  if n > 0 then
    raise exception '% test(s) de sécurité en échec', n;
  end if;
end $$;
