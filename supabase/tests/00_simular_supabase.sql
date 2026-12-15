-- Simulación mínima de Supabase para probar las migraciones en un PostgreSQL local.
-- NO se ejecuta en Supabase (allá ya existe todo esto).
do $$ begin
  if not exists (select from pg_roles where rolname='anon') then create role anon nologin; end if;
  if not exists (select from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
  if not exists (select from pg_roles where rolname='service_role') then create role service_role nologin bypassrls; end if;
end $$;
create schema if not exists auth;
create table if not exists auth.users (id uuid primary key, email text unique, encrypted_password text);
create or replace function auth.uid() returns uuid language sql stable as
$$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated;
grant execute on function auth.uid() to anon, authenticated;
grant usage on schema public to anon, authenticated;
-- Igual que los proyectos nuevos de Supabase: SIN permisos automáticos sobre tablas nuevas
-- (los da explícitamente 0007_permisos_tablas.sql).
grant usage on schema public to service_role;
