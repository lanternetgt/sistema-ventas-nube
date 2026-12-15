-- =====================================================================
--  LIMPIAR LOS DATOS DE PRUEBA DE UN NEGOCIO
--
--  BORRA: productos, clientes, proveedores, categorías de productos,
--         ingresos, ventas, cotizaciones, devoluciones, cuentas de crédito,
--         pagos, envíos, gastos, inventario (stock y kardex), historial de
--         precios, autorizaciones, auditoría y los contadores de folios.
--
--  CONSERVA: el negocio y su configuración (logo, fondo, recibos, módulos),
--            sucursales, usuarios, roles y permisos, planes de cuotas y
--            categorías de gastos.
--
--  Cómo usarlo:
--   1. Supabase → SQL Editor → New query → pega todo este archivo.
--   2. Si tienes UN solo negocio no cambies nada. Si tienes varios, escribe
--      su código (el de ?n=...) en lugar de AUTO en la línea marcada abajo.
--   3. "Run". Al final muestra cuántos registros quedaron (todo en 0).
--
--  ⚠ No se puede deshacer. Si quieres, primero descarga un respaldo desde
--    Configuración → Respaldo.
--  Las fotos de entregas que se hayan subido quedan en Storage → entregas →
--  carpeta del negocio; bórralas desde ese panel si ya no las necesitas.
-- =====================================================================
begin;

do $$
declare
  v_codigo text := 'la-tiendita';     -- código del negocio (el de ?n=...)
  v_neg    uuid;
  v_nombre text;
  v_lista  text;
begin
  if upper(v_codigo) = 'AUTO' then
    if (select count(*) from public.negocios) <> 1 then
      select string_agg(codigo || ' (' || nombre || ')', ', ') into v_lista from public.negocios;
      raise exception 'Hay varios negocios: %. Escribe el código en la línea v_codigo.', v_lista;
    end if;
    select id, nombre into v_neg, v_nombre from public.negocios;
  else
    select id, nombre into v_neg, v_nombre from public.negocios where codigo = lower(trim(v_codigo));
    if v_neg is null then raise exception 'No existe el negocio con código %', v_codigo; end if;
  end if;

  delete from public.envio_detalle      where negocio_id = v_neg;
  delete from public.envios             where negocio_id = v_neg;
  delete from public.abono_aplicaciones where negocio_id = v_neg;
  delete from public.abonos             where negocio_id = v_neg;
  delete from public.devoluciones       where negocio_id = v_neg;
  delete from public.cotizacion_detalle where negocio_id = v_neg;
  delete from public.cotizaciones       where negocio_id = v_neg;
  delete from public.venta_detalle      where negocio_id = v_neg;
  delete from public.ventas             where negocio_id = v_neg;
  delete from public.cuentas_credito    where negocio_id = v_neg;
  delete from public.compra_detalle     where negocio_id = v_neg;
  delete from public.compras            where negocio_id = v_neg;
  delete from public.traslado_detalle   where negocio_id = v_neg;
  delete from public.traslados          where negocio_id = v_neg;
  delete from public.movimientos        where negocio_id = v_neg;
  delete from public.stock              where negocio_id = v_neg;
  delete from public.historial_precios  where negocio_id = v_neg;
  delete from public.autorizaciones     where negocio_id = v_neg;
  delete from public.gastos             where negocio_id = v_neg;
  delete from public.productos          where negocio_id = v_neg;
  delete from public.categorias         where negocio_id = v_neg;
  delete from public.clientes           where negocio_id = v_neg;
  delete from public.proveedores        where negocio_id = v_neg;
  delete from public.auditoria          where negocio_id = v_neg;
  delete from public.secuencias         where negocio_id = v_neg;

  raise notice 'Negocio "%" limpio. Se conservaron usuarios, sucursales, roles y configuración.', v_nombre;
end $$;

commit;

-- Tabla auxiliar de una migración anterior a medias (si existe)
drop table if exists public._migracion;

-- Comprobación: todo debe estar en 0 (excepto usuarios y sucursales)
select n.codigo, n.nombre,
  (select count(*) from public.productos p where p.negocio_id = n.id)       as productos,
  (select count(*) from public.clientes c where c.negocio_id = n.id)        as clientes,
  (select count(*) from public.ventas v where v.negocio_id = n.id)          as ventas,
  (select count(*) from public.compras c where c.negocio_id = n.id)         as ingresos,
  (select count(*) from public.cuentas_credito c where c.negocio_id = n.id) as cuentas_credito,
  (select count(*) from public.abonos a where a.negocio_id = n.id)          as pagos,
  (select count(*) from public.gastos g where g.negocio_id = n.id)          as gastos,
  (select count(*) from public.usuarios u where u.negocio_id = n.id)        as usuarios_conservados,
  (select count(*) from public.sucursales s where s.negocio_id = n.id)      as sucursales_conservadas
from public.negocios n order by n.codigo;
