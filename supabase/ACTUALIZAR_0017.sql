-- =====================================================================
--  ACTUALIZACIÓN: Resumen calculado igual que el sistema anterior (0017)
--  Supabase → SQL Editor → "Run". Una sola vez.
-- =====================================================================

-- =====================================================================
-- 0017_resumen_compatible.sql — Resumen calculado igual que el sistema anterior
--
--  * Inversión: el costo de cada producto vendido se toma de los ingresos
--    más antiguos (PEPS desde el primer lote, igual que resumen.html).
--    Se cuentan las ventas de contado y de crédito del período.
--  * Ganancia neta: (contado − inversión del contado) + ganancia de los pagos;
--    cada pago gana  monto − inversión de su venta × (monto / total de la venta).
--  * N° transacciones: líneas vendidas (productos), como en el sistema anterior.
--  * Saldo pendiente: de las ventas a crédito del período, menos los pagos del período.
--    (El saldo actual de todas las cuentas sigue disponible como "saldo_actual".)
-- =====================================================================

-- Costo de vender p_cant unidades según los ingresos más antiguos del producto
create or replace function public._costo_resumen(p_negocio uuid, p_producto uuid, p_cant numeric)
returns numeric language sql stable security definer set search_path = public as $$
  select coalesce(sum(greatest(0, least(l.cantidad, p_cant - (l.acum - l.cantidad))) * l.costo_unitario), 0)
  from (select d.cantidad, d.costo_unitario,
               sum(d.cantidad) over (order by c.fecha, d.linea rows unbounded preceding) as acum
        from public.compra_detalle d
        join public.compras c on c.id = d.compra_id
        where c.negocio_id = p_negocio and d.producto_id = p_producto and c.estado = 'REGISTRADA'
          and d.cantidad > 0 and d.costo_unitario > 0) l
$$;
revoke execute on function public._costo_resumen(uuid, uuid, numeric) from public, anon, authenticated;

create or replace function public.resumen_periodo(
  p_desde timestamptz, p_hasta timestamptz, p_sucursal uuid default null, p_desfase_min int default 0)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_permiso('reportes.ver');
  v_tz  text := (select zona_horaria from public.negocios where id = v_neg);
  v_res jsonb;
begin
  with v as (
    select x.id, x.folio, x.fecha, x.tipo_pago, x.cliente_id, x.usuario_id, x.saldo_pendiente, x.cuotas, x.recargo,
           coalesce(sum(round((d.cantidad - d.cantidad_devuelta) * d.precio_final, 2)), 0) as total,
           coalesce(sum(public._costo_resumen(x.negocio_id, d.producto_id, d.cantidad - d.cantidad_devuelta)), 0) as costo,
           count(d.id) as items
    from public.ventas x
    left join public.venta_detalle d on d.venta_id = x.id
    where x.negocio_id = v_neg and x.estado = 'COMPLETADA'
      and x.fecha >= p_desde and x.fecha < p_hasta
      and (p_sucursal is null or x.sucursal_id = p_sucursal)
    group by x.id
  ),
  pg as (   -- pagos (abonos) del período con su ganancia proporcional
    select a.id, a.folio, a.fecha, a.monto, a.metodo_pago, a.cliente_id, a.usuario_id,
           coalesce((
             select sum(ap.monto - case when vt.t > 0 then vt.c * (ap.monto / vt.t) else 0 end)
             from public.abono_aplicaciones ap
             cross join lateral (
               select sum(round((d.cantidad - d.cantidad_devuelta) * d.precio_final, 2)) t,
                      sum(public._costo_resumen(a.negocio_id, d.producto_id, d.cantidad - d.cantidad_devuelta)) c
               from public.venta_detalle d where d.venta_id = ap.venta_id) vt
             where ap.abono_id = a.id), 0) as ganancia,
           (select coalesce(jsonb_agg(jsonb_build_object('venta', vv.folio, 'monto', ap.monto,
                     'saldo_venta', vv.saldo_pendiente, 'total_venta', vv.total)), '[]'::jsonb)
            from public.abono_aplicaciones ap join public.ventas vv on vv.id = ap.venta_id
            where ap.abono_id = a.id) as aplicado
    from public.abonos a
    where a.negocio_id = v_neg and a.estado = 'REGISTRADO'
      and a.fecha >= p_desde and a.fecha < p_hasta
      and (p_sucursal is null or a.sucursal_id is null or a.sucursal_id = p_sucursal)
  ),
  lineas as (
    select d.producto_id, d.descripcion, x.tipo_pago,
           (d.cantidad - d.cantidad_devuelta) as cant, round((d.cantidad - d.cantidad_devuelta) * d.precio_final, 2) as total
    from v x join public.venta_detalle d on d.venta_id = x.id
  )
  select jsonb_build_object(
    'contado', jsonb_build_object(
        'total', coalesce((select sum(total) from v where tipo_pago <> 'CREDITO'), 0),
        'cantidad', (select count(*) from v where tipo_pago <> 'CREDITO'),
        'costo', coalesce((select sum(costo) from v where tipo_pago <> 'CREDITO'), 0),
        'cuotas_total', coalesce((select sum(total) from v where tipo_pago = 'CUOTAS'), 0),
        'recargos', coalesce((select sum(recargo) from v where tipo_pago = 'CUOTAS'), 0)),
    'credito', jsonb_build_object(
        'total', coalesce((select sum(total) from v where tipo_pago = 'CREDITO'), 0),
        'cantidad', (select count(*) from v where tipo_pago = 'CREDITO'),
        'costo', coalesce((select sum(costo) from v where tipo_pago = 'CREDITO'), 0)),
    'pagos', jsonb_build_object(
        'total', coalesce((select sum(monto) from pg), 0),
        'cantidad', (select count(*) from pg),
        'ganancia', coalesce((select sum(ganancia) from pg), 0)),
    -- Igual que el sistema anterior: lo que quedó por cobrar de las ventas a crédito
    -- DEL PERÍODO, restando los pagos recibidos EN EL PERÍODO.
    'saldo_pendiente', (
        select jsonb_build_object('total', coalesce(sum(s.saldo), 0), 'clientes', count(distinct s.cliente_id) filter (where s.saldo > 0))
        from (select x.cliente_id,
                     greatest(0, x.total - coalesce((select sum(ap.monto) from public.abono_aplicaciones ap
                                                     join pg on pg.id = ap.abono_id where ap.venta_id = x.id), 0)) as saldo
              from v x where x.tipo_pago = 'CREDITO') s),
    'saldo_actual', jsonb_build_object(
        'total', coalesce((select sum(saldo) from public.cuentas_credito where negocio_id = v_neg), 0),
        'clientes', (select count(*) from public.cuentas_credito where negocio_id = v_neg and saldo > 0)),
    'lineas', (select count(*) from lineas),
    'gastos', coalesce((select sum(monto) from public.gastos
                        where negocio_id = v_neg and estado = 'REGISTRADO'
                          and fecha >= (p_desde at time zone v_tz)::date
                          and fecha < (p_hasta at time zone v_tz)::date
                          and (p_sucursal is null or sucursal_id is null or sucursal_id = p_sucursal)), 0),
    'por_dia', coalesce((
        select jsonb_agg(jsonb_build_object('dia', dia, 'contado', contado, 'credito', credito, 'pagos', pagos) order by dia)
        from (
          select dia, sum(contado) contado, sum(credito) credito, sum(pagos) pagos from (
            select ((fecha at time zone v_tz) + make_interval(mins => p_desfase_min))::date as dia,
                   case when tipo_pago <> 'CREDITO' then total else 0 end contado,
                   case when tipo_pago = 'CREDITO' then total else 0 end credito, 0 pagos
            from v
            union all
            select ((fecha at time zone v_tz) + make_interval(mins => p_desfase_min))::date, 0, 0, monto from pg
          ) u group by dia
        ) z), '[]'::jsonb),
    'top_productos', coalesce((
        select jsonb_agg(t order by (t->>'total')::numeric desc) from (
          select jsonb_build_object('producto', max(descripcion), 'cantidad', sum(cant),
                   'total', sum(total),
                   'total_contado', sum(total) filter (where tipo_pago <> 'CREDITO'),
                   'total_credito', sum(total) filter (where tipo_pago = 'CREDITO')) t
          from lineas group by producto_id order by sum(total) desc limit 15) q), '[]'::jsonb),
    'ventas', coalesce((
        select jsonb_agg(jsonb_build_object('id', x.id, 'folio', x.folio, 'fecha', x.fecha, 'tipo_pago', x.tipo_pago,
                 'cliente', c.nombre, 'vendedor', u.nombre, 'items', x.items, 'total', x.total, 'costo', round(x.costo, 2),
                 'saldo_pendiente', x.saldo_pendiente, 'cuotas', x.cuotas) order by x.fecha desc)
        from (select * from v order by fecha desc limit 1000) x
        join public.clientes c on c.id = x.cliente_id
        left join public.usuarios u on u.id = x.usuario_id), '[]'::jsonb),
    'lista_pagos', coalesce((
        select jsonb_agg(jsonb_build_object('folio', p.folio, 'fecha', p.fecha, 'cliente', c.nombre, 'monto', p.monto,
                 'metodo_pago', p.metodo_pago, 'recibido_por', u.nombre, 'ganancia', round(p.ganancia, 2),
                 'aplicado', p.aplicado) order by p.fecha desc)
        from pg p join public.clientes c on c.id = p.cliente_id left join public.usuarios u on u.id = p.usuario_id), '[]'::jsonb)
  ) into v_res;
  return v_res;
end $$;

revoke execute on function public.resumen_periodo(timestamptz, timestamptz, uuid, int) from public, anon;
grant execute on function public.resumen_periodo(timestamptz, timestamptz, uuid, int) to authenticated;

notify pgrst, 'reload schema';
