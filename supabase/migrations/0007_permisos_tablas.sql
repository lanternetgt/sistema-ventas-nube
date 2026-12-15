-- =====================================================================
-- 0007_permisos_tablas.sql — Acceso a las tablas para la API de Supabase.
--
-- Los proyectos nuevos de Supabase ya no dan permisos automáticos sobre
-- las tablas creadas con SQL. Aquí se dan explícitamente:
--   - authenticated (usuarios con sesión): leer/escribir, SIEMPRE filtrado
--     por las reglas RLS (cada negocio solo ve lo suyo; ventas, stock, etc.
--     solo se escriben mediante las funciones del sistema).
--   - service_role (Edge Function "usuarios"): acceso completo.
--   - anon (sin sesión): NINGUNA tabla; solo la función negocio_publico().
-- =====================================================================

grant usage on schema public to anon, authenticated, service_role;

grant select, insert, update, delete on all tables in schema public to authenticated;
grant usage, select on all sequences in schema public to authenticated;

grant all on all tables in schema public to service_role;
grant all on all sequences in schema public to service_role;
grant execute on all functions in schema public to service_role;

revoke all on all tables in schema public from anon;

-- Tablas que se agreguen en el futuro
alter default privileges in schema public grant select, insert, update, delete on tables to authenticated;
alter default privileges in schema public grant usage, select on sequences to authenticated;
alter default privileges in schema public grant all on tables to service_role;
alter default privileges in schema public grant all on sequences to service_role;
