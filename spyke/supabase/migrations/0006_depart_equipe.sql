-- Spyke Prospection — départ d'un commercial
-- Décision : ses fiches repartent au vivier, son nom reste dans l'historique,
-- il ne peut plus se connecter. On désactive, on ne supprime pas.

-- Un compte désactivé ne lit plus rien, même si sa session est encore valide.
create function public.is_active()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.profiles p
    where p.id = (select auth.uid()) and p.actif
  );
$$;

revoke execute on function public.is_active() from public;
grant  execute on function public.is_active() to authenticated;

-- Les policies existantes gagnent cette condition.
drop policy leads_select on public.leads;
create policy leads_select on public.leads
  for select to authenticated
  using (
    public.is_admin()
    or (
      public.is_active()
      and (owner_id = (select auth.uid()) or owner_id is null)
    )
  );

drop policy leads_update on public.leads;
create policy leads_update on public.leads
  for update to authenticated
  using (
    public.is_admin()
    or (
      public.is_active()
      and (
        owner_id = (select auth.uid())
        or (
          owner_id is null
          and (lease_by is null or lease_by = (select auth.uid()) or lease_until <= now())
        )
      )
    )
  )
  with check (
    public.is_admin()
    or owner_id = (select auth.uid())
    or owner_id is null
  );

drop policy activities_insert on public.activities;
create policy activities_insert on public.activities
  for insert to authenticated
  with check (
    public.is_active()
    and author_id = (select auth.uid())
    and exists (select 1 from public.leads l where l.id = activities.lead_id)
  );

-- Retirer quelqu'un de l'équipe.
-- Les fiches encore en prospection repartent au vivier ; celles qui ont abouti
-- (RDV calé, argent encaissé) lui restent attachées, sinon ses commissions dues
-- disparaîtraient du tableau au moment même où il faut les lui verser.
create function public.retire_member(p_member_id uuid)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_liberees integer;
begin
  if not public.is_admin() then
    raise exception 'Seul le responsable retire quelqu''un de l''équipe.'
      using errcode = '42501';
  end if;

  if p_member_id = (select auth.uid()) then
    raise exception 'Tu ne peux pas te retirer toi-même.' using errcode = '22023';
  end if;

  update public.profiles set actif = false where id = p_member_id;
  if not found then
    raise exception 'Membre introuvable.' using errcode = 'P0002';
  end if;

  update public.leads
     set owner_id = null, lease_by = null, lease_until = null
   where owner_id = p_member_id
     and statut <> 'rdv'
     and not exists (select 1 from public.deals d where d.lead_id = leads.id);
  get diagnostics v_liberees = row_count;

  -- Les baux en cours tombent dans tous les cas.
  update public.leads set lease_by = null, lease_until = null
   where lease_by = p_member_id;

  return v_liberees;
end;
$$;

revoke execute on function public.retire_member(uuid) from public;
grant  execute on function public.retire_member(uuid) to authenticated;

comment on function public.retire_member is
  'À faire suivre côté application d''un bannissement du compte Supabase Auth : '
  'ici on coupe l''accès aux données, pas la possibilité de se connecter.';
