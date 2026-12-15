-- =====================================================================
--  ACTUALIZACIÓN: Configuración del Inventario (migración 0012)
--  Umbral general de "Bajo Stock", mínimo por producto, inversión y lotes.
--  Supabase → SQL Editor → pega todo y "Run". Ejecútalo UNA sola vez
--  (después de ACTUALIZAR_0009_0011.sql).
-- =====================================================================


-- =====================================================================
-- 0012_inventario_config.sql — Configuración e indicadores del Inventario
-- (lo que tenía inventario.html del sistema anterior)
--
--  * Umbral general de "Bajo Stock" por negocio (antes se guardaba solo en
--    el navegador). Cada producto puede tener su propio mínimo; si es 0
--    se usa el umbral general.
--  * Inversión por producto (stock × costo promedio) para quien ve costos.
--  * "Lotes disponibles": de qué ingresos viene la existencia actual,
--    con el criterio PEPS/FIFO del sistema anterior (lo más antiguo sale primero).
-- =====================================================================

alter table public.negocios add column if not exists stock_minimo_general numeric(14,3) not null default 5
  check (stock_minimo_general >= 0);

-- Umbral general del negocio
create or replace function public.configurar_stock_minimo(p_general numeric)
returns numeric language plpgsql security definer set search_path = public as $$
declare v_neg uuid := public.mi_negocio();
begin
  if v_neg is null or not (public.tengo_permiso('inventario.ajustar') or public.tengo_permiso('config.editar')) then
    raise exception 'No tienes permiso para cambiar el umbral de stock' using errcode = '42501';
  end if;
  if p_general is null or p_general < 0 then raise exception 'El umbral debe ser un número mayor o igual a 0'; end if;
  update public.negocios set stock_minimo_general = round(p_general, 3) where id = v_neg;
  return round(p_general, 3);
end $$;

-- Mínimo propio de un producto (0 = usar el umbral general)
create or replace function public.definir_stock_minimo(p_producto uuid, p_minimo numeric)
returns void language plpgsql security definer set search_path = public as $$
declare v_neg uuid := public.mi_negocio();
begin
  if v_neg is null or not (public.tengo_permiso('inventario.ajustar') or public.tengo_permiso('productos.editar')) then
    raise exception 'No tienes permiso para cambiar el stock mínimo' using errcode = '42501';
  end if;
  if p_minimo is null or p_minimo < 0 then raise exception 'El mínimo debe ser mayor o igual a 0'; end if;
  update public.productos set stock_minimo = round(p_minimo, 3) where id = p_producto and negocio_id = v_neg;
  if not found then raise exception 'Producto no encontrado'; end if;
end $$;

-- Costos para calcular la inversión (solo con permiso de ver costos)
create or replace function public.costos_inventario()
returns table (producto_id uuid, costo_promedio numeric, ultimo_costo numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('inventario.ver_costos');
begin
  return query select p.id, p.costo_promedio, p.ultimo_costo from public.productos p where p.negocio_id = v_neg;
end $$;

-- Lotes disponibles de un producto en una sucursal (PEPS/FIFO)
create or replace function public.lotes_disponibles(p_producto uuid, p_sucursal uuid)
returns table (fecha timestamptz, documento text, proveedor text, cantidad_ingresada numeric,
               restante numeric, costo_unitario numeric, inversion numeric)
language plpgsql stable security definer set search_path = public as $$
declare
  v_neg    uuid := public.exigir_permiso('inventario.ver');
  v_costos boolean := public.tengo_permiso('inventario.ver_costos');
  v_stock  numeric;
  v_prom   numeric;
begin
  if not public.puedo_sucursal(p_sucursal) then raise exception 'Sin acceso a esa sucursal' using errcode = '42501'; end if;
  select coalesce((select s.cantidad from public.stock s where s.sucursal_id = p_sucursal and s.producto_id = p_producto), 0),
         p.costo_promedio
    into v_stock, v_prom
  from public.productos p where p.id = p_producto and p.negocio_id = v_neg;
  if not found then raise exception 'Producto no encontrado'; end if;

  return query
  with ing as (
    select c.fecha, c.folio || coalesce(' · Doc. ' || c.numero_documento, '') as doc, pr.nombre as prov,
           d.cantidad, d.costo_unitario,
           sum(d.cantidad) over (order by c.fecha desc, d.id rows unbounded preceding) as acum
    from public.compra_detalle d
    join public.compras c on c.id = d.compra_id
    left join public.proveedores pr on pr.id = c.proveedor_id
    where d.producto_id = p_producto and c.sucursal_id = p_sucursal and c.estado = 'REGISTRADA'
  ),
  lotes as (
    -- la existencia actual corresponde a los ingresos más recientes
    select i.fecha, i.doc, i.prov, i.cantidad,
           greatest(0, least(i.cantidad, v_stock - (i.acum - i.cantidad))) as rest, i.costo_unitario
    from ing i
  ),
  sin_ingreso as (
    select greatest(0, v_stock - coalesce((select sum(cantidad) from ing), 0)) as rest
  )
  select null::timestamptz, 'Inventario inicial / traslados'::text, null::text, null::numeric, x.rest,
         case when v_costos then v_prom end, case when v_costos then round(x.rest * v_prom, 2) end
  from sin_ingreso x where x.rest > 0
  union all
  select l.fecha, l.doc, l.prov, l.cantidad, l.rest,
         case when v_costos then l.costo_unitario end, case when v_costos then round(l.rest * l.costo_unitario, 2) end
  from lotes l where l.rest > 0
  order by 1 nulls first;
end $$;

revoke execute on function public.configurar_stock_minimo(numeric) from public, anon;
revoke execute on function public.definir_stock_minimo(uuid, numeric) from public, anon;
revoke execute on function public.costos_inventario() from public, anon;
revoke execute on function public.lotes_disponibles(uuid, uuid) from public, anon;
grant execute on function public.configurar_stock_minimo(numeric) to authenticated;
grant execute on function public.definir_stock_minimo(uuid, numeric) to authenticated;
grant execute on function public.costos_inventario() to authenticated;
grant execute on function public.lotes_disponibles(uuid, uuid) to authenticated;

-- Avisa a la API (PostgREST) que hay funciones nuevas
notify pgrst, 'reload schema';
