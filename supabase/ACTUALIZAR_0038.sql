-- =====================================================================
--  ACTUALIZACIÓN 0038 — Gestión de sucursales
--  Requiere haber ejecutado antes ACTUALIZAR_0037.sql.
--  Supabase → SQL Editor → pega todo → "Run". Se puede ejecutar más de una vez.
--   0038 · Dirección y teléfono por sucursal en recibos, cotizaciones,
--          envíos y abonos (carta y térmica). La principal no se inactiva.
--          Eliminar solo sucursales que nunca se usaron (negocio o
--          plataforma). El superadmin ve, activa e inactiva sucursales.
-- =====================================================================

-- >>>>>>>>>>>>>>>>>>>> 0038_sucursales_gestion.sql
-- =====================================================================
-- 0038 · Gestión de sucursales
--  · La sesión trae la dirección y el teléfono de cada sucursal (para la
--    pantalla, recibos, cotizaciones, envíos y abonos de ambos tamaños).
--  · La sucursal principal nunca se inactiva.
--  · eliminar_sucursal(): solo si NUNCA se usó (sin ventas, ingresos,
--    movimientos, traslados, cotizaciones, abonos, envíos, gastos, cortes
--    ni existencias, y sin usuarios que la tengan como su sucursal).
--    La puede usar el administrador del negocio (config.editar) o el
--    superadmin. Si tiene historial, el mensaje dice qué tiene.
--  · Superadmin: ver las sucursales de un negocio y activarlas/inactivarlas.
-- =====================================================================

-- ---------------------------------------------------------------------
-- Sesión: sucursales con sus datos
--  · sucursales: las que el usuario puede usar (activas), para el selector
--  · sucursales_negocio: todas las del negocio con sus datos de contacto,
--    para reimprimir documentos de cualquier sucursal (aunque esté inactiva)
-- ---------------------------------------------------------------------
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
                                     'telefono', s.telefono) order by s.es_principal desc, s.nombre), '[]')
                   from public.sucursales s
                   where s.negocio_id = n.id and s.activo and public.puedo_sucursal(s.id)),
    'sucursales_negocio', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'nombre', s.nombre,
                                     'es_principal', s.es_principal, 'direccion', s.direccion,
                                     'telefono', s.telefono, 'activo', s.activo)
                                     order by s.es_principal desc, s.nombre), '[]')
                   from public.sucursales s where s.negocio_id = n.id)
  )
  from public.usuarios u
  join public.roles r on r.id = u.rol_id
  join public.negocios n on n.id = u.negocio_id
  where u.id = auth.uid() and u.activo and n.activo
$$;

-- ---------------------------------------------------------------------
-- La principal no se inactiva ni deja de ser principal
-- ---------------------------------------------------------------------
create or replace function public.tg_sucursales_principal()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if old.es_principal and (not new.activo or not new.es_principal) then
    raise exception 'La sucursal principal no se puede inactivar' using errcode = 'P0001';
  end if;
  if new.es_principal and not old.es_principal then
    raise exception 'No se puede cambiar la sucursal principal' using errcode = 'P0001';
  end if;
  new.negocio_id := old.negocio_id;
  return new;
end $$;
revoke execute on function public.tg_sucursales_principal() from public, anon, authenticated;
drop trigger if exists sucursales_principal on public.sucursales;
create trigger sucursales_principal before update on public.sucursales
  for each row execute function public.tg_sucursales_principal();

-- ---------------------------------------------------------------------
-- Uso de una sucursal: qué registros la mencionan (interna)
-- ---------------------------------------------------------------------
create or replace function public._uso_sucursal(p_sucursal uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'ventas',        nullif((select count(*) from public.ventas where sucursal_id = p_sucursal), 0),
    'ingresos',      nullif((select count(*) from public.compras where sucursal_id = p_sucursal), 0),
    'movimientos',   nullif((select count(*) from public.movimientos where sucursal_id = p_sucursal), 0),
    'traslados',     nullif((select count(*) from public.traslados where origen_id = p_sucursal or destino_id = p_sucursal), 0),
    'cotizaciones',  nullif((select count(*) from public.cotizaciones where sucursal_id = p_sucursal), 0),
    'abonos',        nullif((select count(*) from public.abonos where sucursal_id = p_sucursal), 0),
    'envios',        nullif((select count(*) from public.envios where sucursal_id = p_sucursal), 0),
    'gastos',        nullif((select count(*) from public.gastos where sucursal_id = p_sucursal), 0),
    'cortes',        nullif((select count(*) from public.cortes_caja where sucursal_id = p_sucursal), 0),
    'existencias',   nullif((select count(*) from public.stock where sucursal_id = p_sucursal and cantidad <> 0), 0),
    'usuarios',      nullif((select count(*) from public.usuarios where sucursal_id = p_sucursal), 0)
  ))
$$;
revoke execute on function public._uso_sucursal(uuid) from public, anon, authenticated;

create or replace function public._texto_uso_sucursal(p_uso jsonb)
returns text language sql immutable set search_path = public as $$
  select string_agg(format('%s %s', p_uso->>k.clave, k.texto), ', ' order by k.n)
  from unnest(
    array['ventas', 'ingresos', 'cotizaciones', 'abonos', 'envios', 'traslados', 'movimientos', 'existencias', 'gastos', 'cortes', 'usuarios'],
    array['venta(s)', 'ingreso(s)', 'cotización(es)', 'abono(s)', 'envío(s)', 'traslado(s)', 'movimiento(s) de inventario',
          'producto(s) con existencia', 'gasto(s)', 'corte(s) de caja', 'usuario(s) que la tienen como su sucursal']
  ) with ordinality as k(clave, texto, n)
  where p_uso ? k.clave
$$;
revoke execute on function public._texto_uso_sucursal(jsonb) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- Eliminar una sucursal que nunca se usó
-- ---------------------------------------------------------------------
create or replace function public.eliminar_sucursal(p_sucursal uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s public.sucursales%rowtype; v_uso jsonb; v_texto text; v_super boolean := public.es_superadmin();
begin
  select * into s from public.sucursales where id = p_sucursal for update;
  if s.id is null then raise exception 'Sucursal no encontrada'; end if;
  if not v_super then
    if s.negocio_id is distinct from public.mi_negocio() then
      raise exception 'Sucursal no encontrada';
    end if;
    perform public.exigir_permiso('config.editar');
  end if;
  if s.es_principal then
    raise exception 'La sucursal principal no se puede eliminar';
  end if;
  perform 1 from public.negocios where id = s.negocio_id for update;   -- nadie registra en ella mientras tanto
  v_uso := public._uso_sucursal(p_sucursal);
  if v_uso <> '{}'::jsonb then
    v_texto := public._texto_uso_sucursal(v_uso);
    raise exception 'No se puede eliminar "%": tiene %. Solo se puede inactivar.', s.nombre, v_texto
      using errcode = 'P0001';
  end if;
  delete from public.sucursales where id = p_sucursal;   -- usuario_sucursales y stock en cero se van con ella
  insert into public.auditoria (negocio_id, usuario_id, accion, tabla, registro_id, detalle)
  values (s.negocio_id, auth.uid(), 'eliminar_sucursal', 'sucursales', s.id::text,
          jsonb_build_object('nombre', s.nombre, 'direccion', s.direccion, 'telefono', s.telefono,
                             'desde', case when v_super then 'plataforma' else 'negocio' end));
  return jsonb_build_object('eliminada', true, 'nombre', s.nombre);
end $$;
revoke execute on function public.eliminar_sucursal(uuid) from public, anon;
grant execute on function public.eliminar_sucursal(uuid) to authenticated;

-- Para la pantalla Configuración: qué sucursales se podrían eliminar
create or replace function public.uso_sucursales()
returns table (sucursal_id uuid, eliminable boolean, uso text)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('config.editar');
begin
  return query
  select x.id, (not x.es_principal and public._uso_sucursal(x.id) = '{}'::jsonb),
         case when x.es_principal then 'Es la sucursal principal'
              else public._texto_uso_sucursal(public._uso_sucursal(x.id)) end
  from public.sucursales x where x.negocio_id = v_neg;
end $$;
revoke execute on function public.uso_sucursales() from public, anon;
grant execute on function public.uso_sucursales() to authenticated;

-- ---------------------------------------------------------------------
-- Superadmin: sucursales de un negocio y activar/inactivar
-- ---------------------------------------------------------------------
create or replace function public.sa_sucursales(p_negocio uuid)
returns table (id uuid, nombre text, direccion text, telefono text, es_principal boolean,
               activo boolean, eliminable boolean, uso text, creada timestamptz)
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
         x.created_at
  from public.sucursales x
  where x.negocio_id = p_negocio
  order by x.es_principal desc, x.activo desc, x.nombre;
end $$;
revoke execute on function public.sa_sucursales(uuid) from public, anon;
grant execute on function public.sa_sucursales(uuid) to authenticated;

create or replace function public.sa_activar_sucursal(p_sucursal uuid, p_activo boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s public.sucursales%rowtype;
begin
  if not public.es_superadmin() then
    raise exception 'Solo el superadministrador' using errcode = '42501';
  end if;
  select * into s from public.sucursales where id = p_sucursal;
  if s.id is null then raise exception 'Sucursal no encontrada'; end if;
  update public.sucursales set activo = p_activo where id = p_sucursal;   -- límite del plan y principal: disparadores
  insert into public.auditoria (negocio_id, usuario_id, accion, tabla, registro_id, detalle)
  values (s.negocio_id, auth.uid(), case when p_activo then 'activar_sucursal' else 'inactivar_sucursal' end,
          'sucursales', s.id::text, jsonb_build_object('nombre', s.nombre, 'desde', 'plataforma'));
  return jsonb_build_object('activo', p_activo, 'nombre', s.nombre);
end $$;
revoke execute on function public.sa_activar_sucursal(uuid, boolean) from public, anon;
grant execute on function public.sa_activar_sucursal(uuid, boolean) to authenticated;

notify pgrst, 'reload schema';
