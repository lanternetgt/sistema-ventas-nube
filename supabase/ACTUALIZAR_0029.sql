-- =====================================================================
--  ACTUALIZACIÓN 0029 — Precios libres en cotizaciones
--  Requiere haber ejecutado antes ACTUALIZAR_0028.sql.
--  Supabase → SQL Editor → pega todo → "Run". Se puede ejecutar más de una vez.
--   0029 · Al cotizar se puede cambiar el precio sin permiso ni autorización
--          (como el sistema anterior); las cuotas suman su recargo al precio.
-- =====================================================================

-- >>>>>>>>>>>>>>>>>>>> 0029_cotizacion_precios_libres.sql
-- =====================================================================
--  0029 · Precios libres en cotizaciones (como el sistema anterior)
--  Al crear o editar una cotización se puede cambiar el precio de cada
--  producto sin permiso especial ni autorización. Si es en cuotas, el
--  recargo del plan se suma al precio de cada producto (igual que antes).
--  guardar_cotizacion queda igual que en 0004, sin la revisión de permiso.
-- =====================================================================
create or replace function public.guardar_cotizacion(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg    uuid := public.exigir_permiso('cotizaciones.crear');
  v_id     uuid := nullif(p->>'id', '')::uuid;
  v_suc    uuid := (p->>'sucursal_id')::uuid;
  v_tipo   text := upper(coalesce(nullif(p->>'tipo_pago', ''), 'CONTADO'));
  v_cli    uuid;
  v_folio  text;
  v_plan   public.planes_cuotas;
  v_rec    numeric := 0;
  v_sub    numeric := 0;
  v_tot    numeric := 0;
  v_orden  int := 0;
  e        jsonb;
  pr       public.productos;
  v_cant   numeric;
  v_precio numeric;
  v_final  numeric;
begin
  if not public.puedo_sucursal(v_suc) then
    raise exception 'No tienes acceso a esa sucursal' using errcode = '42501';
  end if;
  if jsonb_typeof(p->'items') <> 'array' or jsonb_array_length(p->'items') = 0 then
    raise exception 'La cotización no tiene productos';
  end if;
  v_cli := public._resolver_cliente(v_neg, p);
  if v_tipo = 'CUOTAS' then
    select * into v_plan from public.planes_cuotas
    where id = (p->>'plan_cuotas_id')::uuid and negocio_id = v_neg and activo;
    if not found then raise exception 'Plan de cuotas no válido'; end if;
    v_rec := v_plan.recargo_pct;
  end if;

  if v_id is null then
    v_folio := public.siguiente_folio(v_neg, 'cotizacion', 'COT');
    insert into public.cotizaciones (negocio_id, sucursal_id, folio, cliente_id, validez_dias, tipo_pago,
                                     plan_cuotas_id, recargo_pct, notas, usuario_id)
    values (v_neg, v_suc, v_folio, v_cli, coalesce((p->>'validez_dias')::int, 15), v_tipo,
            v_plan.id, v_rec, p->>'notas', auth.uid())
    returning id into v_id;
  else
    update public.cotizaciones
       set cliente_id = v_cli, sucursal_id = v_suc, validez_dias = coalesce((p->>'validez_dias')::int, validez_dias),
           tipo_pago = v_tipo, plan_cuotas_id = v_plan.id, recargo_pct = v_rec, notas = p->>'notas'
     where id = v_id and negocio_id = v_neg and estado = 'PENDIENTE'
    returning folio into v_folio;
    if v_folio is null then raise exception 'Solo se pueden editar cotizaciones pendientes'; end if;
    delete from public.cotizacion_detalle where cotizacion_id = v_id;
  end if;

  for e in select * from jsonb_array_elements(p->'items') loop
    select * into pr from public.productos where id = (e->>'producto_id')::uuid and negocio_id = v_neg;
    if not found then raise exception 'Producto no encontrado'; end if;
    v_cant := (e->>'cantidad')::numeric;
    if v_cant is null or v_cant <= 0 then raise exception 'Cantidad no válida para "%"', pr.nombre; end if;
    v_precio := coalesce(nullif(e->>'precio', '')::numeric, pr.precio_venta);
    if v_precio < 0 then raise exception 'Precio no válido para "%"', pr.nombre; end if;
    v_final := round(v_precio * (1 + v_rec / 100), 2);
    v_orden := v_orden + 1;
    insert into public.cotizacion_detalle (cotizacion_id, negocio_id, producto_id, descripcion, cantidad,
                                           precio_unitario, precio_final, subtotal, orden)
    values (v_id, v_neg, pr.id, coalesce(nullif(e->>'descripcion', ''), pr.nombre), v_cant,
            v_precio, v_final, round(v_cant * v_final, 2), v_orden);
    v_sub := v_sub + round(v_cant * v_precio, 2);
    v_tot := v_tot + round(v_cant * v_final, 2);
  end loop;

  update public.cotizaciones set subtotal = v_sub, recargo = v_tot - v_sub, total = v_tot where id = v_id;
  return jsonb_build_object('id', v_id, 'folio', v_folio, 'total', v_tot);
end $$;

notify pgrst, 'reload schema';
