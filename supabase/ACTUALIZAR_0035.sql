-- =====================================================================
--  ACTUALIZACIÓN 0035 — Corregir un ingreso
--  Requiere haber ejecutado antes ACTUALIZAR_0034.sql.
--  Supabase → SQL Editor → pega todo → "Run". Se puede ejecutar más de una vez.
--   0035 · Botón "Editar" en el detalle del ingreso, dentro del tiempo que
--          se configure (60 min por defecto). Los productos con ventas o
--          movimientos posteriores no se pueden cambiar ni quitar.
-- =====================================================================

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
