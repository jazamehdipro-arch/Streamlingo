-- Reproduit localement le strict nécessaire de l'environnement Supabase
-- (rôles, schéma auth, privilèges par défaut) pour rejouer les migrations et les
-- tests RLS sur un Postgres nu. Ce fichier n'est PAS une migration.

create role anon          nologin;
create role authenticated nologin;
create role service_role  nologin bypassrls;

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

create schema if not exists auth;

create table auth.users (
  id                 uuid primary key,
  email              text,
  raw_user_meta_data jsonb not null default '{}'::jsonb,
  -- écrit uniquement par la clé de service, jamais par l'utilisateur
  raw_app_meta_data  jsonb not null default '{}'::jsonb
);

-- Identique à Supabase : l'identité vient du JWT porté par la session.
create function auth.uid() returns uuid
language sql stable
as $$
  select coalesce(
    nullif(current_setting('request.jwt.claim.sub', true), ''),
    nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub'
  )::uuid;
$$;

grant usage on schema public, extensions, auth to anon, authenticated, service_role;

-- Supabase accorde par défaut tous les droits de table à anon et authenticated ;
-- c'est bien la RLS, et elle seule, qui protège les données.
alter default privileges in schema public
  grant all on tables to anon, authenticated, service_role;
alter default privileges in schema public
  grant all on functions to anon, authenticated, service_role;
