-- Spyke Prospection — Row Level Security
-- Règle de lecture : « rien n'est visible par défaut ». Chaque policy est nommée
-- to authenticated, donc le rôle anon (clé publique sans session) ne voit rien.

alter table public.profiles     enable row level security;
alter table public.leads        enable row level security;
alter table public.activities   enable row level security;
alter table public.deals        enable row level security;
alter table public.availability enable row level security;
alter table public.settings     enable row level security;

-- Aucune de ces tables n'est destinée au rôle anon.
revoke all on public.profiles, public.leads, public.activities,
              public.deals, public.availability, public.settings from anon;

-- ---------------------------------------------------------------- profiles
-- Un commercial ne voit que sa propre fiche. L'admin voit l'équipe.

create policy profiles_select on public.profiles
  for select to authenticated
  using (id = (select auth.uid()) or public.is_admin());

create policy profiles_update_self on public.profiles
  for update to authenticated
  using (id = (select auth.uid()))
  with check (id = (select auth.uid()));

create policy profiles_admin_all on public.profiles
  for all to authenticated
  using (public.is_admin())
  with check (public.is_admin());

-- Un commercial peut renommer sa fiche, pas se promouvoir.
create function public.guard_profile_write()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if public.is_admin() then
    return new;
  end if;
  if new.role is distinct from old.role or new.actif is distinct from old.actif then
    raise exception 'Seul le responsable modifie les rôles.' using errcode = '42501';
  end if;
  return new;
end;
$$;

create trigger profiles_guard before update on public.profiles
  for each row execute function public.guard_profile_write();

-- ---------------------------------------------------------------- leads
--
-- Lecture   : ses fiches + le vivier commun (owner_id null). L'admin voit tout.
-- Écriture  : idem, sauf qu'une fiche réservée par un autre commercial est
--             intouchable tant que le bail court (critère 2, côté serveur).
-- Le with check impose owner_id = soi : toute écriture s'approprie la fiche
-- (« un lead devient sien dès qu'il le travaille ») et personne ne peut ni
-- céder une fiche à un tiers, ni la relâcher dans le vivier.

create policy leads_select on public.leads
  for select to authenticated
  using (
    public.is_admin()
    or owner_id = (select auth.uid())
    or owner_id is null
  );

create policy leads_update on public.leads
  for update to authenticated
  using (
    public.is_admin()
    or owner_id = (select auth.uid())
    or (
      owner_id is null
      and (lease_by is null or lease_by = (select auth.uid()) or lease_until <= now())
    )
  )
  with check (
    public.is_admin()
    or owner_id = (select auth.uid())
    -- owner_id null reste accepté : une écriture qui ne travaille pas la fiche
    -- (pose de bail, rejeu hors ligne d'une modification déjà appliquée) ne doit
    -- pas échouer. L'intégrité de owner_id est tenue par guard_lead_write(),
    -- qui décide seul de la valeur écrite.
    or owner_id is null
  );

-- Import CSV et suppression RGPD : responsable uniquement.
create policy leads_insert_admin on public.leads
  for insert to authenticated
  with check (public.is_admin());

create policy leads_delete_admin on public.leads
  for delete to authenticated
  using (public.is_admin());

-- Les colonnes issues du CSV ne se modifient pas au téléphone ; l'appropriation
-- est posée par le serveur et non par le client.
create function public.guard_lead_write()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if public.is_admin() then
    return new;
  end if;

  -- Appropriation automatique. « Un lead devient sien dès qu'il le travaille :
  -- premier appel passé ou premier statut posé. » Poser un bail sur la fiche
  -- pour la lire dans la file n'est pas la travailler : ça ne l'approprie pas.
  if old.owner_id is null then
    if (new.statut, new.rappel, new.contact, new.notes, new.rdv, new.rdv_honore)
         is distinct from
       (old.statut, old.rappel, old.contact, old.notes, old.rdv, old.rdv_honore)
       or (old.first_call is null and new.first_call is not null)
    then
      new.owner_id := (select auth.uid());
    end if;
  else
    -- Ni cession à un tiers, ni remise au vivier : seul l'admin redistribue.
    new.owner_id := old.owner_id;
  end if;

  -- Référentiel importé : lecture seule.
  new.secteur     := old.secteur;
  new.nom         := old.nom;
  new.tel         := old.tel;
  new.ville       := old.ville;
  new.cp          := old.cp;
  new.adresse     := old.adresse;
  new.prio        := old.prio;
  new.note_google := old.note_google;
  new.nb_avis     := old.nb_avis;
  new.created_at  := old.created_at;

  return new;
end;
$$;

create trigger leads_guard before update on public.leads
  for each row execute function public.guard_lead_write();

-- ---------------------------------------------------------------- activities
-- Journal en ajout seul : on ne réécrit pas un historique daté et signé.

create policy activities_select on public.activities
  for select to authenticated
  using (
    exists (select 1 from public.leads l where l.id = activities.lead_id)
  );

create policy activities_insert on public.activities
  for insert to authenticated
  with check (
    author_id = (select auth.uid())
    and exists (select 1 from public.leads l where l.id = activities.lead_id)
  );

create policy activities_admin_write on public.activities
  for all to authenticated
  using (public.is_admin())
  with check (public.is_admin());

-- La sous-requête sur leads passe elle-même par la RLS de leads :
-- une activité n'est visible que si sa fiche l'est.

-- Le nom d'auteur est figé par le serveur, pas déclaré par le client.
create function public.stamp_activity()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_nom text;
begin
  select p.nom into v_nom from public.profiles p where p.id = new.author_id;
  new.author_nom := coalesce(v_nom, 'Inconnu');

  update public.leads
     set last_contact_at = greatest(coalesce(last_contact_at, new.date), new.date),
         first_call = case
                        when new.label = 'Appel passé' then least(coalesce(first_call, new.date), new.date)
                        else first_call
                      end
   where id = new.lead_id;

  return new;
end;
$$;

create trigger activities_stamp before insert on public.activities
  for each row execute function public.stamp_activity();

-- ---------------------------------------------------------------- deals
-- Critère 5 : le commercial voit ce que l'affaire lui rapporte, rien de plus.

create policy deals_select on public.deals
  for select to authenticated
  using (
    public.is_admin()
    or exists (
      select 1 from public.leads l
      where l.id = deals.lead_id and l.owner_id = (select auth.uid())
    )
  );

create policy deals_admin_write on public.deals
  for all to authenticated
  using (public.is_admin())
  with check (public.is_admin());

-- ---------------------------------------------------------------- availability
-- Lisible par l'équipe (pour caler un RDV), modifiable par le responsable seul.

create policy availability_select on public.availability
  for select to authenticated
  using (true);

create policy availability_admin_write on public.availability
  for all to authenticated
  using (public.is_admin())
  with check (public.is_admin());

-- ---------------------------------------------------------------- settings

create policy settings_admin_all on public.settings
  for all to authenticated
  using (public.is_admin())
  with check (public.is_admin());
