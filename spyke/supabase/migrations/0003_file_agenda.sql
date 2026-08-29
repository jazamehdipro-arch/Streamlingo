-- Spyke Prospection — file d'appel, agenda, commissions
-- Toute la logique qui doit rester vraie même si un client parle à l'API en direct.

-- ---------------------------------------------------------------- file d'appel

-- Ordre de la file, repris tel quel du prototype et du brief :
-- rappels dus, chauds, absents à relancer, priorité A jamais appelés,
-- tièdes, injoignables, priorité B. RDV calés et refus sortent de la file.
create function public.lead_rank(
  p_statut public.lead_statut,
  p_prio   public.lead_prio,
  p_rappel date,
  p_today  date
) returns integer
language sql
immutable
as $$
  select case
    when p_statut in ('rdv', 'refus') then 99
    when p_statut = 'rappeler'
      then case when p_rappel is not null and p_rappel <= p_today then 0 else 98 end
    when p_statut = 'chaud'       then 1
    when p_statut = 'no_show'     then 2
    when p_statut = 'a_appeler' and p_prio = 'A' then 3
    when p_statut = 'tiede'       then 4
    when p_statut = 'injoignable' then 5
    else 6
  end;
$$;

comment on function public.lead_rank is
  'Rang < 90 = la fiche est dans la file. 98 = rappel pas encore dû. 99 = sortie de file.';

-- Durée du bail posé sur une fiche servie dans la file.
create function public.lease_duration() returns interval
  language sql immutable as $$ select interval '20 minutes' $$;

-- Critère 2 : deux commerciaux connectés en même temps ne voient jamais la même
-- fiche. Le prototype ne le garantissait pas — le vivier commun était servi à
-- tout le monde dans le même ordre. Ici la fiche servie est réservée le temps de
-- l'appel, et « for update skip locked » écarte les collisions simultanées.
create function public.next_lead(
  p_secteur text default null,
  p_skip    uuid[] default '{}'
) returns public.leads
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_me   uuid := (select auth.uid());
  v_lead public.leads;
begin
  if v_me is null then
    raise exception 'Authentification requise.' using errcode = '42501';
  end if;

  select l.* into v_lead
  from public.leads l
  where public.lead_rank(l.statut, l.prio, l.rappel, current_date) < 90
    and (p_secteur is null or l.secteur = p_secteur)
    and not (l.id = any (coalesce(p_skip, '{}')))
    and (
      public.is_admin()
      or l.owner_id = v_me
      or (
        l.owner_id is null
        and (l.lease_by is null or l.lease_by = v_me or l.lease_until <= now())
      )
    )
  order by
    public.lead_rank(l.statut, l.prio, l.rappel, current_date),
    l.prio,
    l.rappel nulls last,
    l.id
  limit 1
  for update of l skip locked;

  if v_lead.id is null then
    return null;
  end if;

  update public.leads
     set lease_by = v_me, lease_until = now() + public.lease_duration()
   where id = v_lead.id
   returning * into v_lead;

  return v_lead;
end;
$$;

revoke execute on function public.next_lead(text, uuid[]) from public;
grant  execute on function public.next_lead(text, uuid[]) to authenticated;

-- « Passer cette fiche » : le bail retombe tout de suite, le client garde l'id
-- dans sa liste de saut pour la session en cours.
create function public.release_lead(p_lead_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  update public.leads
     set lease_by = null, lease_until = null
   where id = p_lead_id
     and lease_by = (select auth.uid());
end;
$$;

revoke execute on function public.release_lead(uuid) from public;
grant  execute on function public.release_lead(uuid) to authenticated;

-- ---------------------------------------------------------------- agenda

create function public.spyke_tz() returns text
  language sql immutable as $$ select 'Europe/Paris'::text $$;

-- Un créneau de la grille (jour local + 'HH:MM') vers un instant absolu.
create function public.slot_at(p_day date, p_heure text)
returns timestamptz
language sql
stable
as $$
  select ((p_day::text || ' ' || p_heure)::timestamp) at time zone public.spyke_tz();
$$;

-- Les commerciaux ne voient pas les fiches des autres : sans ceci, un créneau
-- pris par un collègue leur apparaîtrait libre. On expose l'occupation, et rien
-- d'autre — pas de nom, pas de fiche.
create function public.booked_slots(p_from timestamptz, p_to timestamptz)
returns table (slot_at timestamptz)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select l.rdv
  from public.leads l
  where l.statut = 'rdv' and l.rdv is not null
    and l.rdv >= p_from and l.rdv < p_to;
$$;

revoke execute on function public.booked_slots(timestamptz, timestamptz) from public;
grant  execute on function public.booked_slots(timestamptz, timestamptz) to authenticated;

-- Caler un RDV. Critère 6 : l'index unique partiel sur leads(rdv) tranche, et
-- le perdant reçoit une erreur explicite au lieu d'un doublon silencieux.
create function public.book_slot(p_lead_id uuid, p_slot timestamptz)
returns public.leads
language plpgsql
security invoker            -- la RLS de leads décide si l'appelant peut écrire
set search_path = public, pg_temp
as $$
declare
  v_lead    public.leads;
  v_day     date;
  v_heure   text;
begin
  if p_slot is not null then
    v_day   := (p_slot at time zone public.spyke_tz())::date;
    v_heure := to_char(p_slot at time zone public.spyke_tz(), 'HH24:MI');

    if not exists (
      select 1 from public.availability a
      where a.weekday = extract(dow from v_day)::smallint and a.heure = v_heure
    ) then
      raise exception 'Ce créneau n''est pas ouvert dans la grille de disponibilités.'
        using errcode = '22023';
    end if;

    if p_slot <= now() then
      raise exception 'Ce créneau est déjà passé.' using errcode = '22023';
    end if;
  end if;

  begin
    update public.leads
       set statut = 'rdv',
           rdv    = p_slot,
           rdv_at = current_date,
           rdv_honore = null,
           lease_by = null,
           lease_until = null
     where id = p_lead_id
     returning * into v_lead;
  exception when unique_violation then
    raise exception 'Ce créneau vient d''être pris.' using errcode = '23505';
  end;

  if v_lead.id is null then
    raise exception 'Fiche introuvable ou non accessible.' using errcode = '42501';
  end if;

  return v_lead;
end;
$$;

revoke execute on function public.book_slot(uuid, timestamptz) from public;
grant  execute on function public.book_slot(uuid, timestamptz) to authenticated;

-- ---------------------------------------------------------------- commissions
-- Calculées en base, sur l'encaissé, jamais sur le signé.

create function public.abo_mois(p_abo numeric, p_start date, p_ref date)
returns integer
language sql
immutable
as $$
  select case
    when coalesce(p_abo, 0) = 0 or p_start is null then 0
    else greatest(0, least(12,
      (extract(year from p_ref)::int - extract(year from p_start)::int) * 12
      + (extract(month from p_ref)::int - extract(month from p_start)::int)
      - (case when extract(day from p_ref) < extract(day from p_start) then 1 else 0 end)
      + 1
    ))
  end;
$$;

comment on function public.abo_mois is
  'Mois d''abonnement commissionnés, plafonnés à 12 (ABO_MOIS du prototype).';

-- Taux contractuels : 20 % audit, 15 % projet, 10 % abonnement pendant 12 mois.
create view public.v_commissions with (security_invoker = on) as
select
  d.lead_id,
  l.owner_id,
  public.abo_mois(d.abo, d.abo_start, current_date)                       as mois_abo,
  round(d.audit_in  * 0.20, 2)                                           as comm_audit,
  round(d.projet_in * 0.15, 2)                                           as comm_projet,
  round(d.abo * 0.10 * public.abo_mois(d.abo, d.abo_start, current_date), 2) as comm_abo,
  round(d.audit_in * 0.20 + d.projet_in * 0.15
        + d.abo * 0.10 * public.abo_mois(d.abo, d.abo_start, current_date), 2) as comm_total,
  greatest(0, round(d.audit_in * 0.20 + d.projet_in * 0.15
        + d.abo * 0.10 * public.abo_mois(d.abo, d.abo_start, current_date)
        - d.verse, 2))                                                   as comm_reste,
  d.audit_in + d.projet_in
    + d.abo * public.abo_mois(d.abo, d.abo_start, current_date)          as encaisse,
  d.perdu
from public.deals d
join public.leads l on l.id = d.lead_id;

comment on view public.v_commissions is
  'security_invoker : la vue hérite de la RLS de deals et leads. Un commercial '
  'n''y lit que ses propres affaires.';

grant select on public.v_commissions to authenticated;
