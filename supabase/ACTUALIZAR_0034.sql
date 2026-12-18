-- =====================================================================
--  ACTUALIZACIÓN 0034 — Detalle de venta del Resumen
--  Requiere haber ejecutado antes ACTUALIZAR_0033.sql.
--  Supabase → SQL Editor → pega todo → "Run". Se puede ejecutar más de una vez.
--   0034 · En el Resumen, la inversión de cada producto del detalle se
--          calcula igual que la de la venta, así las líneas suman lo mismo.
-- =====================================================================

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
