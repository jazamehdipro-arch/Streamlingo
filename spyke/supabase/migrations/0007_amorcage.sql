-- Spyke Prospection — amorçage et création des accès
-- Qui a le droit d'obtenir une fiche d'équipe, et donc de voir quoi que ce soit.

-- L'écran de connexion doit savoir s'il faut proposer « Premier démarrage » ou
-- « Ton espace », avant toute session. C'est la seule chose que l'application
-- révèle sans être connectée : si l'outil est déjà en service ou non.
create function public.equipe_vide()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select not exists (select 1 from public.profiles);
$$;

revoke execute on function public.equipe_vide() from public;
grant  execute on function public.equipe_vide() to anon, authenticated;

-- Un compte créé tout seul depuis l'extérieur ne reçoit pas de fiche d'équipe,
-- donc ne lit rien : sans ligne dans profiles, is_active() est faux et toutes
-- les policies retombent à zéro.
--
-- Deux portes seulement :
--   1. le tout premier compte, qui devient responsable ;
--   2. un compte créé par le responsable avec la clé de service, reconnaissable
--      à son app_metadata — que l'utilisateur ne peut pas écrire lui-même,
--      contrairement à user_metadata.
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_premier boolean;
  v_invite  text;
  v_nom     text;
begin
  select not exists (select 1 from public.profiles) into v_premier;
  v_invite := new.raw_app_meta_data ->> 'spyke_role';

  if not v_premier and v_invite is null then
    -- Compte inerte : il existe côté Auth, il ne voit rien côté données.
    return new;
  end if;

  v_nom := coalesce(
    nullif(btrim(new.raw_user_meta_data ->> 'nom'), ''),
    split_part(new.email, '@', 1)
  );

  insert into public.profiles (id, nom, role)
  values (
    new.id,
    v_nom,
    case
      when v_premier then 'admin'
      when v_invite = 'admin' then 'admin'
      else 'commercial'
    end::public.user_role
  )
  on conflict (id) do nothing;

  return new;
end;
$$;
