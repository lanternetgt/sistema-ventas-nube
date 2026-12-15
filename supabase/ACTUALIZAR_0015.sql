-- =====================================================================
--  ACTUALIZACIÓN: orden estable de las líneas de ingreso (migración 0015)
--  Necesaria ANTES de MIGRAR_DATOS.sql. Supabase → SQL Editor → "Run". Una vez.
-- =====================================================================

-- =====================================================================
-- 0015_orden_lineas.sql — Orden estable de las líneas de cada ingreso
--
-- Cuando un mismo ingreso trae el mismo producto en varias líneas con
-- distinto costo, los lotes (PEPS) necesitan saber cuál se registró primero.
-- "linea" es un número que crece con cada línea guardada.
-- =====================================================================
alter table public.compra_detalle add column if not exists linea bigserial;
create index if not exists compra_detalle_prod_linea on public.compra_detalle (producto_id, linea);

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
           sum(d.cantidad) over (order by c.fecha desc, d.linea desc rows unbounded preceding) as acum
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


create or replace function public.costos_inventario(p_sucursal uuid default null)
returns table (producto_id uuid, costo_promedio numeric, inversion numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('inventario.ver_costos');
begin
  if p_sucursal is not null and not public.puedo_sucursal(p_sucursal) then
    raise exception 'Sin acceso a esa sucursal' using errcode = '42501';
  end if;
  return query
  with st as (
    select s.sucursal_id, s.producto_id, greatest(s.cantidad, 0) as cant
    from public.stock s
    where s.negocio_id = v_neg and (p_sucursal is null or s.sucursal_id = p_sucursal)
  ),
  ing as (
    select c.sucursal_id, d.producto_id, d.cantidad, d.costo_unitario,
           sum(d.cantidad) over (partition by c.sucursal_id, d.producto_id order by c.fecha desc, d.linea desc rows unbounded preceding) as acum
    from public.compra_detalle d
    join public.compras c on c.id = d.compra_id
    where c.negocio_id = v_neg and c.estado = 'REGISTRADA' and (p_sucursal is null or c.sucursal_id = p_sucursal)
  ),
  por_lote as (
    select i.sucursal_id, i.producto_id,
           sum(greatest(0, least(i.cantidad, st.cant - (i.acum - i.cantidad))) * i.costo_unitario) as inv,
           sum(i.cantidad) as comprado
    from ing i join st on st.sucursal_id = i.sucursal_id and st.producto_id = i.producto_id
    group by i.sucursal_id, i.producto_id
  )
  select p.id, p.costo_promedio,
         round(coalesce(sum(coalesce(l.inv, 0) + greatest(0, st.cant - coalesce(l.comprado, 0)) * p.costo_promedio), 0), 2)
  from public.productos p
  left join st on st.producto_id = p.id
  left join por_lote l on l.sucursal_id = st.sucursal_id and l.producto_id = p.id
  where p.negocio_id = v_neg
  group by p.id, p.costo_promedio;
end $$;

revoke execute on function public.lotes_disponibles(uuid, uuid) from public, anon;
grant execute on function public.lotes_disponibles(uuid, uuid) to authenticated;
revoke execute on function public.costos_inventario(uuid) from public, anon;
grant execute on function public.costos_inventario(uuid) to authenticated;

notify pgrst, 'reload schema';
