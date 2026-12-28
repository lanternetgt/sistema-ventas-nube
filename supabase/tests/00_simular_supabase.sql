-- Simulación mínima de Supabase para probar las migraciones en un PostgreSQL local.
-- NO se ejecuta en Supabase (allá ya existe todo esto).
do $$ begin
  if not exists (select from pg_roles where rolname='anon') then create role anon nologin; end if;
  if not exists (select from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
  if not exists (select from pg_roles where rolname='service_role') then create role service_role nologin bypassrls; end if;
end $$;
create schema if not exists auth;
create table if not exists auth.users (id uuid primary key, email text unique, encrypted_password text);
alter table auth.users add column if not exists raw_user_meta_data jsonb,
  add column if not exists last_sign_in_at timestamptz, add column if not exists updated_at timestamptz;
create table if not exists auth.identities (id uuid primary key default gen_random_uuid(), user_id uuid not null,
  provider text not null default 'email', identity_data jsonb, updated_at timestamptz);
create or replace function auth.uid() returns uuid language sql stable as
$$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
-- auth.jwt(): en las pruebas el nivel de verificación ('aal1'/'aal2') se indica con request.jwt.claim.aal
create or replace function auth.jwt() returns jsonb language sql stable as
$$ select jsonb_build_object('sub', current_setting('request.jwt.claim.sub', true),
                             'aal', coalesce(nullif(current_setting('request.jwt.claim.aal', true), ''), 'aal1')) $$;
-- Sesiones abiertas (en Supabase las maneja el servicio de autenticación; cerrar sesión o cambiar la clave las borra)
create table if not exists auth.sessions (id uuid primary key, user_id uuid not null, created_at timestamptz not null default now());
-- Factores de verificación en dos pasos (en Supabase los maneja el servicio de autenticación)
create table if not exists auth.mfa_factors (
  id uuid primary key default gen_random_uuid(), user_id uuid not null, friendly_name text,
  factor_type text not null default 'totp', status text not null default 'unverified');
grant execute on function auth.jwt() to anon, authenticated;
grant usage on schema auth to anon, authenticated;
grant execute on function auth.uid() to anon, authenticated;
grant usage on schema public to anon, authenticated;
-- Igual que los proyectos nuevos de Supabase: SIN permisos automáticos sobre tablas nuevas
-- (los da explícitamente 0007_permisos_tablas.sql).
grant usage on schema public to service_role;
