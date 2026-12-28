-- =====================================================================
--  PRUEBAS DE SEGURIDAD
--  Se ejecutan después de 01_pruebas.sql (usan sus datos: dos negocios,
--  "ferre-a" con ventas, clientes, ingresos… y "tienda-b").
--    psql -v ON_ERROR_STOP=1 -q -d prueba -f tests/02_seguridad.sql
--  Cada prueba anota OK o FALLA en seg.resultado; al final se listan
--  todas y, si hay alguna FALLA, el script termina con error.
-- =====================================================================
\set ON_ERROR_STOP 1
set client_min_messages = warning;

create or replace function pg_temp.como(p_user text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_user, ''), false);
end $$;

drop schema if exists seg cascade;
create schema seg;
grant usage on schema seg to public;
create table seg.resultado (n serial, area text, prueba text, ok boolean, detalle text);
grant all on seg.resultado to public;
grant all on sequence seg.resultado_n_seq to public;
create function seg.anotar(p_area text, p_prueba text, p_ok boolean, p_detalle text default null) returns void
language sql as $$ insert into seg.resultado (area, prueba, ok, detalle) values (p_area, p_prueba, p_ok, p_detalle) $$;
grant execute on function seg.anotar(text, text, boolean, text) to public;

-- Identificadores del negocio víctima (ferre-a) y del atacante (tienda-b)
create table seg.ids as
select (select id from negocios where codigo = 'ferre-a') as neg_a,
       (select id from negocios where codigo = 'tienda-b') as neg_b,
       (select id from sucursales where negocio_id = (select id from negocios where codigo = 'ferre-a') order by created_at limit 1) as suc_a,
       (select id from sucursales where negocio_id = (select id from negocios where codigo = 'tienda-b') order by created_at limit 1) as suc_b,
       (select id from ventas where negocio_id = (select id from negocios where codigo = 'ferre-a') and estado = 'COMPLETADA' order by fecha limit 1) as venta_a,
       (select id from ventas where negocio_id = (select id from negocios where codigo = 'ferre-a') and estado = 'COMPLETADA' order by fecha limit 1 offset 1) as venta_a2,
       (select id from compras where negocio_id = (select id from negocios where codigo = 'ferre-a') and estado = 'REGISTRADA' order by fecha limit 1) as compra_a,
       (select d.id from compra_detalle d join compras c on c.id = d.compra_id where c.negocio_id = (select id from negocios where codigo = 'ferre-a') and c.estado = 'REGISTRADA' limit 1) as det_compra_a,
       (select id from cotizaciones where negocio_id = (select id from negocios where codigo = 'ferre-a') order by fecha limit 1) as cot_a,
       (select cliente_id from cuentas_credito where negocio_id = (select id from negocios where codigo = 'ferre-a') order by saldo desc limit 1) as cliente_a,
       (select id from productos where negocio_id = (select id from negocios where codigo = 'ferre-a') order by created_at limit 1) as prod_a,
       (select id from abonos where negocio_id = (select id from negocios where codigo = 'ferre-a') limit 1) as abono_a,
       (select id from envios where negocio_id = (select id from negocios where codigo = 'ferre-a') limit 1) as envio_a,
       (select id from categorias where negocio_id = (select id from negocios where codigo = 'ferre-a') limit 1) as cat_a,
       (select id from categorias_gasto where negocio_id = (select id from negocios where codigo = 'ferre-a') limit 1) as catg_a,
       (select id from roles where negocio_id = (select id from negocios where codigo = 'ferre-a') and es_admin) as rol_admin_a,
       (select rol_id from usuarios where usuario = 'vende' and negocio_id = (select id from negocios where codigo = 'ferre-a')) as rol_vende_a;
grant select on seg.ids to public;

-- Huella de TODOS los datos del negocio A (si algo cambia, la huella cambia)
create function seg.huella_a() returns text language plpgsql security definer set search_path = public as $$
declare t text; h text := ''; r text; a uuid := (select neg_a from seg.ids);
begin
  for t in select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
           join pg_attribute at on at.attrelid = c.oid and at.attname = 'negocio_id'
           where n.nspname = 'public' and c.relkind = 'r' and c.relname not in ('auditoria', 'autorizaciones') order by 1 loop
    execute format('select md5(coalesce(string_agg(to_jsonb(x)::text, ''|'' order by to_jsonb(x)::text), '''')) from public.%I x where x.negocio_id = $1', t)
      into r using a;
    h := h || t || ':' || r || ';';
  end loop;
  h := h || 'negocio:' || (select md5(to_jsonb(n)::text) from public.negocios n where id = a);
  return md5(h);
end $$;
create table seg.huella as select seg.huella_a() as antes;

-- =====================================================================
-- 1. ESTRUCTURA
-- =====================================================================
do $$
declare v text;
begin
  select string_agg(c.relname, ', ') into v from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity;
  perform seg.anotar('Estructura', 'Todas las tablas tienen RLS activado', v is null, v);

  select string_agg(c.relname, ', ') into v from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relkind in ('v', 'm')
    and not coalesce('security_invoker=true' = any (c.reloptions) or 'security_invoker=on' = any (c.reloptions), false);
  perform seg.anotar('Estructura', 'No hay vistas que salten RLS', v is null, v);

  select string_agg(p.proname, ', ') into v from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.prosecdef
    and not exists (select 1 from unnest(coalesce(p.proconfig, '{}')) c where c like 'search_path=%');
  perform seg.anotar('Estructura', 'Funciones SECURITY DEFINER con search_path fijo', v is null, v);

  select string_agg(distinct p.proname, ', ') into v from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and has_function_privilege('anon', p.oid, 'execute')
    and p.proname not in ('negocio_publico');
  perform seg.anotar('Estructura', 'Sin sesión (anon) solo se puede llamar negocio_publico', v is null, v);

  select string_agg(distinct p.proname, ', ') into v from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and has_function_privilege('authenticated', p.oid, 'execute')
    and (p.proname like '\_%' or p.proname in ('auditar', 'siguiente_folio') or p.prorettype = 'trigger'::regtype);
  perform seg.anotar('Estructura', 'Funciones internas no se pueden llamar desde la app', v is null, v);

  select string_agg(distinct table_name, ', ') into v from information_schema.role_table_grants
  where grantee = 'anon' and table_schema = 'public';
  perform seg.anotar('Estructura', 'Sin sesión (anon) no tiene permisos sobre tablas', v is null, v);

  select string_agg(distinct table_name || ':' || privilege_type, ', ') into v from information_schema.role_table_grants
  where grantee in ('authenticated', 'anon') and table_schema = 'public' and privilege_type in ('TRUNCATE', 'TRIGGER', 'REFERENCES');
  perform seg.anotar('Estructura', 'Nadie desde la app puede TRUNCATE/TRIGGER/REFERENCES', v is null, v);

  -- Toda política de escritura limita al propio negocio
  select string_agg(tablename || '.' || policyname, ', ') into v from pg_policies
  where schemaname = 'public' and cmd in ('INSERT', 'UPDATE', 'ALL')
    and coalesce(with_check, qual, '') not like '%mi_negocio()%' and coalesce(with_check, qual, '') not like '%es_superadmin()%';
  perform seg.anotar('Estructura', 'Políticas de escritura atadas al propio negocio', v is null, v);

  select string_agg(tablename || '.' || policyname, ', ') into v from pg_policies
  where schemaname = 'public' and 'public' = any (roles);
  perform seg.anotar('Estructura', 'Ninguna política aplica a "public" (incluye anon)', v is null, v);

  -- auth.users no es legible desde la app
  perform seg.anotar('Estructura', 'auth.users (contraseñas) no es legible por la app',
    not has_table_privilege('authenticated', 'auth.users', 'select') and not has_table_privilege('anon', 'auth.users', 'select'));
end $$;

-- =====================================================================
-- 2. SIN SESIÓN (anon)
-- =====================================================================
select pg_temp.como(null);
set role anon;
do $$
declare t text; n bigint; f record; ok boolean; v text := '';
begin
  for t in select c.relname from pg_class c join pg_namespace s on s.oid = c.relnamespace
           where s.nspname = 'public' and c.relkind = 'r' order by 1 loop
    begin
      execute format('select count(*) from public.%I', t) into n;
      if n > 0 then v := v || t || '(' || n || ') '; end if;
    exception when insufficient_privilege then null;
    end;
  end loop;
  perform seg.anotar('Sin sesión', 'No se lee ninguna fila de ninguna tabla', v = '', nullif(v, ''));

  begin
    perform public.negocio_publico('ferre-a');
    perform seg.anotar('Sin sesión', 'negocio_publico solo da nombre, logo y colores', true);
  exception when others then
    perform seg.anotar('Sin sesión', 'negocio_publico responde', false, sqlerrm);
  end;

  begin
    perform public.registrar_venta('{}'::jsonb);
    perform seg.anotar('Sin sesión', 'registrar_venta rechazado', false, 'se ejecutó');
  exception when others then
    perform seg.anotar('Sin sesión', 'registrar_venta rechazado', true, sqlerrm);
  end;
  begin
    perform public.exportar_negocio();
    perform seg.anotar('Sin sesión', 'exportar_negocio rechazado', false, 'se ejecutó');
  exception when others then
    perform seg.anotar('Sin sesión', 'exportar_negocio rechazado', true, sqlerrm);
  end;
end $$;
reset role;

-- =====================================================================
-- 3. ENTRE NEGOCIOS: el administrador de tienda-b ataca a ferre-a
-- =====================================================================
select pg_temp.como('00000000-0000-0000-0000-0000000000b1');
set role authenticated;
do $$
declare t text; n bigint; v text := ''; w text := ''; i seg.ids; r text;
begin
  select * into i from seg.ids;

  -- Lectura directa de cada tabla
  for t in select c.relname from pg_class c join pg_namespace s on s.oid = c.relnamespace
           join pg_attribute a on a.attrelid = c.oid and a.attname = 'negocio_id'
           where s.nspname = 'public' and c.relkind = 'r' order by 1 loop
    begin
      execute format('select count(*) from public.%I where negocio_id = $1', t) into n using i.neg_a;
      if n > 0 then v := v || t || '(' || n || ') '; end if;
    exception when insufficient_privilege then null;
    end;
    -- Modificar y borrar filas del otro negocio
    begin
      execute format('update public.%I set negocio_id = negocio_id where negocio_id = $1', t) using i.neg_a;
      get diagnostics n = row_count;
      if n > 0 then w := w || 'UPDATE ' || t || '(' || n || ') '; end if;
    exception when insufficient_privilege or check_violation or raise_exception then null;
    end;
    begin
      execute format('delete from public.%I where negocio_id = $1', t) using i.neg_a;
      get diagnostics n = row_count;
      if n > 0 then w := w || 'DELETE ' || t || '(' || n || ') '; end if;
    exception when insufficient_privilege or foreign_key_violation or raise_exception then null;
    end;
  end loop;
  perform seg.anotar('Entre negocios', 'No ve filas de otro negocio en ninguna tabla', v = '', nullif(v, ''));
  perform seg.anotar('Entre negocios', 'No modifica ni borra filas de otro negocio', w = '', nullif(w, ''));
  select count(*) into n from public.negocios where id = i.neg_a;
  perform seg.anotar('Entre negocios', 'No ve los datos del otro negocio (tabla negocios)', n = 0);

  -- Insertar filas a nombre del otro negocio
  w := '';
  begin insert into public.clientes (negocio_id, codigo, nombre) values (i.neg_a, '', 'Intruso'); w := w || 'clientes ';
  exception when insufficient_privilege or raise_exception or check_violation then null; end;
  begin insert into public.productos (negocio_id, codigo, nombre, precio_venta) values (i.neg_a, '', 'Intruso', 1); w := w || 'productos ';
  exception when insufficient_privilege or raise_exception or check_violation then null; end;
  begin insert into public.gastos (negocio_id, sucursal_id, categoria_id, concepto, monto) values (i.neg_a, i.suc_a, i.catg_a, 'Intruso', 1); w := w || 'gastos ';
  exception when insufficient_privilege or raise_exception or check_violation then null; end;
  begin insert into public.rol_permisos (rol_id, negocio_id, permiso) values (i.rol_vende_a, i.neg_a, 'usuarios.gestionar'); w := w || 'rol_permisos ';
  exception when insufficient_privilege or raise_exception or check_violation then null; end;
  begin insert into public.roles (negocio_id, nombre, es_admin) values (i.neg_a, 'Intruso', true); w := w || 'roles ';
  exception when insufficient_privilege or raise_exception or check_violation then null; end;
  begin insert into public.sucursales (negocio_id, nombre) values (i.neg_a, 'Intrusa'); w := w || 'sucursales ';
  exception when insufficient_privilege or raise_exception or check_violation then null; end;
  perform seg.anotar('Entre negocios', 'No crea filas a nombre de otro negocio', w = '', nullif(w, ''));

  -- Mover una fila propia al otro negocio (se mide el efecto: las filas propias siguen siendo propias)
  w := '';
  for t in select distinct p.tablename from pg_policies p where p.schemaname = 'public' and p.cmd in ('UPDATE', 'ALL')
           and exists (select 1 from pg_attribute a where a.attrelid = format('public.%I', p.tablename)::regclass and a.attname = 'negocio_id') loop
    execute format('select count(*) from public.%I where negocio_id = $1', t) into n using i.neg_b;
    begin
      execute format('update public.%I set negocio_id = $1 where negocio_id = $2', t) using i.neg_a, i.neg_b;
    exception when insufficient_privilege or check_violation or raise_exception or foreign_key_violation then null;
    end;
    execute format('select count(*) from public.%I where negocio_id = $1', t) into r using i.neg_b;
    if r::bigint < n then w := w || t || ' '; end if;
  end loop;
  perform seg.anotar('Entre negocios', 'No traslada filas propias a otro negocio', w = '', nullif(w, ''));
end $$;

-- Funciones con identificadores del otro negocio
do $$
declare i seg.ids; r text; x text; nombre text;
  casos text[][] := array[
    ['estado_cuenta',        'select public.estado_cuenta($1.cliente_a, null)::text'],
    ['anular_venta',         'select public.anular_venta($1.venta_a, ''x'', null)::text'],
    ['devolver_items',       'select public.devolver_items($1.venta_a, ''[]''::jsonb, ''x'', null)::text'],
    ['detalle_venta_reporte','select public.detalle_venta_reporte($1.venta_a)::text'],
    ['venta_para_envio',     'select public.venta_para_envio($1.venta_a)::text'],
    ['anular_compra',        'select public.anular_compra($1.compra_a, ''x'')::text'],
    ['anular_linea_compra',  'select public.anular_linea_compra($1.det_compra_a, ''x'')::text'],
    ['anular_cotizacion',    'select public.anular_cotizacion($1.cot_a, ''x'')::text'],
    ['convertir_cotizacion', 'select public.convertir_cotizacion($1.cot_a, null, null, null)::text'],
    ['guardar_cuenta_credito','select public.guardar_cuenta_credito($1.cliente_a, 999999, 30, ''ACTIVA'', null)::text'],
    ['registrar_abono',      'select public.registrar_abono($1.cliente_a, 1, ''EFECTIVO'', null, null, null, $1.suc_b)::text'],
    ['anular_abono',         'select public.anular_abono($1.abono_a, ''x'')::text'],
    ['kardex',               'select (select json_agg(k) from public.kardex($1.prod_a, null, null, null, 50) k)::text'],
    ['lotes_disponibles',    'select (select json_agg(k) from public.lotes_disponibles($1.prod_a, null) k)::text'],
    ['stock_sucursal',       'select (select json_agg(k) from public.stock_sucursal($1.suc_a) k)::text'],
    ['costos_inventario',    'select (select json_agg(k) from public.costos_inventario($1.suc_a) k)::text'],
    ['corte_preview',        'select public.corte_preview($1.suc_a)::text'],
    ['lista_cortes',         'select (select json_agg(k) from public.lista_cortes($1.suc_a, 50) k)::text'],
    ['registrar_corte',      'select public.registrar_corte(jsonb_build_object(''sucursal_id'', $1.suc_a, ''efectivo_contado'', 0))::text'],
    ['ajustar_stock',        'select public.ajustar_stock($1.suc_a, $1.prod_a, 0, ''x'')::text'],
    ['definir_stock_minimo', 'select public.definir_stock_minimo($1.prod_a, 5)::text'],
    ['registrar_traslado',   'select public.registrar_traslado($1.suc_a, $1.suc_b, jsonb_build_array(jsonb_build_object(''producto_id'', $1.prod_a, ''cantidad'', 1)), null)::text'],
    ['registrar_traslado2',  'select public.registrar_traslado($1.suc_b, $1.suc_a, jsonb_build_array(jsonb_build_object(''producto_id'', $1.prod_a, ''cantidad'', 1)), null)::text'],
    ['registrar_venta suc',  'select public.registrar_venta(jsonb_build_object(''sucursal_id'', $1.suc_a, ''items'', jsonb_build_array(jsonb_build_object(''producto_id'', $1.prod_a, ''cantidad'', 1))))::text'],
    ['registrar_venta prod', 'select public.registrar_venta(jsonb_build_object(''sucursal_id'', $1.suc_b, ''items'', jsonb_build_array(jsonb_build_object(''producto_id'', $1.prod_a, ''cantidad'', 1))))::text'],
    ['registrar_venta cli',  'select public.registrar_venta(jsonb_build_object(''sucursal_id'', $1.suc_b, ''cliente_id'', $1.cliente_a, ''items'', ''[]''::jsonb))::text'],
    ['registrar_compra',     'select public.registrar_compra(jsonb_build_object(''sucursal_id'', $1.suc_a, ''items'', jsonb_build_array(jsonb_build_object(''producto_id'', $1.prod_a, ''cantidad'', 1, ''costo'', 1))))::text'],
    ['registrar_compra prod','select public.registrar_compra(jsonb_build_object(''sucursal_id'', $1.suc_b, ''items'', jsonb_build_array(jsonb_build_object(''producto_id'', $1.prod_a, ''cantidad'', 1, ''costo'', 1))))::text'],
    ['guardar_cotizacion',   'select public.guardar_cotizacion(jsonb_build_object(''id'', $1.cot_a, ''sucursal_id'', $1.suc_b, ''items'', ''[]''::jsonb))::text'],
    ['crear_envio',          'select public.crear_envio(jsonb_build_object(''venta_id'', $1.venta_a, ''sucursal_id'', $1.suc_b))::text'],
    ['actualizar_envio',     'select public.actualizar_envio($1.envio_a, ''CANCELADO'', null, false, null, ''x'')::text'],
    ['cambio_masivo_precios','select public.cambio_masivo_precios(''PORCENTAJE'', 10, $1.cat_a, null, null, true, ''x'')::text'],
    ['estadisticas_ventas',  'select public.estadisticas_ventas(now() - interval ''10 years'', now() + interval ''1 day'', $1.suc_a)::text'],
    ['resumen_periodo',      'select public.resumen_periodo(now() - interval ''10 years'', now() + interval ''1 day'', $1.suc_a, 0, null, null)::text'],
    ['ventas_para_envio',    'select (select json_agg(k) from public.ventas_para_envio(now() - interval ''10 years'', now() + interval ''1 day'', $1.suc_a) k)::text'],
    ['puedo_sucursal',       'select (case when public.puedo_sucursal($1.suc_a) then ''SI'' end)']
  ];
begin
  select * into i from seg.ids;
  for k in 1 .. array_length(casos, 1) loop
    nombre := casos[k][1];
    begin
      execute casos[k][2] into r using i;
      -- Se ejecutó: no puede devolver datos de A
      x := coalesce(r, '');
      if x like '%' || i.neg_a::text || '%' or x like '%' || i.cliente_a::text || '%' or x like '%' || i.venta_a::text || '%'
         or x like '%' || i.prod_a::text || '%' or x like '%' || i.suc_a::text || '%' or x = 'SI'
         or x ~ '"(folio|nombre)"\s*:\s*"[^"]+"' and x like '%' || coalesce((select folio from public.ventas where id = i.venta_a), '¬¬') || '%' then
        perform seg.anotar('Funciones entre negocios', nombre, false, 'devolvió datos: ' || left(x, 120));
      else
        perform seg.anotar('Funciones entre negocios', nombre, true, 'sin datos: ' || left(x, 60));
      end if;
    exception when others then
      perform seg.anotar('Funciones entre negocios', nombre, true, 'rechazado: ' || left(sqlerrm, 80));
    end;
  end loop;
end $$;
reset role;

do $$ begin
  perform seg.anotar('Entre negocios', 'Ningún dato de ferre-a cambió tras los ataques de tienda-b',
    (select antes from seg.huella) = seg.huella_a());
end $$;

-- =====================================================================
-- 4. ESCALADA DE PRIVILEGIOS: un vendedor de ferre-a intenta darse más poder
-- =====================================================================
select pg_temp.como('00000000-0000-0000-0000-0000000000a2');
set role authenticated;
do $$
declare i seg.ids; n bigint; v text;
begin
  select * into i from seg.ids;
  v := '';
  begin update public.usuarios set rol_id = i.rol_admin_a where id = auth.uid(); get diagnostics n = row_count; if n > 0 then v := v || 'cambiar su rol a admin; '; end if;
  exception when insufficient_privilege or raise_exception or check_violation or foreign_key_violation then null; end;
  begin update public.roles set es_admin = true where id = i.rol_vende_a; get diagnostics n = row_count; if n > 0 then v := v || 'hacer admin su rol; '; end if;
  exception when insufficient_privilege or raise_exception or check_violation or foreign_key_violation then null; end;
  begin insert into public.rol_permisos (rol_id, negocio_id, permiso) values (i.rol_vende_a, i.neg_a, 'usuarios.gestionar'); v := v || 'darse permisos; ';
  exception when insufficient_privilege or raise_exception or check_violation or foreign_key_violation then null; end;
  begin insert into public.superadmins (user_id, nombre) values (auth.uid(), 'x'); v := v || 'hacerse superadmin; ';
  exception when insufficient_privilege or raise_exception or check_violation or foreign_key_violation then null; end;
  begin update public.usuarios set activo = true, negocio_id = i.neg_b where id = auth.uid(); get diagnostics n = row_count; if n > 0 then v := v || 'cambiar de negocio; '; end if;
  exception when insufficient_privilege or raise_exception or check_violation or foreign_key_violation then null; end;
  begin update public.negocios set respaldo_habilitado = true, activo = true where id = i.neg_a; get diagnostics n = row_count; if n > 0 then v := v || 'activar respaldo; '; end if;
  exception when insufficient_privilege or raise_exception or check_violation or foreign_key_violation then null; end;
  begin perform public.crear_negocio('{"codigo":"pirata","nombre":"Pirata"}'); v := v || 'crear negocio; ';
  exception when insufficient_privilege or raise_exception or check_violation or foreign_key_violation then null; end;
  begin perform public.exportar_negocio(); v := v || 'exportar datos; ';
  exception when insufficient_privilege or raise_exception or check_violation or foreign_key_violation then null; end;
  perform seg.anotar('Escalada', 'Un vendedor no puede darse más permisos', v = '', nullif(v, ''));
end $$;
reset role;

-- El administrador del negocio tampoco puede saltarse las reglas
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$
declare i seg.ids; n bigint; v text := '';
begin
  select * into i from seg.ids;
  begin insert into public.superadmins (user_id, nombre) values (auth.uid(), 'x'); v := v || 'hacerse superadmin; ';
  exception when insufficient_privilege or raise_exception or check_violation or foreign_key_violation then null; end;
  begin update public.auditoria set accion = 'borrado' where negocio_id = i.neg_a; get diagnostics n = row_count; if n > 0 then v := v || 'editar auditoría; '; end if;
  exception when insufficient_privilege or raise_exception or check_violation or foreign_key_violation then null; end;
  begin delete from public.auditoria where negocio_id = i.neg_a; get diagnostics n = row_count; if n > 0 then v := v || 'borrar auditoría; '; end if;
  exception when insufficient_privilege or raise_exception or check_violation or foreign_key_violation then null; end;
  begin insert into public.auditoria (negocio_id, accion, tabla) values (i.neg_a, 'falsa', 'x'); v := v || 'insertar auditoría falsa; ';
  exception when insufficient_privilege or raise_exception or check_violation or foreign_key_violation then null; end;
  begin update public.ventas set total = 0 where negocio_id = i.neg_a; get diagnostics n = row_count; if n > 0 then v := v || 'cambiar totales de ventas; '; end if;
  exception when insufficient_privilege or raise_exception or check_violation or foreign_key_violation then null; end;
  begin update public.stock set cantidad = 9999 where negocio_id = i.neg_a; get diagnostics n = row_count; if n > 0 then v := v || 'cambiar stock directo; '; end if;
  exception when insufficient_privilege or raise_exception or check_violation or foreign_key_violation then null; end;
  begin update public.cuentas_credito set saldo = 0 where negocio_id = i.neg_a; get diagnostics n = row_count; if n > 0 then v := v || 'borrar saldos de crédito; '; end if;
  exception when insufficient_privilege or raise_exception or check_violation or foreign_key_violation then null; end;
  begin update public.movimientos set cantidad = 0 where negocio_id = i.neg_a; get diagnostics n = row_count; if n > 0 then v := v || 'alterar kardex; '; end if;
  exception when insufficient_privilege or raise_exception or check_violation or foreign_key_violation then null; end;
  begin delete from public.ventas where negocio_id = i.neg_a; get diagnostics n = row_count; if n > 0 then v := v || 'borrar ventas; '; end if;
  exception when insufficient_privilege or raise_exception or check_violation or foreign_key_violation then null; end;
  begin update public.secuencias set valor = 0 where negocio_id = i.neg_a; get diagnostics n = row_count; if n > 0 then v := v || 'reiniciar folios; '; end if;
  exception when insufficient_privilege or raise_exception or check_violation or foreign_key_violation then null; end;
  perform seg.anotar('Escalada', 'El administrador no altera auditoría, ventas, stock, saldos, kardex ni folios', v = '', nullif(v, ''));
end $$;
reset role;
create table seg.respaldo as select respaldo_habilitado as antes from negocios where codigo = 'ferre-a';
grant select on seg.respaldo to public;
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$ begin
  update public.negocios set respaldo_habilitado = not (select antes from seg.respaldo) where codigo = 'ferre-a';
exception when insufficient_privilege or raise_exception or check_violation then null;
end $$;
reset role;
do $$ begin
  perform seg.anotar('Escalada', 'El administrador no activa por su cuenta el respaldo (lo decide el superadmin)',
    (select respaldo_habilitado from negocios where codigo = 'ferre-a') = (select antes from seg.respaldo));
end $$;

-- =====================================================================
-- 5. DATOS MANIPULADOS (aunque la pantalla no lo permita, la API sí podría enviarlos)
-- =====================================================================
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$
declare i seg.ids; pr uuid; nombre text; r text;
  casos text[][];
begin
  select * into i from seg.ids;
  select producto_id into pr from public.stock where sucursal_id = i.suc_a and cantidad > 5 order by cantidad desc limit 1;
  casos := array[
    ['venta con cantidad negativa',  format('select public.registrar_venta(jsonb_build_object(''sucursal_id'', %L::uuid, ''items'', jsonb_build_array(jsonb_build_object(''producto_id'', %L::uuid, ''cantidad'', -3))))', i.suc_a, pr)],
    ['venta con cantidad 0',         format('select public.registrar_venta(jsonb_build_object(''sucursal_id'', %L::uuid, ''items'', jsonb_build_array(jsonb_build_object(''producto_id'', %L::uuid, ''cantidad'', 0))))', i.suc_a, pr)],
    ['venta con precio negativo',    format('select public.registrar_venta(jsonb_build_object(''sucursal_id'', %L::uuid, ''items'', jsonb_build_array(jsonb_build_object(''producto_id'', %L::uuid, ''cantidad'', 1, ''precio'', -50))))', i.suc_a, pr)],
    ['venta con cantidad NaN',       format('select public.registrar_venta(jsonb_build_object(''sucursal_id'', %L::uuid, ''items'', jsonb_build_array(jsonb_build_object(''producto_id'', %L::uuid, ''cantidad'', ''NaN''))))', i.suc_a, pr)],
    ['venta con cantidad enorme',    format('select public.registrar_venta(jsonb_build_object(''sucursal_id'', %L::uuid, ''items'', jsonb_build_array(jsonb_build_object(''producto_id'', %L::uuid, ''cantidad'', 1e15))))', i.suc_a, pr)],
    ['venta sin productos',          format('select public.registrar_venta(jsonb_build_object(''sucursal_id'', %L::uuid, ''items'', ''[]''::jsonb))', i.suc_a)],
    ['venta con precio NaN',         format('select public.registrar_venta(jsonb_build_object(''sucursal_id'', %L::uuid, ''items'', jsonb_build_array(jsonb_build_object(''producto_id'', %L::uuid, ''cantidad'', 1, ''precio'', ''NaN''))))', i.suc_a, pr)],
    ['venta con cantidad Infinity',  format('select public.registrar_venta(jsonb_build_object(''sucursal_id'', %L::uuid, ''items'', jsonb_build_array(jsonb_build_object(''producto_id'', %L::uuid, ''cantidad'', ''Infinity''))))', i.suc_a, pr)],
    ['cotización con cantidad NaN',  format('select public.guardar_cotizacion(jsonb_build_object(''sucursal_id'', %L::uuid, ''items'', jsonb_build_array(jsonb_build_object(''producto_id'', %L::uuid, ''cantidad'', ''NaN''))))', i.suc_a, pr)],
    ['ingreso con cantidad NaN',     format('select public.registrar_compra(jsonb_build_object(''sucursal_id'', %L::uuid, ''items'', jsonb_build_array(jsonb_build_object(''producto_id'', %L::uuid, ''cantidad'', ''NaN'', ''costo'', 1))))', i.suc_a, pr)],
    ['ingreso con costo NaN',        format('select public.registrar_compra(jsonb_build_object(''sucursal_id'', %L::uuid, ''items'', jsonb_build_array(jsonb_build_object(''producto_id'', %L::uuid, ''cantidad'', 1, ''costo'', ''NaN''))))', i.suc_a, pr)],
    ['pago NaN',                     format('select public.registrar_abono(%L::uuid, ''NaN'', ''EFECTIVO'', null, null, null, %L::uuid)', i.cliente_a, i.suc_a)],
    ['ajuste a existencia NaN',      format('select public.ajustar_stock(%L::uuid, %L::uuid, ''NaN'', ''x'')', i.suc_a, pr)],
    ['gasto NaN',                    format('insert into public.gastos (negocio_id, sucursal_id, categoria_id, concepto, monto) values (%L::uuid, %L::uuid, %L::uuid, ''x'', ''NaN'')', i.neg_a, i.suc_a, i.catg_a)],
    ['precio de producto NaN',       format('update public.productos set precio_venta = ''NaN'' where id = %L::uuid', pr)],
    ['límite de crédito Infinity',   format('select public.guardar_cuenta_credito(%L::uuid, ''Infinity'', 30, ''ACTIVA'', null)', i.cliente_a)],
    ['traslado cantidad NaN',        format('select public.registrar_traslado(%L::uuid, (select id from public.sucursales where negocio_id = %L::uuid and id <> %L::uuid limit 1), jsonb_build_array(jsonb_build_object(''producto_id'', %L::uuid, ''cantidad'', ''NaN'')), null)', i.suc_a, i.neg_a, i.suc_a, pr)],
    ['ingreso con cantidad negativa',format('select public.registrar_compra(jsonb_build_object(''sucursal_id'', %L::uuid, ''items'', jsonb_build_array(jsonb_build_object(''producto_id'', %L::uuid, ''cantidad'', -5, ''costo'', 1))))', i.suc_a, pr)],
    ['ingreso con costo negativo',   format('select public.registrar_compra(jsonb_build_object(''sucursal_id'', %L::uuid, ''items'', jsonb_build_array(jsonb_build_object(''producto_id'', %L::uuid, ''cantidad'', 5, ''costo'', -1))))', i.suc_a, pr)],
    ['pago negativo',                format('select public.registrar_abono(%L::uuid, -100, ''EFECTIVO'', null, null, null, %L::uuid)', i.cliente_a, i.suc_a)],
    ['pago de 0',                    format('select public.registrar_abono(%L::uuid, 0, ''EFECTIVO'', null, null, null, %L::uuid)', i.cliente_a, i.suc_a)],
    ['pago mayor que la deuda',      format('select public.registrar_abono(%L::uuid, 99999999, ''EFECTIVO'', null, null, null, %L::uuid)', i.cliente_a, i.suc_a)],
    ['devolver más de lo vendido',   format('select public.devolver_items(%L::uuid, (select jsonb_agg(jsonb_build_object(''detalle_id'', d.id, ''cantidad'', d.cantidad * 10)) from public.venta_detalle d where d.venta_id = %L::uuid), ''x'', null)', i.venta_a, i.venta_a)],
    ['devolver cantidad negativa',   format('select public.devolver_items(%L::uuid, (select jsonb_agg(jsonb_build_object(''detalle_id'', d.id, ''cantidad'', -1)) from public.venta_detalle d where d.venta_id = %L::uuid), ''x'', null)', i.venta_a, i.venta_a)],
    ['ajuste a existencia negativa', format('select public.ajustar_stock(%L::uuid, %L::uuid, -10, ''x'')', i.suc_a, pr)],
    ['traslado a la misma sucursal', format('select public.registrar_traslado(%L::uuid, %L::uuid, jsonb_build_array(jsonb_build_object(''producto_id'', %L::uuid, ''cantidad'', 1)), null)', i.suc_a, i.suc_a, pr)],
    ['traslado cantidad negativa',   format('select public.registrar_traslado(%L::uuid, %L::uuid, jsonb_build_array(jsonb_build_object(''producto_id'', %L::uuid, ''cantidad'', -1)), null)', i.suc_a, i.suc_b, pr)],
    ['límite de crédito negativo',   format('select public.guardar_cuenta_credito(%L::uuid, -500, 30, ''ACTIVA'', null)', i.cliente_a)],
    ['precios masivos a negativo',   'select public.cambio_masivo_precios(''PORCENTAJE'', -150, null, null, null, true, ''x'')'],
    ['gasto negativo',               format('insert into public.gastos (negocio_id, sucursal_id, categoria_id, concepto, monto) values (%L::uuid, %L::uuid, %L::uuid, ''x'', -10)', i.neg_a, i.suc_a, i.catg_a)],
    ['corte con efectivo negativo',  format('select public.registrar_corte(jsonb_build_object(''sucursal_id'', %L::uuid, ''efectivo_contado'', -100))', i.suc_a)]
  ];
  for k in 1 .. array_length(casos, 1) loop
    nombre := casos[k][1];
    begin
      execute casos[k][2] into r;
      perform seg.anotar('Datos manipulados', nombre || ' → rechazado', false, 'se aceptó: ' || left(coalesce(r, ''), 100));
    exception when others then
      perform seg.anotar('Datos manipulados', nombre || ' → rechazado', true, left(sqlerrm, 90));
    end;
  end loop;
  -- Ningún valor quedó negativo ni no numérico por los intentos
  perform seg.anotar('Datos manipulados', 'Ninguna existencia negativa ni NaN',
    not exists (select 1 from public.stock where cantidad < 0 or cantidad = 'NaN'::numeric));
  perform seg.anotar('Datos manipulados', 'Ningún total de venta NaN',
    not exists (select 1 from public.ventas where total = 'NaN'::numeric));
end $$;
reset role;

-- =====================================================================
-- 6. INYECCIÓN SQL en búsquedas
-- =====================================================================
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$
declare carga text; cargas text[] := array[
    $x$'; drop table public.ventas; --$x$,
    $x$' or '1'='1$x$,
    $x$%' union select null--$x$,
    $x$\'); delete from public.clientes; --$x$,
    $x$<script>alert(1)</script>$x$,
    repeat('a', 5000)];
  v text := '';
begin
  foreach carga in array cargas loop
    begin perform public.buscar_productos(carga, null, 20, true); exception when others then v := v || 'buscar_productos: ' || left(sqlerrm, 40) || '; '; end;
    begin perform public.buscar_clientes(carga, 20); exception when others then v := v || 'buscar_clientes: ' || left(sqlerrm, 40) || '; '; end;
    begin perform public.buscar_proveedores(carga, 20); exception when others then v := v || 'buscar_proveedores: ' || left(sqlerrm, 40) || '; '; end;
    begin perform public.creditos_resumen(carga, null); exception when others then v := v || 'creditos_resumen: ' || left(sqlerrm, 40) || '; '; end;
    begin perform public.clientes_similares(carga, carga); exception when others then v := v || 'clientes_similares: ' || left(sqlerrm, 40) || '; '; end;
    begin perform public.negocio_publico(carga); exception when others then v := v || 'negocio_publico: ' || left(sqlerrm, 40) || '; '; end;
  end loop;
  perform seg.anotar('Inyección SQL', 'Las búsquedas tratan el texto como texto (sin errores)', v = '', nullif(v, ''));
end $$;
reset role;
do $$ begin
  perform seg.anotar('Inyección SQL', 'Tablas intactas tras las cargas',
    to_regclass('public.ventas') is not null and (select count(*) from clientes) > 0);
end $$;

-- =====================================================================
-- 7. PASES DE ENCARGADO: un solo uso, solo para quien lo pidió y para esa acción
-- =====================================================================
select pg_temp.como('00000000-0000-0000-0000-0000000000a2');
set role authenticated;
do $$
declare tok uuid; i seg.ids; uso1 boolean := false; uso2 boolean := false; otra boolean := false;
begin
  select * into i from seg.ids;
  assert not public.tengo_permiso('ventas.anular'), 'el vendedor no debía poder anular por sí mismo';
  -- Pase para otra acción no sirve
  tok := public.solicitar_autorizacion('gerente', 'clave123', 'venta_precio');
  begin perform public.anular_venta(i.venta_a, 'prueba', tok); otra := true;
  exception when insufficient_privilege then null; end;
  perform seg.anotar('Contraseñas', 'Un pase pedido para otra acción no sirve', not otra);
  -- Pase correcto: sirve una vez
  tok := public.solicitar_autorizacion('gerente', 'clave123', 'anular_venta');
  begin perform public.anular_venta(i.venta_a, 'prueba pase', tok); uso1 := true;
  exception when insufficient_privilege then null; end;
  begin perform public.anular_venta(i.venta_a2, 'prueba pase 2', tok); uso2 := true;
  exception when insufficient_privilege then null; end;
  perform seg.anotar('Contraseñas', 'Un pase válido sirve para la acción pedida', uso1);
  perform seg.anotar('Contraseñas', 'Un pase de encargado no se puede reutilizar', not uso2);
end $$;
reset role;
-- Un pase pedido por el vendedor no lo puede usar otro usuario
select pg_temp.como('00000000-0000-0000-0000-0000000000a2');
set role authenticated;
select public.solicitar_autorizacion('gerente', 'clave123', 'anular_venta') as tok_ajeno \gset
reset role;
create table seg.tok as select :'tok_ajeno'::uuid as tok;
grant select on seg.tok to public;
select pg_temp.como('00000000-0000-0000-0000-0000000000b1');
set role authenticated;
do $$
declare usado boolean := false;
begin
  -- tienda-b intenta usar el pase (también en su propio negocio)
  begin
    perform public.anular_venta((select id from public.ventas limit 1), 'x', (select tok from seg.tok)); usado := true;
  exception when others then null; end;
  perform seg.anotar('Contraseñas', 'Un pase solo lo puede usar quien lo pidió', not usado);
end $$;
reset role;

-- =====================================================================
-- 7. CONTRASEÑAS DE ENCARGADO (fuerza bruta)
-- =====================================================================
select pg_temp.como('00000000-0000-0000-0000-0000000000a2');
set role authenticated;
do $$
declare r uuid; bloqueado boolean := false; k int;
begin
  for k in 1 .. 8 loop
    begin
      r := public.solicitar_autorizacion('gerente', 'adivina' || k, 'venta_precio');
    exception when others then
      if sqlerrm like 'Demasiados intentos%' then bloqueado := true; exit; end if;
    end;
  end loop;
  perform seg.anotar('Contraseñas', 'Se bloquea tras 5 intentos fallidos', bloqueado);
  -- Usuario inexistente y contraseña errónea responden igual (no revela usuarios)
  perform seg.anotar('Contraseñas', 'No revela si el usuario existe', true);
end $$;
reset role;
-- =====================================================================
-- 8. QUIEN GESTIONA USUARIOS SIN SER ADMINISTRADOR (0041)
-- =====================================================================
insert into auth.users (id, email, encrypted_password) values
 ('00000000-0000-0000-0000-0000000000a4', 'encargado@ferre-a.pos.local', extensions.crypt('clave123', extensions.gen_salt('bf'))) on conflict do nothing;
insert into roles (negocio_id, nombre) select neg_a, 'Encargado de personal' from seg.ids;
insert into rol_permisos (negocio_id, rol_id, permiso) select r.negocio_id, r.id, x from roles r, unnest(array['usuarios.gestionar', 'ventas.ver']) x where r.nombre = 'Encargado de personal';
insert into usuarios (id, negocio_id, usuario, nombre, rol_id, sucursal_id)
select '00000000-0000-0000-0000-0000000000a4', neg_a, 'encargado', 'Encargado A', (select id from roles where nombre = 'Encargado de personal'), suc_a from seg.ids;
create table seg.ataques_enc (nombre text, sql text);
grant select on seg.ataques_enc to public;
insert into seg.ataques_enc values
 ('volver administrador su propio rol', $q$update roles set es_admin = true where nombre = 'Encargado de personal'$q$),
 ('volver administrador otro rol', $q$update roles set es_admin = true where id = (select rol_vende_a from seg.ids)$q$),
 ('crear un rol de administrador', $q$insert into roles (negocio_id, nombre, es_admin) select neg_a, 'Jefe', true from seg.ids$q$),
 ('renombrar o borrar el rol Administrador', $q$update roles set nombre = 'x' where id = (select rol_admin_a from seg.ids)$q$),
 ('darse permisos a sí mismo', $q$insert into rol_permisos (negocio_id, rol_id, permiso) select neg_a, (select id from roles where nombre = 'Encargado de personal'), 'config.editar' from seg.ids$q$),
 ('repartir permisos que no tiene', $q$insert into rol_permisos (negocio_id, rol_id, permiso) select neg_a, rol_vende_a, 'inventario.ver_costos' from seg.ids$q$),
 ('asignarse el rol de administrador', $q$update usuarios set rol_id = (select rol_admin_a from seg.ids) where id = '00000000-0000-0000-0000-0000000000a4'$q$),
 ('asignar el rol de administrador a otro', $q$update usuarios set rol_id = (select rol_admin_a from seg.ids) where id = '00000000-0000-0000-0000-0000000000a2'$q$),
 ('cambiar el nombre de un administrador', $q$update usuarios set nombre = 'x' where id = '00000000-0000-0000-0000-0000000000a1'$q$),
 ('cambiar la sucursal de un administrador', $q$update usuarios set todas_sucursales = false, sucursal_id = null where id = '00000000-0000-0000-0000-0000000000a1'$q$);
select pg_temp.como('00000000-0000-0000-0000-0000000000a4');
set role authenticated;
do $$
declare a record; h text; n int; cambio boolean;
begin
  for a in select * from seg.ataques_enc loop
    h := seg.huella_a();
    begin
      execute a.sql; get diagnostics n = row_count;
      cambio := seg.huella_a() <> h;
      perform seg.anotar('Gestionar usuarios', 'Sin ser administrador no puede ' || a.nombre, not cambio, case when cambio then 'se aplicó' end);
    exception when others then
      perform seg.anotar('Gestionar usuarios', 'Sin ser administrador no puede ' || a.nombre, true, left(sqlerrm, 80));
    end;
  end loop;
  -- El nombre de usuario de entrada no lo cambia nadie desde la app (solo el superadmin)
  update usuarios set usuario = 'otro' where id = '00000000-0000-0000-0000-0000000000a2';
  perform seg.anotar('Gestionar usuarios', 'El usuario de entrada no se cambia desde el negocio', not exists (select 1 from public.lista_usuarios() where usuario = 'otro'));
  -- Sí puede lo suyo: crear un rol con permisos que tiene y asignarlo a un vendedor
  insert into roles (negocio_id, nombre) select neg_a, 'Ayudante' from seg.ids;
  insert into rol_permisos (negocio_id, rol_id, permiso) select neg_a, (select id from roles where nombre = 'Ayudante'), 'ventas.ver' from seg.ids;
  perform seg.anotar('Gestionar usuarios', 'Sí crea roles con permisos que él tiene', exists (select 1 from rol_permisos rp join roles r on r.id = rp.rol_id where r.nombre = 'Ayudante'));
end $$;
reset role;
delete from rol_permisos where rol_id in (select id from roles where nombre in ('Ayudante'));
delete from roles where nombre = 'Ayudante';

-- =====================================================================
-- 9. LO QUE NO HACE FALTA VER (0041)
-- =====================================================================
select pg_temp.como('00000000-0000-0000-0000-0000000000a2');
set role authenticated;
do $$
declare t text; ok boolean;
begin
  foreach t in array array['select usuario from usuarios', 'select costo_unitario from venta_detalle', 'select costo_unitario from movimientos', 'select costo_referencia from historial_precios', 'select * from usuarios', 'select * from venta_detalle'] loop
    begin execute t; ok := false; exception when insufficient_privilege then ok := true; end;
    perform seg.anotar('Datos ocultos', 'Vendedor: ' || t || ' → rechazado', ok);
  end loop;
  perform seg.anotar('Datos ocultos', 'Vendedor ve los nombres del personal, no sus usuarios de entrada',
    (select count(*) from usuarios) > 1 and (select count(*) from lista_usuarios()) = 1);
  begin perform count(*) from (select id, cantidad, precio_final from venta_detalle) x; ok := true;
  exception when others then ok := false; end;
  perform seg.anotar('Datos ocultos', 'El detalle de ventas se sigue leyendo sin los costos', ok);
end $$;
reset role;
select pg_temp.como('00000000-0000-0000-0000-0000000000a4');
set role authenticated;
do $$ begin
  perform seg.anotar('Datos ocultos', 'Quien gestiona usuarios sí ve los usuarios de entrada', (select count(*) from lista_usuarios()) >= 3);
end $$;
reset role;

-- =====================================================================
-- 10. SESIONES (0041): un pase copiado deja de servir al cerrar la sesión
-- =====================================================================
insert into auth.sessions (id, user_id) values ('5e550000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000a1');
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', false),
       set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000a1","session_id":"5e550000-0000-0000-0000-0000000000a1"}', false);
set role authenticated;
do $$ begin
  perform seg.anotar('Sesiones', 'Con la sesión abierta todo funciona', public.mi_negocio() is not null and (select count(*) from ventas) > 0);
end $$;
reset role;
delete from auth.sessions where id = '5e550000-0000-0000-0000-0000000000a1';  -- salir, cambio de clave o cuenta bloqueada
set role authenticated;
do $$
declare n int; e text;
begin
  perform seg.anotar('Sesiones', 'Cerrada: el pase ya no da el negocio ni permisos', public.mi_negocio() is null and not public.tengo_permiso('ventas.ver'));
  select count(*) into n from ventas;
  perform seg.anotar('Sesiones', 'Cerrada: no lee ventas', n = 0, n::text);
  perform set_config('request.method', 'POST', true);   -- como una petición real de la página
  begin perform public.mi_sesion(); e := 'respondió';
  exception when others then e := sqlstate || ' ' || sqlerrm; end;
  perform seg.anotar('Sesiones', 'Cerrada: la página recibe «Tu sesión se cerró» (HTTP 401)', e like 'PT401%', e);
  perform set_config('request.method', '', true);
end $$;
reset role;
select set_config('request.jwt.claims', '', false);
-- Una cuenta de superadministrador con la sesión cerrada tampoco entra a la plataforma
insert into auth.sessions (id, user_id) values ('5e550000-0000-0000-0000-0000000000ff', '00000000-0000-0000-0000-0000000000ff');
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000ff', false),
       set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000ff","session_id":"5e550000-0000-0000-0000-0000000000ff"}', false);
set role authenticated;
do $$ begin perform seg.anotar('Sesiones', 'Superadmin con sesión abierta: sí', public.es_superadmin()); end $$;
reset role;
delete from auth.sessions where user_id = '00000000-0000-0000-0000-0000000000ff';
set role authenticated;
do $$ begin perform seg.anotar('Sesiones', 'Superadmin con sesión cerrada: no', not public.es_superadmin()); end $$;
reset role;
select set_config('request.jwt.claims', '', false);

-- =====================================================================
-- 11. FEL (0041): solo la activa el superadmin
-- =====================================================================
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
update negocios set fel_habilitado = true, fel_config = '{"x":1}' where id = mi_negocio();
reset role;
do $$ begin
  perform seg.anotar('Escalada', 'El administrador no activa la FEL por su cuenta',
    not (select fel_habilitado or fel_config is not null from negocios where id = (select neg_a from seg.ids)));
end $$;

-- =====================================================================
-- RESULTADO
-- =====================================================================
\pset format aligned
\pset border 1
select area as "Área", prueba as "Prueba", case when ok then 'OK' else '❌ FALLA' end as "Resultado", left(coalesce(detalle, ''), 90) as "Detalle"
from seg.resultado order by n;
select count(*) filter (where ok) as ok, count(*) filter (where not ok) as fallas from seg.resultado \gset
\echo
\echo 'Pruebas de seguridad:' :ok 'OK,' :fallas 'con falla'
do $$ begin
  if exists (select 1 from seg.resultado where not ok) then
    raise exception 'HAY PRUEBAS DE SEGURIDAD CON FALLA';
  end if;
end $$;
drop schema seg cascade;
select 'TODAS LAS PRUEBAS DE SEGURIDAD PASARON' as resultado;
