-- =====================================================================
--  ACTUALIZACIÓN 0033 — Endurecimiento de seguridad
--  Requiere haber ejecutado antes ACTUALIZAR_0032.sql.
--  Supabase → SQL Editor → pega todo → "Run". Se puede ejecutar más de una vez.
--   · Rechaza "NaN" e infinitos en todos los montos y cantidades.
--   · El ajuste de inventario no acepta una existencia negativa.
--   · Sin sesión solo se ve el nombre y logo del negocio; funciones internas
--     cerradas a la app; sin TRUNCATE/TRIGGER/REFERENCES desde la app; y lo
--     mismo como regla para todo lo que se cree en adelante.
--  Si aparece un aviso "tiene valores no numéricos", avísame: no detiene nada.
--  Después ejecuta VERIFICAR_SEGURIDAD.sql y revisa que todo salga ✅.
-- =====================================================================

-- >>>>>>>>>>>>>>>>>>>> 0033_endurecer_seguridad.sql
-- =====================================================================
--  0033 · Endurecimiento de seguridad (resultado de las pruebas de seguridad)
--  1. Ningún número guardado puede ser "NaN" ni infinito. Antes, una llamada
--     directa a la API con cantidad "NaN" registraba una venta con total NaN
--     y dejaba el stock en NaN. Ahora cualquier tabla lo rechaza.
--  2. El ajuste de inventario no acepta una existencia contada negativa.
--  3. Privilegios mínimos:
--     · sin sesión (anon) solo se puede consultar el nombre y logo del negocio;
--     · las funciones internas y de disparadores no se pueden llamar desde la app;
--     · nadie desde la app puede TRUNCATE / TRIGGER / REFERENCES en las tablas;
--     · lo mismo queda como regla por defecto para todo lo que se cree después,
--       aunque el proyecto tenga activado "exponer automáticamente" en Supabase.
-- =====================================================================

-- 1. Números válidos en todas las columnas numéricas -----------------------
do $$
declare c record; nombre text; condicion text;
begin
  for c in
    select col.table_name as t, col.column_name as col
    from information_schema.columns col
    join information_schema.tables tb on tb.table_schema = col.table_schema and tb.table_name = col.table_name
    where col.table_schema = 'public' and col.data_type = 'numeric' and tb.table_type = 'BASE TABLE'
  loop
    nombre := left(c.t || '_' || c.col, 52) || '_es_numero';
    if exists (select 1 from pg_constraint where conname = nombre and conrelid = format('public.%I', c.t)::regclass) then
      continue;
    end if;
    condicion := format('%1$I is null or (%1$I <> ''NaN''::numeric and %1$I <> ''Infinity''::numeric and %1$I <> ''-Infinity''::numeric)', c.col);
    execute format('alter table public.%I add constraint %I check (%s) not valid', c.t, nombre, condicion);
    begin
      execute format('alter table public.%I validate constraint %I', c.t, nombre);
    exception when check_violation then
      raise warning 'La tabla % tiene valores no numéricos en %: se rechazan los nuevos, revisa los existentes', c.t, c.col;
    end;
  end loop;
end $$;

-- 2. Ajuste de inventario ---------------------------------------------------
create or replace function public.ajustar_stock(
  p_sucursal uuid, p_producto uuid, p_cantidad_contada numeric, p_motivo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg    uuid := public.exigir_permiso('inventario.ajustar');
  v_actual numeric;
  v_delta  numeric;
  v_folio  text;
  v_costo  numeric;
begin
  if coalesce(trim(p_motivo), '') = '' then
    raise exception 'Indica el motivo del ajuste';
  end if;
  -- La existencia contada es un conteo físico: no puede ser negativa ni un valor no numérico
  if p_cantidad_contada is null or p_cantidad_contada < 0 or p_cantidad_contada = 'NaN'::numeric then
    raise exception 'Cantidad contada no válida';
  end if;
  if not public.puedo_sucursal(p_sucursal) then
    raise exception 'No tienes acceso a esa sucursal' using errcode = '42501';
  end if;
  if not exists (select 1 from public.productos where id = p_producto and negocio_id = v_neg) then
    raise exception 'Producto no encontrado';
  end if;

  select coalesce((select cantidad from public.stock
                   where sucursal_id = p_sucursal and producto_id = p_producto for update), 0)
  into v_actual;
  v_delta := p_cantidad_contada - v_actual;
  if v_delta = 0 then
    return jsonb_build_object('ajustado', false, 'stock', v_actual);
  end if;

  select costo_promedio into v_costo from public.productos where id = p_producto;
  v_folio := public.siguiente_folio(v_neg, 'ajuste', 'AJ');
  perform public._mover_stock(v_neg, p_sucursal, p_producto, v_delta, 'AJUSTE',
                              'ajuste', null, v_folio, v_costo, p_motivo, true);
  perform public.auditar(v_neg, 'ajuste_stock', 'stock', p_producto::text,
    jsonb_build_object('sucursal', p_sucursal, 'antes', v_actual, 'despues', p_cantidad_contada,
                       'motivo', p_motivo, 'folio', v_folio));
  return jsonb_build_object('ajustado', true, 'folio', v_folio, 'antes', v_actual,
                            'despues', p_cantidad_contada, 'diferencia', v_delta);
end $$;

-- 3. Privilegios mínimos ----------------------------------------------------
do $$
declare f record;
begin
  -- Conservar explícitamente lo que hoy puede llamar un usuario con sesión
  for f in select pr.oid::regprocedure as fn from pg_proc pr join pg_namespace n on n.oid = pr.pronamespace
           where n.nspname = 'public' and has_function_privilege('authenticated', pr.oid, 'execute')
             and pr.prorettype <> 'trigger'::regtype
             and pr.proname not like '\_%' and pr.proname not in ('auditar', 'siguiente_folio') loop
    execute format('grant execute on function %s to authenticated', f.fn);
  end loop;
  -- Funciones internas y de disparadores: nunca desde la app
  for f in select pr.oid::regprocedure as fn from pg_proc pr join pg_namespace n on n.oid = pr.pronamespace
           where n.nspname = 'public'
             and (pr.prorettype = 'trigger'::regtype or pr.proname like '\_%' or pr.proname in ('auditar', 'siguiente_folio')) loop
    execute format('revoke execute on function %s from authenticated', f.fn);
  end loop;
end $$;
revoke execute on all functions in schema public from public, anon;
grant execute on function public.negocio_publico(text) to anon;

revoke all on all tables in schema public from anon;
revoke all on all sequences in schema public from anon;
revoke truncate, references, trigger on all tables in schema public from authenticated;

-- Lo mismo para todo lo que se cree en adelante
alter default privileges in schema public revoke execute on functions from public, anon;
alter default privileges in schema public grant execute on functions to authenticated;
alter default privileges in schema public revoke all on tables from anon;
alter default privileges in schema public revoke all on sequences from anon;
alter default privileges in schema public revoke truncate, references, trigger on tables from authenticated;

notify pgrst, 'reload schema';
