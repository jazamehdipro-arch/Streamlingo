-- Spyke Prospection — verrouillage des droits d'exécution
--
-- Correctif. Les migrations précédentes faisaient « revoke execute ... from public »
-- en croyant fermer la porte. Sur Supabase ça ne suffit pas : le projet accorde
-- explicitement EXECUTE aux rôles anon et authenticated sur toute fonction créée
-- (alter default privileges). Retirer le droit de PUBLIC laisse donc les grants
-- nominatifs en place, et la fonction reste appelable via /rest/v1/rpc/.
--
-- Conséquence concrète avant ce correctif : purge_stale_leads() est en security
-- definer et n'a aucun contrôle d'accès dans son corps — elle comptait sur le
-- revoke. N'importe qui muni de la clé publique du site pouvait appeler
-- /rest/v1/rpc/purge_stale_leads?p_years=0 et vider toutes les fiches.

-- ------------------------------------------- fonctions purement internes
-- Fonctions de trigger et tâche d'entretien : elles n'ont rien à faire dans
-- l'API. Personne ne les appelle, sinon Postgres lui-même.

revoke all on function public.handle_new_user()      from public, anon, authenticated;
revoke all on function public.guard_lead_write()     from public, anon, authenticated;
revoke all on function public.guard_profile_write()  from public, anon, authenticated;
revoke all on function public.stamp_activity()       from public, anon, authenticated;
revoke all on function public.touch_updated_at()     from public, anon, authenticated;
revoke all on function public.purge_stale_leads(integer) from public, anon, authenticated;

-- Ceinture et bretelles sur la purge : même si un droit revenait par mégarde,
-- le corps refuse désormais un appelant qui n'est pas le responsable ou la
-- tâche planifiée.
create or replace function public.purge_stale_leads(p_years integer default 3)
returns integer
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
  v_count integer := 0;
  v_row   record;
begin
  if (select auth.uid()) is not null and not public.is_admin() then
    raise exception 'Purge réservée au responsable.' using errcode = '42501';
  end if;
  if (select auth.uid()) is null
     and current_user not in ('postgres', 'supabase_admin', 'service_role') then
    raise exception 'Purge réservée à la tâche planifiée.' using errcode = '42501';
  end if;

  for v_row in
    select l.id, l.tel_norm
    from public.leads l
    where coalesce(l.last_contact_at, l.created_at::date)
          < (current_date - make_interval(years => p_years))
      and l.statut <> 'rdv'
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

revoke all on function public.purge_stale_leads(integer) from public, anon, authenticated;

-- ------------------------------------------- fonctions de l'application
-- Appelables par une personne connectée, et par elle seule. Chacune fait déjà
-- son propre contrôle, mais le rôle anon n'a aucune raison d'y accéder.

revoke all on function public.is_admin()          from public, anon;
revoke all on function public.is_active()         from public, anon;
revoke all on function public.next_lead(text, uuid[])                    from public, anon;
revoke all on function public.release_lead(uuid)                         from public, anon;
revoke all on function public.book_slot(uuid, timestamptz)               from public, anon;
revoke all on function public.booked_slots(timestamptz, timestamptz)     from public, anon;
revoke all on function public.export_lead(uuid)                          from public, anon;
revoke all on function public.forget_lead(uuid, date)                    from public, anon;
revoke all on function public.retire_member(uuid)                        from public, anon;

grant execute on function public.is_admin()                              to authenticated;
grant execute on function public.is_active()                             to authenticated;
grant execute on function public.next_lead(text, uuid[])                 to authenticated;
grant execute on function public.release_lead(uuid)                      to authenticated;
grant execute on function public.book_slot(uuid, timestamptz)            to authenticated;
grant execute on function public.booked_slots(timestamptz, timestamptz)  to authenticated;
grant execute on function public.export_lead(uuid)                       to authenticated;
grant execute on function public.forget_lead(uuid, date)                 to authenticated;
grant execute on function public.retire_member(uuid)                     to authenticated;

-- equipe_vide reste ouverte à anon : l'écran de connexion doit savoir s'il faut
-- proposer « Premier démarrage », avant toute session. Elle ne renvoie qu'un
-- booléen, pas une donnée.

-- ------------------------------------------- search_path des fonctions simples
-- Sans search_path figé, quelqu'un capable de créer un schéma pourrait détourner
-- un nom de fonction ou d'opérateur. Ces fonctions sont pures, mais autant fermer.

alter function public.tel_normalise(text)                    set search_path = pg_catalog, pg_temp;
alter function public.lead_rank(public.lead_statut, public.lead_prio, date, date)
                                                             set search_path = pg_catalog, pg_temp;
alter function public.abo_mois(numeric, date, date)          set search_path = pg_catalog, pg_temp;
alter function public.lease_duration()                       set search_path = pg_catalog, pg_temp;
alter function public.spyke_tz()                             set search_path = pg_catalog, pg_temp;
alter function public.slot_at(date, text)                    set search_path = public, pg_temp;
alter function public.touch_updated_at()                     set search_path = pg_catalog, pg_temp;
