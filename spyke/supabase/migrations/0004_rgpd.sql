-- Spyke Prospection — RGPD
-- La base contient des noms, des téléphones et des notes libres sur des dirigeants
-- identifiables. Base légale : intérêt légitime (prospection B2B).

-- Registre des effacements : ce qui reste quand la donnée est partie.
-- On y garde de quoi prouver l'effacement, pas de quoi ré-identifier la personne.
create table public.rgpd_erasures (
  id          uuid primary key default gen_random_uuid(),
  lead_hash   text not null,          -- sha256 du numéro normalisé, pour ne pas ré-importer
  motif       text not null check (motif in ('demande', 'conservation')),
  demande_le  date,
  efface_le   timestamptz not null default now(),
  efface_par  uuid references public.profiles (id) on delete set null
);

create unique index rgpd_erasures_hash_key on public.rgpd_erasures (lead_hash);

alter table public.rgpd_erasures enable row level security;
revoke all on public.rgpd_erasures from anon;

create policy rgpd_admin_all on public.rgpd_erasures
  for all to authenticated
  using (public.is_admin())
  with check (public.is_admin());

-- ---------------------------------------------------------------- droit d'accès

-- Répond à une demande d'accès : tout ce que la base sait d'une personne,
-- notes libres et historique compris.
create function public.export_lead(p_lead_id uuid)
returns jsonb
language sql
stable
security invoker            -- l'admin y a droit ; un commercial sur ses fiches
set search_path = public, extensions, pg_temp
as $$
  select jsonb_build_object(
    'fiche', to_jsonb(l) - 'lease_by' - 'lease_until' - 'owner_id',
    'commercial', (select p.nom from public.profiles p where p.id = l.owner_id),
    'historique', coalesce((
      select jsonb_agg(jsonb_build_object('date', a.date, 'action', a.label, 'par', a.author_nom)
                       order by a.date, a.created_at)
      from public.activities a where a.lead_id = l.id
    ), '[]'::jsonb),
    'exporte_le', now()
  )
  from public.leads l
  where l.id = p_lead_id;
$$;

grant execute on function public.export_lead(uuid) to authenticated;

-- ---------------------------------------------------------------- droit d'effacement

-- Efface une fiche à la demande de la personne : la fiche, son historique et
-- son affaire partent ensemble (les FK sont en on delete cascade).
create function public.forget_lead(p_lead_id uuid, p_demande_le date default current_date)
returns void
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
  v_tel text;
begin
  if not public.is_admin() then
    raise exception 'Seul le responsable traite une demande d''effacement.'
      using errcode = '42501';
  end if;

  select l.tel_norm into v_tel from public.leads l where l.id = p_lead_id;
  if not found then
    raise exception 'Fiche introuvable.' using errcode = 'P0002';
  end if;

  insert into public.rgpd_erasures (lead_hash, motif, demande_le, efface_par)
  values (
    encode(digest(coalesce(v_tel, p_lead_id::text), 'sha256'), 'hex'),
    'demande', p_demande_le, (select auth.uid())
  )
  on conflict (lead_hash) do nothing;

  delete from public.leads where id = p_lead_id;
end;
$$;

revoke execute on function public.forget_lead(uuid, date) from public;
grant  execute on function public.forget_lead(uuid, date) to authenticated;

-- ---------------------------------------------------------------- conservation

-- Durée de conservation : trois ans sans contact. Une fiche jamais appelée part
-- trois ans après son import.
create function public.purge_stale_leads(p_years integer default 3)
returns integer
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
  v_count integer := 0;
  v_row   record;
begin
  for v_row in
    select l.id, l.tel_norm
    from public.leads l
    where coalesce(l.last_contact_at, l.created_at::date)
          < (current_date - make_interval(years => p_years))
      and l.statut <> 'rdv'
      -- Un client qui a payé n'est plus un prospect : les pièces d'une relation
      -- commerciale relèvent de l'obligation comptable, pas de l'intérêt
      -- légitime de prospection. Purger ici effacerait aussi la commission.
      and not exists (
        select 1 from public.deals d
        where d.lead_id = l.id
          and (d.audit_in > 0 or d.projet_in > 0 or d.abo > 0)
      )
  loop
    insert into public.rgpd_erasures (lead_hash, motif)
    values (
      encode(digest(coalesce(v_row.tel_norm, v_row.id::text), 'sha256'), 'hex'),
      'conservation'
    )
    on conflict (lead_hash) do nothing;

    delete from public.leads where id = v_row.id;
    v_count := v_count + 1;
  end loop;

  return v_count;
end;
$$;

revoke execute on function public.purge_stale_leads(integer) from public;

comment on function public.purge_stale_leads is
  'À planifier une fois par jour. Un RDV calé n''est jamais purgé automatiquement.';

-- Planification (à activer une fois pg_cron disponible sur le projet) :
--   select cron.schedule('spyke-purge', '30 3 * * *', $$select public.purge_stale_leads(3)$$);
