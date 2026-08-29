-- Spyke Prospection — schéma de base
-- Remplace la clé JSON unique du prototype par des tables Postgres écrites ligne par ligne.
-- Fuseau de référence pour les créneaux : Europe/Paris (cf. slot_at()).

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------- énumérations

create type public.user_role   as enum ('admin', 'commercial');
create type public.lead_prio   as enum ('A', 'B');
create type public.lead_statut as enum (
  'a_appeler', 'rappeler', 'chaud', 'tiede', 'rdv', 'no_show', 'refus', 'injoignable'
);

-- ---------------------------------------------------------------- profiles

create table public.profiles (
  id         uuid primary key references auth.users (id) on delete cascade,
  nom        text not null check (length(btrim(nom)) between 1 and 60),
  role       public.user_role not null default 'commercial',
  actif      boolean not null default true,
  created_at timestamptz not null default now()
);

comment on column public.profiles.actif is
  'Un commercial retiré de l''équipe est désactivé, pas supprimé : son historique reste lisible.';

-- Le rôle courant est lu depuis les policies de *toutes* les tables, y compris
-- profiles elle-même. En security definer, on coupe la récursion RLS.
create function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.profiles p
    where p.id = (select auth.uid()) and p.role = 'admin' and p.actif
  );
$$;

revoke execute on function public.is_admin() from public;
grant execute on function public.is_admin() to authenticated;

-- Premier inscrit = responsable, les suivants = commerciaux.
-- Reproduit le « Premier démarrage » du prototype sans code en clair.
create function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_first boolean;
begin
  select not exists (select 1 from public.profiles) into v_first;
  insert into public.profiles (id, nom, role)
  values (
    new.id,
    coalesce(nullif(btrim(new.raw_user_meta_data ->> 'nom'), ''), split_part(new.email, '@', 1)),
    (case when v_first then 'admin' else 'commercial' end)::public.user_role
  )
  on conflict (id) do nothing;
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------------------------------------------------------------- leads

-- Déduplication à l'import. Le prototype se contentait de retirer les
-- non-chiffres : « 01 11 11 11 11 » et « +33 1 11 11 11 11 » désignent le même
-- cabinet mais donnaient deux clés différentes, donc deux fiches. Les six CSV
-- viennent de sources différentes, les deux formes y cohabitent. On ramène donc
-- tout à la forme internationale avant de comparer.
create function public.tel_normalise(p_tel text)
returns text
language sql
immutable
as $$
  select nullif(
    case
      when d like '00%' then substr(d, 3)
      when d like '0%' and length(d) = 10 then '33' || substr(d, 2)
      else d
    end, '')
  from (select regexp_replace(coalesce(p_tel, ''), '\D', '', 'g') as d) s;
$$;


create table public.leads (
  id          uuid primary key default gen_random_uuid(),

  -- données importées (CSV) : figées côté commercial
  secteur     text not null check (length(btrim(secteur)) between 1 and 60),
  nom         text not null check (length(btrim(nom)) between 1 and 200),
  tel         text not null default '',
  ville       text not null default '',
  cp          text not null default '',
  prio        public.lead_prio not null default 'A',
  adresse     text not null default '',
  note_google numeric(2,1) check (note_google is null or note_google between 0 and 5),
  nb_avis     integer check (nb_avis is null or nb_avis >= 0),

  -- travail du commercial
  statut      public.lead_statut not null default 'a_appeler',
  rappel      date,
  contact     text not null default '' check (length(contact) <= 120),
  rdv         timestamptz,
  rdv_honore  boolean,
  notes       text not null default '' check (length(notes) <= 4000),

  owner_id    uuid references public.profiles (id) on delete set null,
  first_call  date,
  rdv_at      date,

  -- RGPD : point de départ du délai de conservation
  last_contact_at date,

  -- file d'appel : réservation courte, cf. next_lead()
  lease_by    uuid references public.profiles (id) on delete set null,
  lease_until timestamptz,

  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),

  -- clé de déduplication : le numéro sous forme internationale
  tel_norm text generated always as (public.tel_normalise(tel)) stored
);

comment on column public.leads.rdv_honore is
  'Présence du client au RDV. Vit ici et non sur deals : c''est un résultat d''appel, '
  'saisi par le commercial, alors que deals est en lecture seule pour lui.';

-- Un numéro ne peut entrer qu'une fois, quel que soit le CSV d'origine.
create unique index leads_tel_norm_key on public.leads (tel_norm)
  where tel_norm is not null;

-- Critère 6 : un créneau calé est bloqué pour tout le monde, au niveau du moteur.
create unique index leads_rdv_slot_key on public.leads (rdv)
  where statut = 'rdv' and rdv is not null;

create index leads_owner_idx   on public.leads (owner_id);
create index leads_queue_idx   on public.leads (statut, prio, rappel);
create index leads_secteur_idx on public.leads (secteur);
create index leads_rdv_idx     on public.leads (rdv) where rdv is not null;
create index leads_lease_idx   on public.leads (lease_until) where lease_until is not null;

-- ---------------------------------------------------------------- activities

create table public.activities (
  id         uuid primary key,          -- fourni par le client : rejeu hors ligne idempotent
  lead_id    uuid not null references public.leads (id) on delete cascade,
  author_id  uuid references public.profiles (id) on delete set null,
  author_nom text not null,             -- figé : l'historique reste lisible après un départ
  date       date not null default current_date,
  label      text not null check (length(btrim(label)) between 1 and 200),
  created_at timestamptz not null default now()
);

comment on column public.activities.id is
  'UUID généré par le client avant la mise en file hors ligne. Le rejeu se fait en '
  'insert ... on conflict (id) do nothing : une ligne par action réelle, sans écraser '
  'deux appels distincts le même jour comme le faisait uniqHist().';

create index activities_lead_idx   on public.activities (lead_id, date desc);
create index activities_author_idx on public.activities (author_id, date desc);

-- ---------------------------------------------------------------- deals

create table public.deals (
  lead_id     uuid primary key references public.leads (id) on delete cascade,
  audit       numeric(10,2) not null default 500 check (audit      >= 0),
  audit_in    numeric(10,2) not null default 0   check (audit_in   >= 0),
  audit_date  date,
  projet      numeric(10,2) not null default 0   check (projet     >= 0),
  projet_in   numeric(10,2) not null default 0   check (projet_in  >= 0),
  projet_date date,
  abo         numeric(10,2) not null default 0   check (abo        >= 0),
  abo_start   date,
  verse       numeric(10,2) not null default 0   check (verse      >= 0),
  perdu       boolean not null default false,
  updated_at  timestamptz not null default now()
);

comment on table public.deals is
  'Argent. Écriture réservée à l''admin (critère 5), y compris via l''API.';

-- ---------------------------------------------------------------- availability

create table public.availability (
  weekday smallint not null check (weekday between 0 and 6),
  heure   text not null check (heure ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'),
  primary key (weekday, heure)
);

comment on table public.availability is
  'Grille hebdomadaire du responsable, heures locales Europe/Paris.';

-- ---------------------------------------------------------------- settings

create table public.settings (
  key        text primary key,
  value      jsonb not null,
  updated_at timestamptz not null default now()
);

-- ---------------------------------------------------------------- updated_at

create function public.touch_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

create trigger leads_touch before update on public.leads
  for each row execute function public.touch_updated_at();
create trigger deals_touch before update on public.deals
  for each row execute function public.touch_updated_at();
create trigger settings_touch before update on public.settings
  for each row execute function public.touch_updated_at();
