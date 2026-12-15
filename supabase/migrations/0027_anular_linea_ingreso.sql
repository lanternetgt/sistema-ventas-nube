-- =====================================================================
--  0027 · Anular una sola línea de un ingreso (como el sistema anterior)
--  Retira del inventario solo ese producto (queda en el kardex como
--  ANULA_COMPRA), revierte su efecto en el costo promedio, quita la línea
--  y recalcula el total del ingreso. Si ya se vendió esa mercadería y no
--  hay stock suficiente, no se permite. Si era la última línea, el ingreso
--  completo queda ANULADO. Todo queda en la auditoría con los datos de la línea.
-- =====================================================================
create or replace function public.anular_linea_compra(p_detalle uuid, p_motivo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_permiso('compras.anular');
  d     public.compra_detalle;
  c     public.compras;
  v_nombre text;
  v_stock_total numeric;
  v_quedan int;
  v_total numeric;
begin
  if coalesce(trim(p_motivo), '') = '' then raise exception 'Indica el motivo de la anulación'; end if;
  select * into d from public.compra_detalle where id = p_detalle and negocio_id = v_neg;
  if not found then raise exception 'Línea de ingreso no encontrada'; end if;
  select * into c from public.compras where id = d.compra_id for update;
  if c.estado = 'ANULADA' then raise exception 'El ingreso % ya está anulado', c.folio; end if;
  select nombre into v_nombre from public.productos where id = d.producto_id;

  select count(*) into v_quedan from public.compra_detalle where compra_id = c.id and id <> d.id;
  if v_quedan = 0 then
    -- Última línea: se anula el ingreso completo
    return public.anular_compra(c.id, p_motivo) || jsonb_build_object('ingreso_anulado', true);
  end if;

  perform public._mover_stock(v_neg, c.sucursal_id, d.producto_id, -d.cantidad, 'ANULA_COMPRA',
                              'compra', c.id, c.folio, d.costo_unitario, p_motivo);
  select coalesce(sum(cantidad), 0) into v_stock_total from public.stock where producto_id = d.producto_id;
  if v_stock_total > 0 then
    update public.productos
       set costo_promedio = greatest(0, round(((v_stock_total + d.cantidad) * costo_promedio
                                               - d.cantidad * d.costo_unitario) / v_stock_total, 4))
     where id = d.producto_id
       and ((v_stock_total + d.cantidad) * costo_promedio - d.cantidad * d.costo_unitario) > 0;
  end if;

  delete from public.compra_detalle where id = d.id;
  select coalesce(sum(subtotal), 0) into v_total from public.compra_detalle where compra_id = c.id;
  update public.compras set total = v_total where id = c.id;

  perform public.auditar(v_neg, 'anular_linea_compra', 'compras', c.id::text,
    jsonb_build_object('folio', c.folio, 'motivo', p_motivo, 'producto', v_nombre, 'producto_id', d.producto_id,
                       'cantidad', d.cantidad, 'costo_unitario', d.costo_unitario, 'subtotal', d.subtotal,
                       'total_anterior', c.total, 'total_nuevo', v_total));
  return jsonb_build_object('folio', c.folio, 'total', v_total, 'producto', v_nombre, 'ingreso_anulado', false);
end $$;
revoke execute on function public.anular_linea_compra(uuid, text) from public, anon;
grant execute on function public.anular_linea_compra(uuid, text) to authenticated;

notify pgrst, 'reload schema';
