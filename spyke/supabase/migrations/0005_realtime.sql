-- Spyke Prospection — Realtime
-- Remplace le rafraîchissement toutes les 45 s du prototype : le responsable voit
-- les statuts avancer en direct. Les évènements Realtime passent par la RLS, donc
-- un commercial ne reçoit que les changements sur ses fiches et le vivier.

do $$
begin
  if not exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    -- absent en local ; sur Supabase la publication existe déjà
    create publication supabase_realtime;
  end if;
end $$;

alter publication supabase_realtime add table public.leads;

-- Realtime doit pouvoir évaluer les policies sur l'ancienne ligne aussi
-- (une fiche qui sort du vivier doit disparaître de l'écran des autres).
alter table public.leads replica identity full;
