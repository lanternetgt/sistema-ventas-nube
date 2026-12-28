-- =====================================================================
--  INSTALACIÓN NUEVA — PARTE 5 de 5
--  Solo para un proyecto de Supabase VACÍO. Ejecuta las partes en orden
--  (1, 2, ...) en SQL Editor → "Run". No ejecutes después los ACTUALIZAR_00xx:
--  estas partes ya los incluyen (migraciones 0001 a 0041).
--  Contiene: 0033_endurecer_seguridad.sql, 0034_detalle_venta_costo_resumen.sql, 0035_editar_ingreso.sql, 0036_planes_usuarios.sql, 0037_planes_sucursales.sql, 0038_sucursales_gestion.sql, 0039_sucursal_nombre_comercial.sql, 0040_imagenes_seguras.sql, 0041_sesiones_y_roles.sql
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

-- >>>>>>>>>>>>>>>>>>>> 0034_detalle_venta_costo_resumen.sql
-- =====================================================================
--  0034 · Detalle de venta del Resumen con el mismo costo que la fila
--  La inversión de cada venta en el Resumen usa PEPS desde el primer lote
--  (igual que el sistema anterior), pero el detalle mostraba el costo
--  promedio del momento de la venta, así que las líneas no sumaban la
--  inversión de la fila. Ahora el detalle devuelve también "costo_resumen"
--  por línea, calculado igual que la fila.
-- =====================================================================
drop function if exists public.detalle_venta_reporte(uuid);
create function public.detalle_venta_reporte(p_venta uuid)
returns table (descripcion text, cantidad numeric, cantidad_devuelta numeric, precio_final numeric,
               costo_unitario numeric, costo_resumen numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('reportes.ver');
begin
  return query
  select d.descripcion, d.cantidad, d.cantidad_devuelta, d.precio_final, d.costo_unitario,
         public._costo_resumen(v.negocio_id, d.producto_id, d.cantidad - d.cantidad_devuelta)
  from public.venta_detalle d join public.ventas v on v.id = d.venta_id
  where d.venta_id = p_venta and v.negocio_id = v_neg
  order by d.descripcion;
end $$;
revoke execute on function public.detalle_venta_reporte(uuid) from public, anon;
grant execute on function public.detalle_venta_reporte(uuid) to authenticated;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0035_editar_ingreso.sql
-- =====================================================================
--  0035 · Corregir un ingreso (dentro de un plazo y sin afectar registros)
--  * Plazo configurable por negocio: negocios.edicion_ingreso_min
--    (por defecto 60 minutos desde que se registró; 0 = no se permite).
--  * Permiso nuevo "compras.editar" (Corregir ingresos), dado a los roles
--    que ya podían anular ingresos.
--  * Una línea queda BLOQUEADA (no se edita ni se quita) si su producto:
--      - tuvo cualquier movimiento después del ingreso (venta, traslado,
--        ajuste, otro ingreso…), o
--      - sus unidades ya cuentan en el costo de ventas (PEPS del Resumen).
--    Lo que no afecta registros (proveedor, factura, notas, agregar
--    productos) se puede corregir dentro del plazo.
--  * Todo se aplica en una sola transacción; los cambios de cantidad quedan
--    en el kardex como "Corrección de ingreso" y todo en la auditoría.
-- =====================================================================

alter table public.negocios add column if not exists edicion_ingreso_min int not null default 60;
do $$ begin
  alter table public.negocios add constraint negocios_edicion_ingreso_min_rango check (edicion_ingreso_min between 0 and 1440);
exception when duplicate_object then null; end $$;

insert into public.permisos_catalogo (clave, modulo, descripcion, orden)
values ('compras.editar', 'Ingresos', 'Corregir ingresos (dentro del tiempo permitido)', 32)
on conflict (clave) do nothing;
insert into public.rol_permisos (rol_id, negocio_id, permiso)
select rp.rol_id, rp.negocio_id, 'compras.editar' from public.rol_permisos rp where rp.permiso = 'compras.anular'
on conflict do nothing;

-- Nuevo tipo de movimiento en el kardex
alter table public.movimientos drop constraint if exists movimientos_tipo_check;
alter table public.movimientos add constraint movimientos_tipo_check check (tipo = any (array[
  'INICIAL', 'COMPRA', 'ANULA_COMPRA', 'CORRIGE_COMPRA', 'VENTA', 'ANULA_VENTA', 'DEVOLUCION',
  'AJUSTE', 'TRASLADO_SALIDA', 'TRASLADO_ENTRADA']));

-- ¿Por qué no se puede tocar esta línea? (null = se puede)
create or replace function public._bloqueo_linea_compra(p_detalle uuid)
returns text language plpgsql stable security definer set search_path = public as $$
declare
  d   record;
  v_mov record;
  v_previo numeric;
  v_vendido numeric;
begin
  select cd.*, c.negocio_id as neg, c.created_at as creado, c.fecha as fecha_compra
    into d
  from public.compra_detalle cd join public.compras c on c.id = cd.compra_id
  where cd.id = p_detalle;
  if not found then return 'Línea no encontrada'; end if;

  -- 1) Movimientos del producto después del ingreso (que no sean de este mismo ingreso)
  select m.tipo, m.folio into v_mov from public.movimientos m
  where m.negocio_id = d.neg and m.producto_id = d.producto_id
    and m.created_at >= d.creado and m.documento_id is distinct from d.compra_id
  order by m.created_at limit 1;
  if found then
    return case v_mov.tipo
      when 'VENTA' then 'Ya tiene ventas posteriores (' || coalesce(v_mov.folio, 'venta') || ')'
      when 'TRASLADO_SALIDA' then 'Ya se trasladó a otra sucursal (' || coalesce(v_mov.folio, '') || ')'
      when 'TRASLADO_ENTRADA' then 'Tiene un traslado posterior (' || coalesce(v_mov.folio, '') || ')'
      when 'AJUSTE' then 'Tiene un ajuste de inventario posterior (' || coalesce(v_mov.folio, '') || ')'
      when 'COMPRA' then 'Tiene un ingreso posterior (' || coalesce(v_mov.folio, '') || ')'
      else 'Tiene movimientos posteriores (' || coalesce(v_mov.folio, v_mov.tipo) || ')' end;
  end if;

  -- 2) Sus unidades ya cuentan en el costo de ventas (PEPS desde el primer lote)
  select coalesce(sum(x.cantidad), 0) into v_previo
  from public.compra_detalle x join public.compras c on c.id = x.compra_id
  where c.negocio_id = d.neg and x.producto_id = d.producto_id and c.estado = 'REGISTRADA'
    and x.cantidad > 0 and x.costo_unitario > 0
    and (c.fecha, x.linea) < (d.fecha_compra, d.linea);
  select coalesce(sum(vd.cantidad - vd.cantidad_devuelta), 0) into v_vendido
  from public.venta_detalle vd join public.ventas v on v.id = vd.venta_id
  where v.negocio_id = d.neg and vd.producto_id = d.producto_id and v.estado = 'COMPLETADA';
  if v_vendido > v_previo then
    return 'Sus unidades ya cuentan en el costo de ventas realizadas';
  end if;
  return null;
end $$;
revoke execute on function public._bloqueo_linea_compra(uuid) from public, anon, authenticated;

-- Estado de edición de un ingreso (para la pantalla)
create or replace function public.estado_edicion_compra(p_compra uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_alguno(array['compras.ver', 'compras.editar']);
  c     public.compras;
  v_min int;
  v_vence timestamptz;
  v_motivo text;
begin
  select * into c from public.compras where id = p_compra and negocio_id = v_neg;
  if not found then raise exception 'Ingreso no encontrado'; end if;
  select edicion_ingreso_min into v_min from public.negocios where id = v_neg;
  v_vence := c.created_at + make_interval(mins => v_min);
  v_motivo := case
    when not public.tengo_permiso('compras.editar') then 'No tienes permiso para corregir ingresos'
    when c.estado <> 'REGISTRADA' then 'El ingreso está anulado'
    when v_min = 0 then 'La corrección de ingresos está desactivada en Configuración'
    when now() > v_vence then 'Ya pasó el tiempo para corregirlo (' || v_min || ' min)'
    when not public.puedo_sucursal(c.sucursal_id) then 'No tienes acceso a esa sucursal'
  end;
  return jsonb_build_object(
    'editable', v_motivo is null, 'motivo', v_motivo, 'vence', v_vence, 'minutos', v_min,
    'lineas', coalesce((select jsonb_object_agg(d.id, public._bloqueo_linea_compra(d.id))
                        from public.compra_detalle d where d.compra_id = c.id), '{}'::jsonb));
end $$;
revoke execute on function public.estado_edicion_compra(uuid) from public, anon;
grant execute on function public.estado_edicion_compra(uuid) to authenticated;

-- Corregir un ingreso. p = {
--   id, motivo,
--   proveedor_id | proveedor_nombre | sin_proveedor, numero_documento, notas,   (opcionales)
--   lineas:  [{id, cantidad, costo, precio_venta}],   cambios a líneas existentes
--   quitar:  [id, …],                                 líneas a quitar
--   agregar: [{producto_id | producto{nombre,marca,…}, cantidad, costo, precio_venta}] }
create or replace function public.editar_compra(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg   uuid := public.exigir_permiso('compras.editar');
  c       public.compras;
  v_min   int;
  v_motivo text := trim(coalesce(p->>'motivo', ''));
  v_puede_precio boolean := public.tengo_permiso('productos.precios');
  e       jsonb;
  d       public.compra_detalle;
  pr      record;
  v_bloq  text;
  v_cant  numeric;
  v_costo numeric;
  v_pv    numeric;
  v_delta numeric;
  v_stock numeric;
  v_base  numeric;
  v_prov  uuid;
  v_prod  uuid;
  v_total numeric;
  v_cambios jsonb := '[]'::jsonb;
  v_antes jsonb;
begin
  if v_motivo = '' then raise exception 'Indica el motivo de la corrección'; end if;
  select * into c from public.compras where id = (p->>'id')::uuid and negocio_id = v_neg for update;
  if not found then raise exception 'Ingreso no encontrado'; end if;
  if c.estado <> 'REGISTRADA' then raise exception 'El ingreso % está anulado', c.folio; end if;
  if not public.puedo_sucursal(c.sucursal_id) then
    raise exception 'No tienes acceso a esa sucursal' using errcode = '42501';
  end if;
  select edicion_ingreso_min into v_min from public.negocios where id = v_neg;
  if v_min = 0 then raise exception 'La corrección de ingresos está desactivada en Configuración'; end if;
  if now() > c.created_at + make_interval(mins => v_min) then
    raise exception 'Ya pasó el tiempo para corregir el ingreso % (% minutos). Si hay un error, anúlalo o haz un ajuste.', c.folio, v_min;
  end if;
  v_antes := jsonb_build_object('total', c.total, 'proveedor_id', c.proveedor_id,
                                'numero_documento', c.numero_documento, 'notas', c.notas);

  -- Encabezado ---------------------------------------------------------
  if p ? 'proveedor_id' or p ? 'proveedor_nombre' or coalesce((p->>'sin_proveedor')::boolean, false) then
    v_prov := nullif(p->>'proveedor_id', '')::uuid;
    if v_prov is not null then
      if not exists (select 1 from public.proveedores where id = v_prov and negocio_id = v_neg) then
        raise exception 'Proveedor no encontrado';
      end if;
    elsif coalesce(trim(p->>'proveedor_nombre'), '') <> '' then
      select id into v_prov from public.proveedores
      where negocio_id = v_neg and public.normalizar(nombre) = public.normalizar(p->>'proveedor_nombre') limit 1;
      if v_prov is null then
        insert into public.proveedores (negocio_id, codigo, nombre) values (v_neg, '', trim(p->>'proveedor_nombre'))
        returning id into v_prov;
      end if;
    end if;
    update public.compras set proveedor_id = v_prov where id = c.id;
  end if;
  if p ? 'numero_documento' then
    update public.compras set numero_documento = nullif(trim(p->>'numero_documento'), '') where id = c.id;
  end if;
  if p ? 'notas' then
    update public.compras set notas = nullif(trim(p->>'notas'), '') where id = c.id;
  end if;

  -- Quitar líneas --------------------------------------------------------
  for e in select * from jsonb_array_elements(coalesce(p->'quitar', '[]'::jsonb)) loop
    select * into d from public.compra_detalle where id = (e #>> '{}')::uuid and compra_id = c.id;
    if not found then raise exception 'Línea no encontrada en el ingreso'; end if;
    select nombre into pr from public.productos where id = d.producto_id;
    v_bloq := public._bloqueo_linea_compra(d.id);
    if v_bloq is not null then raise exception '"%" no se puede quitar: %', pr.nombre, v_bloq; end if;
    perform public._mover_stock(v_neg, c.sucursal_id, d.producto_id, -d.cantidad, 'CORRIGE_COMPRA',
                                'compra', c.id, c.folio, d.costo_unitario, v_motivo);
    -- Deshacer su efecto en el costo promedio
    select coalesce(sum(cantidad), 0) into v_stock from public.stock where producto_id = d.producto_id;
    if v_stock > 0 then
      update public.productos
         set costo_promedio = greatest(0, round(((v_stock + d.cantidad) * costo_promedio - d.cantidad * d.costo_unitario) / v_stock, 4))
       where id = d.producto_id;
    end if;
    if d.precio_venta_nuevo is not null then   -- devolver el precio que cambió este ingreso
      perform set_config('app.motivo_precio', 'Corrección de ingreso ' || c.folio, true);
      update public.productos set precio_venta = d.precio_venta_anterior
       where id = d.producto_id and precio_venta = d.precio_venta_nuevo;
    end if;
    delete from public.compra_detalle where id = d.id;
    v_cambios := v_cambios || jsonb_build_object('accion', 'quitar', 'producto', pr.nombre,
                   'cantidad', d.cantidad, 'costo', d.costo_unitario);
  end loop;

  -- Cambiar líneas -------------------------------------------------------
  for e in select * from jsonb_array_elements(coalesce(p->'lineas', '[]'::jsonb)) loop
    select * into d from public.compra_detalle where id = (e->>'id')::uuid and compra_id = c.id for update;
    if not found then raise exception 'Línea no encontrada en el ingreso'; end if;
    select * into pr from public.productos where id = d.producto_id for update;
    v_cant  := coalesce((e->>'cantidad')::numeric, d.cantidad);
    v_costo := coalesce((e->>'costo')::numeric, d.costo_unitario);
    v_pv    := nullif(e->>'precio_venta', '')::numeric;
    if v_cant is null or v_cant <= 0 then raise exception 'Cantidad no válida para "%"', pr.nombre; end if;
    if v_costo < 0 then raise exception 'Costo no válido para "%"', pr.nombre; end if;
    if v_pv is not null and v_pv < 0 then raise exception 'Precio no válido para "%"', pr.nombre; end if;

    if v_cant <> d.cantidad or v_costo <> d.costo_unitario then
      v_bloq := public._bloqueo_linea_compra(d.id);
      if v_bloq is not null then raise exception '"%" no se puede modificar: %', pr.nombre, v_bloq; end if;
      v_delta := v_cant - d.cantidad;
      if v_delta <> 0 then
        perform public._mover_stock(v_neg, c.sucursal_id, d.producto_id, v_delta, 'CORRIGE_COMPRA',
                                    'compra', c.id, c.folio, v_costo, v_motivo);
      end if;
      -- Costo promedio: se quita la línea vieja y se pone la nueva (sin movimientos posteriores, es exacto)
      select coalesce(sum(cantidad), 0) into v_stock from public.stock where producto_id = d.producto_id;
      v_base := v_stock - v_cant;   -- unidades que había sin esta línea
      update public.productos set
        costo_promedio = case
          when v_stock <= 0 then v_costo
          when v_base <= 0 then v_costo
          else greatest(0, round(((v_stock - v_delta) * pr.costo_promedio - d.cantidad * d.costo_unitario + v_cant * v_costo) / v_stock, 4)) end,
        ultimo_costo = v_costo
      where id = d.producto_id;
      -- El movimiento original del ingreso refleja el costo corregido
      update public.movimientos set costo_unitario = v_costo
       where documento_id = c.id and producto_id = d.producto_id and tipo in ('COMPRA', 'CORRIGE_COMPRA');
      update public.compra_detalle set cantidad = v_cant, costo_unitario = v_costo, subtotal = round(v_cant * v_costo, 2)
       where id = d.id;
      v_cambios := v_cambios || jsonb_build_object('accion', 'cambiar', 'producto', pr.nombre,
                     'cantidad', jsonb_build_array(d.cantidad, v_cant), 'costo', jsonb_build_array(d.costo_unitario, v_costo));
    end if;

    if v_pv is not null and v_pv <> pr.precio_venta then
      if not v_puede_precio then
        raise exception 'No tienes permiso para cambiar el precio de "%"', pr.nombre using errcode = '42501';
      end if;
      perform set_config('app.motivo_precio', 'Corrección de ingreso ' || c.folio, true);
      update public.productos set precio_venta = v_pv where id = d.producto_id;
      update public.compra_detalle set precio_venta_nuevo = v_pv where id = d.id;
      v_cambios := v_cambios || jsonb_build_object('accion', 'precio', 'producto', pr.nombre,
                     'precio', jsonb_build_array(pr.precio_venta, v_pv));
    end if;
  end loop;

  -- Agregar líneas (igual que al registrar el ingreso) ----------------------
  for e in select * from jsonb_array_elements(coalesce(p->'agregar', '[]'::jsonb)) loop
    v_cant  := (e->>'cantidad')::numeric;
    v_costo := coalesce((e->>'costo')::numeric, 0);
    v_pv    := nullif(e->>'precio_venta', '')::numeric;
    if v_cant is null or v_cant <= 0 then raise exception 'Cantidad no válida'; end if;
    if v_costo < 0 then raise exception 'Costo no válido'; end if;
    v_prod := nullif(e->>'producto_id', '')::uuid;
    if v_prod is null then
      if coalesce(trim(e->'producto'->>'nombre'), '') = '' then
        raise exception 'Falta el producto en una línea nueva';
      end if;
      insert into public.productos (negocio_id, codigo, nombre, marca, codigo_barras, precio_venta)
      values (v_neg, coalesce(e->'producto'->>'codigo', ''), e->'producto'->>'nombre',
              nullif(e->'producto'->>'marca', ''), nullif(e->'producto'->>'codigo_barras', ''), coalesce(v_pv, 0))
      returning id into v_prod;
    end if;
    select * into pr from public.productos where id = v_prod and negocio_id = v_neg for update;
    if not found then raise exception 'Producto no encontrado'; end if;
    select coalesce(sum(cantidad), 0) into v_stock from public.stock where producto_id = v_prod;
    update public.productos set
      costo_promedio = case when v_stock > 0 then round((v_stock * costo_promedio + v_cant * v_costo) / (v_stock + v_cant), 4) else v_costo end,
      ultimo_costo = v_costo
    where id = v_prod;
    if v_pv is not null and v_pv <> pr.precio_venta then
      if not v_puede_precio then
        raise exception 'No tienes permiso para cambiar el precio de "%"', pr.nombre using errcode = '42501';
      end if;
      perform set_config('app.motivo_precio', 'Corrección de ingreso ' || c.folio, true);
      update public.productos set precio_venta = v_pv where id = v_prod;
    end if;
    insert into public.compra_detalle (compra_id, negocio_id, producto_id, cantidad, costo_unitario,
                                       subtotal, precio_venta_anterior, precio_venta_nuevo)
    values (c.id, v_neg, v_prod, v_cant, v_costo, round(v_cant * v_costo, 2), pr.precio_venta,
            case when v_pv is not null and v_pv <> pr.precio_venta then v_pv end);
    perform public._mover_stock(v_neg, c.sucursal_id, v_prod, v_cant, 'CORRIGE_COMPRA', 'compra', c.id, c.folio, v_costo, v_motivo);
    v_cambios := v_cambios || jsonb_build_object('accion', 'agregar', 'producto', pr.nombre, 'cantidad', v_cant, 'costo', v_costo);
  end loop;

  if not exists (select 1 from public.compra_detalle where compra_id = c.id) then
    raise exception 'El ingreso quedaría sin productos. Si todo estaba mal, anúlalo.';
  end if;
  select coalesce(sum(subtotal), 0) into v_total from public.compra_detalle where compra_id = c.id;
  update public.compras set total = v_total where id = c.id;

  perform public.auditar(v_neg, 'editar_compra', 'compras', c.id::text,
    jsonb_build_object('folio', c.folio, 'motivo', v_motivo, 'antes', v_antes,
                       'despues', (select jsonb_build_object('total', x.total, 'proveedor_id', x.proveedor_id,
                                     'numero_documento', x.numero_documento, 'notas', x.notas)
                                   from public.compras x where x.id = c.id),
                       'cambios', v_cambios));
  return jsonb_build_object('folio', c.folio, 'total', v_total, 'cambios', jsonb_array_length(v_cambios));
end $$;
revoke execute on function public.editar_compra(jsonb) from public, anon;
grant execute on function public.editar_compra(jsonb) to authenticated;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0036_planes_usuarios.sql
-- =====================================================================
-- 0036 · Planes con límite de usuarios activos y gestión de usuarios
--        desde el panel de la plataforma (superadmin)
--  · Tabla planes (nombre + máximo de usuarios activos), negocios.plan_id.
--    Sin plan = sin límite. Solo el superadmin ve y asigna planes.
--  · El límite se revisa en la base al crear o activar un usuario, venga
--    de la pantalla, de la Edge Function o de cualquier otro lado.
--  · Nunca puede quedar un negocio sin al menos un administrador activo.
--  · Funciones del superadmin: listar usuarios de un negocio, cambiar el
--    nombre de usuario (también el correo interno de inicio de sesión).
--  · mi_plan(): uso del plan para la pantalla Usuarios del negocio.
-- =====================================================================

create table if not exists public.planes (
  id           uuid primary key default gen_random_uuid(),
  nombre       text not null unique,
  max_usuarios int  not null check (max_usuarios between 1 and 10000),
  notas        text,
  activo       boolean not null default true,
  created_at   timestamptz not null default now()
);
alter table public.planes enable row level security;
drop policy if exists sa on public.planes;
create policy sa on public.planes for all to authenticated
  using (public.es_superadmin()) with check (public.es_superadmin());
revoke all on public.planes from public, anon;
grant select, insert, update, delete on public.planes to authenticated;

alter table public.negocios add column if not exists plan_id uuid references public.planes(id) on delete set null;

-- Un administrador del negocio (config.editar) puede editar su negocio, pero
-- no lo que decide la plataforma (igual que la 0020) ni, desde ahora, el plan.
create or replace function public.tg_negocios_proteger()
returns trigger language plpgsql as $$
begin
  if current_user in ('authenticated', 'anon') and not public.es_superadmin() then
    new.id := old.id;
    new.codigo := old.codigo;
    new.activo := old.activo;
    new.logo_url := old.logo_url;
    new.fondo_url := old.fondo_url;
    new.color_primario := old.color_primario;
    new.eslogan := old.eslogan;
    new.respaldo_habilitado := old.respaldo_habilitado;
    new.plan_id := old.plan_id;     -- 0036: el plan solo lo asigna el superadmin
  end if;
  return new;
end $$;

-- ---------------------------------------------------------------------
-- Límite del plan y último administrador
-- ---------------------------------------------------------------------
create or replace function public.tg_usuarios_limites()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_max int; v_plan text; v_activos int;
  era_admin_activo boolean; sigue_admin_activo boolean;
begin
  -- 1) Límite de usuarios activos del plan (solo al crear activo o al reactivar)
  if new.activo and (tg_op = 'INSERT' or not old.activo) then
    select p.max_usuarios, p.nombre into v_max, v_plan
    from public.negocios n join public.planes p on p.id = n.plan_id
    where n.id = new.negocio_id
    for update of n;                       -- evita que dos altas simultáneas pasen el límite
    if v_max is not null then
      select count(*) into v_activos from public.usuarios
      where negocio_id = new.negocio_id and activo and id <> new.id;
      if v_activos >= v_max then
        raise exception 'El plan % permite % usuarios activos y ya hay %. Desactiva uno o pide un plan mayor.', v_plan, v_max, v_activos
          using errcode = 'P0001';
      end if;
    end if;
  end if;

  -- 2) No dejar el negocio sin administradores activos
  if tg_op = 'UPDATE' then
    era_admin_activo := old.activo and exists (select 1 from public.roles where id = old.rol_id and es_admin);
    sigue_admin_activo := new.activo and exists (select 1 from public.roles where id = new.rol_id and es_admin);
    if era_admin_activo and not sigue_admin_activo then
      perform 1 from public.negocios where id = old.negocio_id for update;
      if not exists (select 1 from public.usuarios u join public.roles r on r.id = u.rol_id
                     where u.negocio_id = old.negocio_id and u.activo and r.es_admin and u.id <> old.id) then
        raise exception 'Es el único administrador activo del negocio: crea o activa otro administrador antes'
          using errcode = 'P0001';
      end if;
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.tg_usuarios_limites() from public, anon, authenticated;
drop trigger if exists usuarios_limites on public.usuarios;
create trigger usuarios_limites before insert or update of activo, rol_id on public.usuarios
  for each row execute function public.tg_usuarios_limites();

-- ---------------------------------------------------------------------
-- Uso del plan, para la pantalla Usuarios del propio negocio
-- ---------------------------------------------------------------------
create or replace function public.mi_plan()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'plan', p.nombre,
    'max_usuarios', p.max_usuarios,
    'activos', (select count(*) from public.usuarios u where u.negocio_id = n.id and u.activo))
  from public.negocios n left join public.planes p on p.id = n.plan_id
  where n.id = public.mi_negocio()
$$;
revoke execute on function public.mi_plan() from public, anon;
grant execute on function public.mi_plan() to authenticated;

-- ---------------------------------------------------------------------
-- Superadmin: usuarios de un negocio (con último acceso)
-- ---------------------------------------------------------------------
create or replace function public.sa_usuarios(p_negocio uuid)
returns table (id uuid, usuario text, nombre text, rol text, es_admin boolean, activo boolean,
               ultimo_acceso timestamptz, creado timestamptz)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.es_superadmin() then
    raise exception 'Solo el superadministrador' using errcode = '42501';
  end if;
  return query
  select u.id, u.usuario, u.nombre, r.nombre, coalesce(r.es_admin, false), u.activo,
         a.last_sign_in_at, u.created_at
  from public.usuarios u
  left join public.roles r on r.id = u.rol_id
  left join auth.users a on a.id = u.id
  where u.negocio_id = p_negocio
  order by coalesce(r.es_admin, false) desc, u.activo desc, u.usuario;
end $$;
revoke execute on function public.sa_usuarios(uuid) from public, anon;
grant execute on function public.sa_usuarios(uuid) to authenticated;

-- Resumen por negocio para la tabla del panel (activos / total)
create or replace function public.sa_conteo_usuarios()
returns table (negocio_id uuid, activos bigint, total bigint)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.es_superadmin() then
    raise exception 'Solo el superadministrador' using errcode = '42501';
  end if;
  return query
  select u.negocio_id, count(*) filter (where u.activo), count(*)
  from public.usuarios u group by u.negocio_id;
end $$;
revoke execute on function public.sa_conteo_usuarios() from public, anon;
grant execute on function public.sa_conteo_usuarios() to authenticated;

-- ---------------------------------------------------------------------
-- Superadmin: cambiar el nombre de usuario (también el correo interno
-- usuario@negocio.pos.local con el que Supabase valida el inicio de sesión)
-- ---------------------------------------------------------------------
create or replace function public.sa_cambiar_usuario(p_usuario uuid, p_nuevo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_nuevo text := lower(trim(coalesce(p_nuevo, '')));
  v_viejo text; v_neg uuid; v_codigo text; v_correo text;
begin
  if not public.es_superadmin() then
    raise exception 'Solo el superadministrador' using errcode = '42501';
  end if;
  if v_nuevo !~ '^[a-z0-9._-]{2,40}$' then
    raise exception 'Usuario no válido: solo minúsculas, números, punto y guion (2 a 40)';
  end if;
  select u.usuario, u.negocio_id, n.codigo into v_viejo, v_neg, v_codigo
  from public.usuarios u join public.negocios n on n.id = u.negocio_id
  where u.id = p_usuario
  for update of u;
  if v_viejo is null then raise exception 'Usuario no encontrado'; end if;
  if v_viejo = v_nuevo then
    return jsonb_build_object('usuario', v_nuevo, 'cambiado', false);
  end if;
  if exists (select 1 from public.usuarios where negocio_id = v_neg and usuario = v_nuevo) then
    raise exception 'Ya existe el usuario "%" en este negocio', v_nuevo;
  end if;
  v_correo := v_nuevo || '@' || v_codigo || '.pos.local';
  if exists (select 1 from auth.users where lower(email) = v_correo and id <> p_usuario) then
    raise exception 'Ya existe el usuario "%" en este negocio', v_nuevo;
  end if;

  update auth.users
     set email = v_correo,
         raw_user_meta_data = coalesce(raw_user_meta_data, '{}'::jsonb) || jsonb_build_object('usuario', v_nuevo),
         updated_at = now()
   where id = p_usuario;
  update auth.identities
     set identity_data = identity_data || jsonb_build_object('email', v_correo),
         updated_at = now()
   where user_id = p_usuario and provider = 'email';
  update public.usuarios set usuario = v_nuevo where id = p_usuario;

  insert into public.auditoria (negocio_id, usuario_id, accion, tabla, registro_id, detalle)
  values (v_neg, auth.uid(), 'cambiar_nombre_usuario', 'usuarios', p_usuario::text,
          jsonb_build_object('antes', v_viejo, 'despues', v_nuevo, 'desde', 'plataforma'));
  return jsonb_build_object('usuario', v_nuevo, 'antes', v_viejo, 'cambiado', true);
end $$;
revoke execute on function public.sa_cambiar_usuario(uuid, text) from public, anon;
grant execute on function public.sa_cambiar_usuario(uuid, text) to authenticated;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0037_planes_sucursales.sql
-- =====================================================================
-- 0037 · Límite de sucursales activas por plan
--  · planes.max_sucursales (vacío = sin límite de sucursales).
--  · Se revisa en la base al crear o reactivar una sucursal.
--  · Desactivar una sucursal libera su lugar; nada se desactiva solo si
--    se baja el límite.
--  · mi_plan() y sa_conteo_usuarios() incluyen las sucursales.
-- =====================================================================

alter table public.planes add column if not exists max_sucursales int;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'planes_max_sucursales_rango') then
    alter table public.planes add constraint planes_max_sucursales_rango
      check (max_sucursales is null or max_sucursales between 1 and 1000);
  end if;
end $$;

create or replace function public.tg_sucursales_limite()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_max int; v_plan text; v_activas int;
begin
  if new.activo and (tg_op = 'INSERT' or not old.activo) then
    select p.max_sucursales, p.nombre into v_max, v_plan
    from public.negocios n join public.planes p on p.id = n.plan_id
    where n.id = new.negocio_id
    for update of n;                       -- evita que dos altas simultáneas pasen el límite
    if v_max is not null then
      select count(*) into v_activas from public.sucursales
      where negocio_id = new.negocio_id and activo and id <> new.id;
      if v_activas >= v_max then
        raise exception 'El plan % permite % sucursales activas y ya hay %. Desactiva una o pide un plan mayor.', v_plan, v_max, v_activas
          using errcode = 'P0001';
      end if;
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.tg_sucursales_limite() from public, anon, authenticated;
drop trigger if exists sucursales_limite on public.sucursales;
create trigger sucursales_limite before insert or update of activo on public.sucursales
  for each row execute function public.tg_sucursales_limite();

create or replace function public.mi_plan()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'plan', p.nombre,
    'max_usuarios', p.max_usuarios,
    'activos', (select count(*) from public.usuarios u where u.negocio_id = n.id and u.activo),
    'max_sucursales', p.max_sucursales,
    'sucursales_activas', (select count(*) from public.sucursales x where x.negocio_id = n.id and x.activo))
  from public.negocios n left join public.planes p on p.id = n.plan_id
  where n.id = public.mi_negocio()
$$;
revoke execute on function public.mi_plan() from public, anon;
grant execute on function public.mi_plan() to authenticated;

drop function if exists public.sa_conteo_usuarios();
create function public.sa_conteo_usuarios()
returns table (negocio_id uuid, activos bigint, total bigint, sucursales_activas bigint)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.es_superadmin() then
    raise exception 'Solo el superadministrador' using errcode = '42501';
  end if;
  return query
  select n.id,
         (select count(*) from public.usuarios u where u.negocio_id = n.id and u.activo),
         (select count(*) from public.usuarios u where u.negocio_id = n.id),
         (select count(*) from public.sucursales x where x.negocio_id = n.id and x.activo)
  from public.negocios n;
end $$;
revoke execute on function public.sa_conteo_usuarios() from public, anon;
grant execute on function public.sa_conteo_usuarios() to authenticated;

notify pgrst, 'reload schema';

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

-- >>>>>>>>>>>>>>>>>>>> 0040_imagenes_seguras.sql
-- =====================================================================
-- 0040 · Imágenes de marca seguras
--  · El depósito público "marcas" (logos y fondos) ya no acepta SVG:
--    un SVG es texto y puede llevar código. La pantalla ahora convierte
--    todo logo a PNG antes de subirlo; esto lo hace cumplir el servidor.
--  · logo_url y fondo_url solo pueden ser direcciones https (nada de
--    javascript:, data: u otros esquemas).
--  · Aviso si algún negocio todavía tiene un logo o fondo en SVG.
-- =====================================================================

do $$
begin
  if exists (select 1 from information_schema.schemata where schema_name = 'storage') then
    update storage.buckets
       set allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp'],
           file_size_limit = 2097152
     where id = 'marcas';
  end if;
end $$;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'negocios_imagenes_https') then
    alter table public.negocios add constraint negocios_imagenes_https
      check ((logo_url is null or logo_url ~* '^https://[^\s"''<>]+$')
         and (fondo_url is null or fondo_url ~* '^https://[^\s"''<>]+$')) not valid;
  end if;
  begin
    alter table public.negocios validate constraint negocios_imagenes_https;
  exception when check_violation then
    raise notice 'Hay negocios con una dirección de logo o fondo que no es https: corrígela desde la plataforma (Marca).';
  end;
end $$;

do $$
declare r record;
begin
  for r in select codigo from public.negocios
           where logo_url ~* '\.svg(\?|$)' or fondo_url ~* '\.svg(\?|$)'
  loop
    raise notice 'El negocio "%" tiene un logo o fondo en SVG: vuelve a subirlo desde la plataforma (Marca) y se convertirá a PNG.', r.codigo;
  end loop;
end $$;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0041_sesiones_y_roles.sql
-- 0041 · Revisión de seguridad (la misma que se hizo en el gestor nube)
--
-- 1. Una sesión cerrada deja de servir en ese momento. El pase que da Supabase al entrar vale hasta una hora,
--    aunque antes se cierre la sesión, se cambie la clave o se bloquee la cuenta: si alguien lo hubiera copiado,
--    seguía sirviendo. Ahora la base revisa que la sesión siga abierta.
-- 2. Quien gestiona usuarios sin ser administrador ya no puede darse más poder: no vuelve administrador ningún rol,
--    no cambia el suyo, no reparte permisos que él mismo no tiene y no modifica a un administrador.
--    También se corrige la protección de la ficha de usuario, que no se estaba aplicando (comparaba el usuario de
--    la función en vez del de quien llama): ahora nadie cambia el usuario de entrada ni se asigna el rol de administrador.
-- 3. Lo que cada quien no necesita ver: el usuario de entrada de los demás solo lo ve quien gestiona usuarios,
--    y los costos de ventas, movimientos e historial de precios solo quien tiene «Ver costos y márgenes».
-- 4. La factura electrónica (FEL) solo la activa el superadministrador.
--
-- No borra ni cambia datos. Se puede ejecutar más de una vez.

-- ---------------------------------------------------------------- 1. sesión viva
create or replace function public.yo() returns uuid language plpgsql stable security definer set search_path = '' as $$
declare u uuid := auth.uid(); s text;
begin
  if u is null then return null; end if;
  s := coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'session_id',
                nullif(current_setting('request.jwt.claim.session_id', true), ''));
  begin
    -- Si la base no pudiera leer las sesiones (sin la tabla, sin permiso o con reglas por fila), sigue como antes
    if s is null or exists (select 1 from auth.sessions where id = s::uuid) or row_security_active('auth.sessions') then
      return u;
    end if;
  exception when undefined_table or insufficient_privilege or invalid_text_representation then return u;
  end;
  -- En una petición de la página se avisa con un error que ella reconoce (HTTP 401) para volver a la entrada
  if coalesce(current_setting('request.method', true), '') <> '' then
    raise exception 'Tu sesión se cerró. Entra de nuevo.' using errcode = 'PT401';
  end if;
  return null;
end $$;
revoke all on function public.yo() from public, anon;
grant execute on function public.yo() to authenticated;

-- Para VERIFICAR_SEGURIDAD: si la base puede comprobar las sesiones
create or replace function public.sesiones_comprobables() returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  perform 1 from auth.sessions limit 1;
  return not row_security_active('auth.sessions');
exception when undefined_table or insufficient_privilege then return false;
end $$;
revoke all on function public.sesiones_comprobables() from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.mi_negocio()
 RETURNS uuid
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select negocio_id from public.usuarios
  where id = public.yo() and activo
$function$;
CREATE OR REPLACE FUNCTION public.tengo_permiso(p_permiso text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1
    from public.usuarios u
    join public.roles r on r.id = u.rol_id
    where u.id = public.yo() and u.activo
      and ( r.es_admin
            or exists (select 1 from public.rol_permisos rp
                       where rp.rol_id = r.id and rp.permiso = p_permiso) )
  )
$function$;
CREATE OR REPLACE FUNCTION public.puede_alguno(p_permisos text[])
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1
    from public.usuarios u
    join public.roles r on r.id = u.rol_id
    where u.id = public.yo() and u.activo
      and ( r.es_admin
            or exists (select 1 from public.rol_permisos rp
                       where rp.rol_id = r.id and rp.permiso = any (p_permisos)) )
  )
$function$;
CREATE OR REPLACE FUNCTION public.puedo_sucursal(p_sucursal uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1 from public.usuarios u
    join public.roles r on r.id = u.rol_id
    join public.sucursales s on s.id = p_sucursal and s.negocio_id = u.negocio_id and s.activo
    where u.id = public.yo() and u.activo
      and ( r.es_admin or u.todas_sucursales or u.sucursal_id = p_sucursal
            or exists (select 1 from public.usuario_sucursales us
                       where us.usuario_id = u.id and us.sucursal_id = p_sucursal) )
  )
$function$;
CREATE OR REPLACE FUNCTION public.es_superadmin()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from public.superadmins where user_id = public.yo())
     and (coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
          or not exists (select 1 from auth.mfa_factors f
                          where f.user_id = public.yo() and f.status = 'verified'))
$function$;
CREATE OR REPLACE FUNCTION public.mi_sesion()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  where u.id = public.yo() and u.activo and n.activo
$function$;

-- ¿Quien hace el cambio es administrador de su negocio (o el superadministrador)?
create or replace function public._llamador_es_admin() returns boolean language sql stable security definer set search_path = '' as $$
  select public.es_superadmin()
      or exists (select 1 from public.usuarios u join public.roles r on r.id = u.rol_id
                 where u.id = public.yo() and u.activo and r.es_admin)
$$;
revoke all on function public._llamador_es_admin() from public, anon, authenticated;

-- ---------------------------------------------------------------- 2. no darse más poder
-- La ficha del usuario. Antes comparaba current_user, que dentro de esta función es su dueño y no quien llama:
-- por eso no se aplicaba. Ahora mira el rol de la petición.
CREATE OR REPLACE FUNCTION public.tg_usuarios_proteger()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if coalesce(current_setting('role', true), '') in ('authenticated', 'anon') and not public.es_superadmin() then
    new.id := old.id;
    new.negocio_id := old.negocio_id;
    new.usuario := old.usuario;
    if new.rol_id is distinct from old.rol_id
       and (select es_admin from public.roles where id = new.rol_id)
       and not exists (select 1 from public.usuarios u join public.roles r on r.id = u.rol_id
                       where u.id = auth.uid() and r.es_admin) then
      raise exception 'Solo un administrador puede asignar el rol de Administrador' using errcode = '42501';
    end if;
    -- 0041: a un administrador solo lo cambia otro administrador (nombre, rol, sucursal o estado)
    if not public._llamador_es_admin()
       and exists (select 1 from public.roles where id = old.rol_id and es_admin)
       and (row(new.nombre, new.rol_id, new.sucursal_id, new.todas_sucursales, new.activo)
            is distinct from row(old.nombre, old.rol_id, old.sucursal_id, old.todas_sucursales, old.activo)) then
      raise exception 'Solo un administrador puede modificar a otro administrador' using errcode = '42501';
    end if;
    if old.id = auth.uid() and (new.activo is distinct from old.activo or new.rol_id is distinct from old.rol_id) then
      raise exception 'No puedes cambiar tu propio rol ni desactivarte' using errcode = '42501';
    end if;
  end if;
  return new;
end $function$;

-- Roles: el de administrador, y el tuyo propio, solo los cambia un administrador
create or replace function public.tg_roles_proteger() returns trigger language plpgsql security definer set search_path = '' as $$
declare v_mio uuid;
begin
  if coalesce(current_setting('role', true), '') not in ('authenticated', 'anon') or public._llamador_es_admin() then
    return coalesce(new, old);
  end if;
  select rol_id into v_mio from public.usuarios where id = public.yo();
  if tg_op in ('UPDATE', 'DELETE') and (old.es_admin or old.id = v_mio) then
    raise exception 'Solo un administrador puede cambiar el rol de Administrador o el rol que tú tienes' using errcode = '42501';
  end if;
  if tg_op in ('INSERT', 'UPDATE') and new.es_admin then
    raise exception 'Solo un administrador puede crear roles de administrador' using errcode = '42501';
  end if;
  return coalesce(new, old);
end $$;
drop trigger if exists roles_proteger on public.roles;
create trigger roles_proteger before insert or update or delete on public.roles
  for each row execute function public.tg_roles_proteger();

-- Permisos de un rol: nadie se cambia los suyos ni reparte permisos que no tiene (salvo un administrador)
create or replace function public.tg_rol_permisos_proteger() returns trigger language plpgsql security definer set search_path = '' as $$
declare v_mio uuid; f public.rol_permisos := coalesce(new, old);
begin
  if coalesce(current_setting('role', true), '') not in ('authenticated', 'anon') or public._llamador_es_admin() then
    return coalesce(new, old);
  end if;
  select rol_id into v_mio from public.usuarios where id = public.yo();
  if f.rol_id = v_mio then
    raise exception 'No puedes cambiar los permisos de tu propio rol: pídeselo a un administrador' using errcode = '42501';
  end if;
  if exists (select 1 from public.roles where id = f.rol_id and es_admin) then
    raise exception 'Solo un administrador puede cambiar el rol de Administrador' using errcode = '42501';
  end if;
  if tg_op = 'INSERT' and not public.tengo_permiso(new.permiso) then
    raise exception 'Solo puedes dar permisos que tú también tienes (%)', new.permiso using errcode = '42501';
  end if;
  return coalesce(new, old);
end $$;
drop trigger if exists rol_permisos_proteger on public.rol_permisos;
create trigger rol_permisos_proteger before insert or update or delete on public.rol_permisos
  for each row execute function public.tg_rol_permisos_proteger();

-- Sucursales asignadas a un administrador: solo las cambia un administrador
create or replace function public.tg_usuario_sucursales_proteger() returns trigger language plpgsql security definer set search_path = '' as $$
declare f public.usuario_sucursales := coalesce(new, old);
begin
  if coalesce(current_setting('role', true), '') in ('authenticated', 'anon') and not public._llamador_es_admin()
     and exists (select 1 from public.usuarios u join public.roles r on r.id = u.rol_id where u.id = f.usuario_id and r.es_admin) then
    raise exception 'Solo un administrador puede modificar a otro administrador' using errcode = '42501';
  end if;
  return coalesce(new, old);
end $$;
revoke all on function public.tg_roles_proteger(), public.tg_rol_permisos_proteger(), public.tg_usuario_sucursales_proteger() from public, anon, authenticated;
drop trigger if exists usuario_sucursales_proteger on public.usuario_sucursales;
create trigger usuario_sucursales_proteger before insert or update or delete on public.usuario_sucursales
  for each row execute function public.tg_usuario_sucursales_proteger();

-- ---------------------------------------------------------------- 3. lo que no hace falta ver
-- El usuario de entrada de los demás: solo para quien gestiona usuarios (con él se intenta adivinar la clave)
revoke select on public.usuarios from authenticated;
grant select (id, negocio_id, nombre, rol_id, sucursal_id, todas_sucursales, activo, created_at, updated_at) on public.usuarios to authenticated;
create or replace function public.lista_usuarios() returns table (id uuid, usuario text) language sql stable security definer set search_path = '' as $$
  select u.id, u.usuario from public.usuarios u
  where u.negocio_id = public.mi_negocio() and (u.id = public.yo() or public.tengo_permiso('usuarios.gestionar'))
$$;
revoke all on function public.lista_usuarios() from public, anon;
grant execute on function public.lista_usuarios() to authenticated;

-- Costos: las pantallas los piden a funciones que revisan «Ver costos y márgenes»; leyendo la tabla ya no salen
revoke select on public.venta_detalle from authenticated;
grant select (id, venta_id, negocio_id, producto_id, descripcion, cantidad, cantidad_devuelta, precio_lista, precio_unitario, precio_final, subtotal) on public.venta_detalle to authenticated;
revoke select on public.movimientos from authenticated;
grant select (id, negocio_id, sucursal_id, producto_id, tipo, cantidad, saldo, documento_tipo, documento_id, folio, motivo, usuario_id, created_at) on public.movimientos to authenticated;
revoke select on public.historial_precios from authenticated;
grant select (id, negocio_id, producto_id, precio_anterior, precio_nuevo, motivo, usuario_id, created_at) on public.historial_precios to authenticated;

-- ---------------------------------------------------------------- 5. más rápido
-- Las reglas de acceso calculaban «tu negocio» y «tus permisos» fila por fila. Entre paréntesis con select, la base lo
-- calcula una sola vez por consulta: mismo resultado, y las listas largas cargan varias veces más rápido.
do $$
declare p record; u text; w text;
  envolver constant text := '(?<!SELECT |select )((public\.)?(mi_negocio|es_superadmin)\(\)|(public\.)?(tengo_permiso|puede_alguno)\((''[^'']*''::text|ARRAY\[[^\]]*\])\))';
begin
  for p in select * from pg_policies where schemaname = 'public' loop
    u := regexp_replace(p.qual, envolver, '(select \1)', 'g');
    w := regexp_replace(p.with_check, envolver, '(select \1)', 'g');
    if u is distinct from p.qual then execute format('alter policy %I on public.%I using (%s)', p.policyname, p.tablename, u); end if;
    if w is distinct from p.with_check then execute format('alter policy %I on public.%I with check (%s)', p.policyname, p.tablename, w); end if;
  end loop;
end $$;

-- ---------------------------------------------------------------- 4. FEL
CREATE OR REPLACE FUNCTION public.tg_negocios_proteger()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
begin
  if current_user in ('authenticated', 'anon') and not public.es_superadmin() then
    new.id := old.id;
    new.codigo := old.codigo;
    new.activo := old.activo;
    new.logo_url := old.logo_url;
    new.fondo_url := old.fondo_url;
    new.color_primario := old.color_primario;
    new.eslogan := old.eslogan;
    new.respaldo_habilitado := old.respaldo_habilitado;
    new.plan_id := old.plan_id;     -- 0036: el plan solo lo asigna el superadmin
    new.fel_habilitado := old.fel_habilitado;  -- 0041: la factura electrónica la activa el superadmin
    new.fel_config := old.fel_config;
  end if;
  return new;
end $function$;

notify pgrst, 'reload schema';

