-- =====================================================================
--  ACTUALIZACIÓN 0039 — Nombre comercial por sucursal
--  Requiere haber ejecutado antes ACTUALIZAR_0038.sql.
--  Supabase → SQL Editor → pega todo → "Run". Se puede ejecutar más de una vez.
--   0039 · Una sucursal puede presentarse con su propio nombre en el
--          banner y en sus documentos (vacío = nombre del negocio).
-- =====================================================================

-- >>>>>>>>>>>>>>>>>>>> 0039_sucursal_nombre_comercial.sql
-- =====================================================================
-- 0039 · Nombre comercial por sucursal
--  · sucursales.nombre_comercial (opcional): si se llena, la sucursal se
--    presenta con ese nombre en el banner y en sus documentos (como si
--    fuera otro negocio). Vacío: se usa el nombre del negocio.
--  · La sesión lo incluye; sa_sucursales también.
-- =====================================================================

alter table public.sucursales add column if not exists nombre_comercial text;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'sucursales_nombre_comercial_largo') then
    alter table public.sucursales add constraint sucursales_nombre_comercial_largo
      check (nombre_comercial is null or length(nombre_comercial) <= 80);
  end if;
end $$;

create or replace function public.mi_sesion()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'usuario', jsonb_build_object('id', u.id, 'usuario', u.usuario, 'nombre', u.nombre,
                                  'rol', r.nombre, 'es_admin', r.es_admin,
                                  'sucursal_id', u.sucursal_id,
                                  'todas_sucursales', u.todas_sucursales or r.es_admin),
    'negocio', to_jsonb(n) - 'fel_config',
    'permisos', case when r.es_admin
                     then (select coalesce(jsonb_agg(clave), '[]') from public.permisos_catalogo)
                     else (select coalesce(jsonb_agg(permiso), '[]') from public.rol_permisos
                           where rol_id = r.id) end,
    'sucursales', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'nombre', s.nombre,
                                     'es_principal', s.es_principal, 'direccion', s.direccion,
                                     'telefono', s.telefono, 'nombre_comercial', s.nombre_comercial) order by s.es_principal desc, s.nombre), '[]')
                   from public.sucursales s
                   where s.negocio_id = n.id and s.activo and public.puedo_sucursal(s.id)),
    'sucursales_negocio', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'nombre', s.nombre,
                                     'es_principal', s.es_principal, 'direccion', s.direccion,
                                     'telefono', s.telefono, 'nombre_comercial', s.nombre_comercial, 'activo', s.activo)
                                     order by s.es_principal desc, s.nombre), '[]')
                   from public.sucursales s where s.negocio_id = n.id)
  )
  from public.usuarios u
  join public.roles r on r.id = u.rol_id
  join public.negocios n on n.id = u.negocio_id
  where u.id = auth.uid() and u.activo and n.activo
$$;

drop function if exists public.sa_sucursales(uuid);
create function public.sa_sucursales(p_negocio uuid)
returns table (id uuid, nombre text, direccion text, telefono text, es_principal boolean,
               activo boolean, eliminable boolean, uso text, creada timestamptz, nombre_comercial text)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.es_superadmin() then
    raise exception 'Solo el superadministrador' using errcode = '42501';
  end if;
  return query
  select x.id, x.nombre, x.direccion, x.telefono, x.es_principal, x.activo,
         (not x.es_principal and public._uso_sucursal(x.id) = '{}'::jsonb),
         case when x.es_principal then 'Es la sucursal principal'
              else public._texto_uso_sucursal(public._uso_sucursal(x.id)) end,
         x.created_at, x.nombre_comercial
  from public.sucursales x
  where x.negocio_id = p_negocio
  order by x.es_principal desc, x.activo desc, x.nombre;
end $$;
revoke execute on function public.sa_sucursales(uuid) from public, anon;
grant execute on function public.sa_sucursales(uuid) to authenticated;

notify pgrst, 'reload schema';
