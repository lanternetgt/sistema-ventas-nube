-- =====================================================================
--  ACTUALIZACIÓN 0028 — Estadísticas por cliente y por producto
--  Requiere haber ejecutado antes ACTUALIZAR_0025_a_0027.sql.
--  Supabase → SQL Editor → pega todo → "Run". Se puede ejecutar más de una vez.
--   0028 · Función estadisticas_ventas para la pantalla Estadísticas
--          (ganancia con PEPS/FIFO global, como resumen_ventas.html)
-- =====================================================================

-- >>>>>>>>>>>>>>>>>>>> 0028_estadisticas.sql
-- =====================================================================
--  0028 · Estadísticas por cliente y por producto (resumen_ventas.html)
--  Devuelve cada línea vendida del período (ventas completadas, sin lo
--  devuelto) con su inversión calculada con PEPS/FIFO GLOBAL, igual que el
--  sistema anterior: los lotes de ingreso de cada producto se ordenan del
--  más antiguo al más nuevo y las ventas del período los van consumiendo en
--  orden de fecha. Las unidades sin lote con costo no suman inversión.
--  El navegador agrupa por cliente o por producto; los costos se calculan
--  aquí para no tener que descargar todos los ingresos.
-- =====================================================================
create or replace function public.estadisticas_ventas(
  p_desde timestamptz, p_hasta timestamptz, p_sucursal uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_permiso('reportes.ver');
  v_res jsonb;
begin
  if p_hasta <= p_desde then raise exception 'La fecha inicio no puede ser mayor que la fecha fin'; end if;
  with lin as (
    select d.id, x.id as venta, x.folio, x.fecha, x.tipo_pago, x.cliente_id, d.producto_id,
           (d.cantidad - d.cantidad_devuelta) as cant, d.precio_final,
           round((d.cantidad - d.cantidad_devuelta) * d.precio_final, 2) as total
    from public.ventas x
    join public.venta_detalle d on d.venta_id = x.id
    where x.negocio_id = v_neg and x.estado = 'COMPLETADA'
      and x.fecha >= p_desde and x.fecha < p_hasta
      and (p_sucursal is null or x.sucursal_id = p_sucursal)
      and d.cantidad - d.cantidad_devuelta > 0
  ),
  acum as (   -- tramo de unidades que consume cada línea: (fin - cant, fin]
    select l.*, sum(l.cant) over (partition by l.producto_id order by l.fecha, l.folio, l.id
                                  rows unbounded preceding) as fin
    from lin l
  ),
  lotes as (  -- tramo de unidades de cada lote: (l_fin - cantidad, l_fin]
    select d.producto_id, d.cantidad, d.costo_unitario,
           sum(d.cantidad) over (partition by d.producto_id order by c.fecha, d.linea
                                 rows unbounded preceding) as l_fin
    from public.compra_detalle d
    join public.compras c on c.id = d.compra_id
    where c.negocio_id = v_neg and c.estado = 'REGISTRADA' and d.cantidad > 0 and d.costo_unitario > 0
      and d.producto_id in (select producto_id from lin)
  ),
  inv as (
    select a.id,
           coalesce(sum(greatest(0, least(a.fin, l.l_fin) - greatest(a.fin - a.cant, l.l_fin - l.cantidad))
                        * l.costo_unitario), 0) as inversion
    from acum a left join lotes l on l.producto_id = a.producto_id
    group by a.id
  )
  select jsonb_build_object(
    'lineas', coalesce((
      select jsonb_agg(jsonb_build_object(
               'v', a.venta, 'f', a.folio, 't', a.fecha, 'tp', a.tipo_pago, 'c', a.cliente_id, 'p', a.producto_id,
               'q', a.cant, 'pu', a.precio_final, 'tot', a.total, 'inv', round(i.inversion, 4))
             order by a.fecha desc)
      from acum a join inv i on i.id = a.id), '[]'::jsonb),
    'clientes', coalesce((
      select jsonb_object_agg(c.id, jsonb_build_object('n', c.nombre, 'cod', c.codigo, 'tel', c.telefono,
               'nit', c.nit, 'email', c.email, 'cf', c.es_consumidor_final))
      from public.clientes c where c.id in (select cliente_id from lin)), '{}'::jsonb),
    'productos', coalesce((
      select jsonb_object_agg(p.id, jsonb_build_object('n', p.nombre, 'cod', p.codigo, 'm', p.marca))
      from public.productos p where p.id in (select producto_id from lin)), '{}'::jsonb)
  ) into v_res;
  return v_res;
end $$;
revoke execute on function public.estadisticas_ventas(timestamptz, timestamptz, uuid) from public, anon;
grant execute on function public.estadisticas_ventas(timestamptz, timestamptz, uuid) to authenticated;

notify pgrst, 'reload schema';
