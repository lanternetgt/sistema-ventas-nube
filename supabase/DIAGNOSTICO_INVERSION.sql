-- =====================================================================
--  DIAGNÓSTICO — ¿Por qué la inversión del Inventario no cuadra con la
--  versión antigua?
--  Supabase → SQL Editor → cambia el código del negocio en la línea
--  marcada con  <<<  → "Run". Solo LEE datos: no cambia nada.
--
--  Cómo calcula cada versión:
--   · Antigua: junta TODOS los ingresos de todas las fechas, les resta
--     TODO lo vendido empezando por el lote más viejo (PEPS) y valora
--     lo que sobra a su precio de compra. No conoce sucursales, ajustes
--     de inventario, traslados ni existencias iniciales.
--   · Nueva: parte de la existencia REAL de cada sucursal (la que
--     muestra la pantalla), la asigna a los lotes más recientes de esa
--     sucursal y valora lo que no tenga lote al costo promedio. El total
--     de la pantalla suma solo la sucursal elegida y solo productos activos.
--
--  Resultado: primero un resumen (filas "1 ·"), luego cada producto con
--  diferencia y su causa probable (filas "2 ·").
-- =====================================================================
with neg as (
  select id as n from public.negocios where codigo = 'la-tiendita'   -- <<< código de tu negocio
),
-- ----- versión antigua: todos los lotes menos todo lo vendido
lotes_glob as (
  select d.producto_id, d.cantidad, d.costo_unitario,
         sum(d.cantidad) over (partition by d.producto_id order by c.fecha, d.linea rows unbounded preceding) as acum
  from public.compra_detalle d join public.compras c on c.id = d.compra_id, neg
  where c.negocio_id = neg.n and c.estado = 'REGISTRADA'
),
vendido as (
  select vd.producto_id, sum(vd.cantidad - coalesce(vd.cantidad_devuelta, 0)) as v
  from public.venta_detalle vd join public.ventas v on v.id = vd.venta_id, neg
  where v.negocio_id = neg.n and v.estado = 'COMPLETADA'
  group by 1
),
comprado as (select producto_id, sum(cantidad) as c from lotes_glob group by 1),
vieja as (
  select l.producto_id, round(sum(greatest(0, least(l.cantidad, l.acum - coalesce(vd.v, 0))) * l.costo_unitario), 2) as inv
  from lotes_glob l left join vendido vd using (producto_id) group by 1
),
-- ----- versión nueva: igual que la pantalla (costos_inventario), por sucursal
st as (
  select s.sucursal_id, s.producto_id, greatest(s.cantidad, 0) as cant
  from public.stock s, neg where s.negocio_id = neg.n
),
ing as (
  select c.sucursal_id, d.producto_id, d.cantidad, d.costo_unitario,
         sum(d.cantidad) over (partition by c.sucursal_id, d.producto_id order by c.fecha desc, d.linea desc rows unbounded preceding) as acum
  from public.compra_detalle d join public.compras c on c.id = d.compra_id, neg
  where c.negocio_id = neg.n and c.estado = 'REGISTRADA'
),
por_lote as (
  select i.sucursal_id, i.producto_id,
         sum(greatest(0, least(i.cantidad, st.cant - (i.acum - i.cantidad))) * i.costo_unitario) as inv,
         sum(i.cantidad) as comprado
  from ing i join st on st.sucursal_id = i.sucursal_id and st.producto_id = i.producto_id
  group by 1, 2
),
nueva_suc as (
  select st.sucursal_id, st.producto_id,
         round(coalesce(l.inv, 0) + greatest(0, st.cant - coalesce(l.comprado, 0)) * p.costo_promedio, 2) as inv,
         round(greatest(0, st.cant - coalesce(l.comprado, 0)) * p.costo_promedio, 2) as sin_lote
  from st join public.productos p on p.id = st.producto_id
  left join por_lote l on l.sucursal_id = st.sucursal_id and l.producto_id = st.producto_id
),
nueva as (select producto_id, sum(inv) as inv, sum(sin_lote) as sin_lote from nueva_suc group by 1),
stock_real as (select producto_id, sum(cantidad) as cant from public.stock, neg where negocio_id = neg.n group by 1),
movs as (
  select m.producto_id,
         sum(m.cantidad) filter (where m.tipo = 'AJUSTE') as ajustes,
         sum(m.cantidad) filter (where m.tipo = 'INICIAL') as inicial,
         sum(m.cantidad) filter (where m.tipo = 'DEVOLUCION') as devol,
         count(*) filter (where m.tipo in ('TRASLADO_SALIDA', 'TRASLADO_ENTRADA')) as traslados
  from public.movimientos m, neg where m.negocio_id = neg.n group by 1
),
detalle as (
  select p.codigo, p.nombre, p.activo,
         coalesce(sr.cant, 0) as stock_real,
         coalesce(co.c, 0) - coalesce(vd.v, 0) as stock_antiguo,
         coalesce(vj.inv, 0) as inv_antigua, coalesce(nv.inv, 0) as inv_nueva,
         concat_ws('; ',
           case when not p.activo then 'Producto inactivo: la pantalla nueva no lo suma en el total' end,
           case when coalesce(mv.ajustes, 0) <> 0 then 'Ajustes de inventario: ' || mv.ajustes || ' u. (la antigua no los conoce)' end,
           case when coalesce(mv.inicial, 0) <> 0 then 'Existencia inicial: ' || mv.inicial || ' u. sin ingreso' end,
           case when coalesce(mv.devol, 0) <> 0 then 'Devoluciones: ' || mv.devol || ' u.' end,
           case when coalesce(mv.traslados, 0) > 0 then 'Traslados entre sucursales: en la sucursal destino se valoran al costo promedio' end,
           case when coalesce(nv.sin_lote, 0) > 0 then 'Existencia sin lote valorada al costo promedio: ' || nv.sin_lote end,
           case when coalesce(vd.v, 0) > coalesce(co.c, 0) then 'Se vendió más de lo que ingresó (' || coalesce(vd.v, 0) || ' vs ' || coalesce(co.c, 0) || ')' end
         ) as causa
  from public.productos p cross join neg
  left join vieja vj on vj.producto_id = p.id
  left join nueva nv on nv.producto_id = p.id
  left join stock_real sr on sr.producto_id = p.id
  left join comprado co on co.producto_id = p.id
  left join vendido vd on vd.producto_id = p.id
  left join movs mv on mv.producto_id = p.id
  where p.negocio_id = neg.n
)
select * from (
  select 1 as orden, '1 · Inversión como la calcula la versión antigua (todo el negocio)' as concepto,
         null::text as codigo, null::numeric as stock_real, null::numeric as stock_antiguo,
         round(sum(inv_antigua), 2) as inv_antigua, null::numeric as inv_nueva, null::numeric as diferencia, null::text as causa
  from detalle
  union all
  select 2, '1 · Inversión nueva, todas las sucursales, todos los productos', null, null, null, null, round(sum(inv_nueva), 2), null, null from detalle
  union all
  select 3, '1 · Inversión nueva, todas las sucursales, solo activos', null, null, null, null, round(sum(inv_nueva) filter (where activo), 2), null, null from detalle
  union all
  select 4, '1 · Inversión nueva en la sucursal ' || s.nombre || ' (solo activos; es lo que muestra la pantalla)', null, null, null, null,
         round(coalesce(sum(n.inv) filter (where p.activo), 0), 2), null, null
  from public.sucursales s cross join neg
  left join nueva_suc n on n.sucursal_id = s.id
  left join public.productos p on p.id = n.producto_id
  where s.negocio_id = neg.n group by s.nombre
  union all
  select 5, '2 · ' || nombre, codigo, stock_real, stock_antiguo, inv_antigua, inv_nueva, inv_nueva - inv_antigua,
         coalesce(nullif(causa, ''),
                  case when stock_real <> stock_antiguo then 'La existencia real no es compras − ventas (revisa el kardex del producto)'
                       else 'Revisar lotes del producto' end)
  from detalle
  where abs(inv_nueva - inv_antigua) >= 0.01 or (not activo and inv_nueva <> 0)
) r
order by orden, abs(coalesce(diferencia, 0)) desc;
