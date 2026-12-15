-- =====================================================================
--  0024 · Ventas sin conexión
--  Si se cae el internet, el navegador guarda las ventas de contado y las
--  envía al volver la conexión. Para que una venta NUNCA se registre dos veces
--  (por ejemplo, si la conexión se corta justo después de enviarla), cada venta
--  lleva un identificador único generado en el navegador (id_local): si llega
--  de nuevo, se devuelve la venta ya registrada.
--  hecha_sin_conexion guarda la hora real en que se hizo la venta sin internet;
--  la fecha de la venta (para reportes y cortes) es la del momento en que llegó.
--  registrar_venta queda igual que en 0004, con esos dos agregados.
-- =====================================================================
alter table public.ventas add column if not exists id_local uuid;
alter table public.ventas add column if not exists hecha_sin_conexion timestamptz;
create unique index if not exists ventas_id_local on public.ventas (negocio_id, id_local) where id_local is not null;

create or replace function public.registrar_venta(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg       uuid := public.exigir_permiso('ventas.crear');
  v_neg_row   public.negocios;
  v_suc       uuid := (p->>'sucursal_id')::uuid;
  v_tipo      text := upper(coalesce(nullif(p->>'tipo_pago', ''), 'CONTADO'));
  v_cli       uuid;
  v_cli_cf    boolean;
  v_id        uuid;
  v_folio     text;
  v_plan      public.planes_cuotas;
  v_recargo   numeric := 0;
  v_subtotal  numeric := 0;
  v_total     numeric := 0;
  v_cuenta    public.cuentas_credito;
  v_autoriz   uuid := nullif(p->>'autorizacion_id', '')::uuid;
  v_autorizado_por uuid;
  v_de_cotizacion boolean := coalesce(current_setting('app.precios_cotizacion', true), '') = 'on';
  e           jsonb;
  pr          public.productos;
  v_cant      numeric;
  v_precio    numeric;
  v_final     numeric;
  v_necesita_cambio boolean := false;
  v_necesita_bajo   boolean := false;
  v_id_local  uuid := nullif(p->>'id_local', '')::uuid;
  v_offline   timestamptz := nullif(p->>'hecha_sin_conexion', '')::timestamptz;
begin
  -- Venta hecha sin conexión que ya se había registrado (reintento): devolver la misma, no duplicar
  if v_id_local is not null then
    select jsonb_build_object('id', v.id, 'folio', v.folio, 'total', v.total, 'subtotal', v.subtotal,
                              'recargo', v.recargo, 'repetida', true)
      into e from public.ventas v where v.negocio_id = v_neg and v.id_local = v_id_local;
    if e is not null then return e; end if;
  end if;

  select * into v_neg_row from public.negocios where id = v_neg;
  if not public.puedo_sucursal(v_suc) then
    raise exception 'No tienes acceso a esa sucursal' using errcode = '42501';
  end if;
  if jsonb_typeof(p->'items') <> 'array' or jsonb_array_length(p->'items') = 0 then
    raise exception 'La venta no tiene productos';
  end if;
  if v_tipo not in ('CONTADO', 'CREDITO', 'CUOTAS') then
    raise exception 'Tipo de pago no válido';
  end if;

  v_cli := public._resolver_cliente(v_neg, p);
  select es_consumidor_final into v_cli_cf from public.clientes where id = v_cli;

  -- Cuotas: recargo porcentual según el plan
  if v_tipo = 'CUOTAS' then
    if not coalesce((v_neg_row.modulos->>'cuotas')::boolean, false) then
      raise exception 'El pago en cuotas no está habilitado';
    end if;
    select * into v_plan from public.planes_cuotas
    where id = (p->>'plan_cuotas_id')::uuid and negocio_id = v_neg and activo;
    if not found then raise exception 'Plan de cuotas no válido'; end if;
    v_recargo := v_plan.recargo_pct;
  end if;

  -- Revisión previa de precios: ¿hace falta permiso o autorización?
  for e in select * from jsonb_array_elements(p->'items') loop
    select * into pr from public.productos where id = (e->>'producto_id')::uuid and negocio_id = v_neg;
    if not found then raise exception 'Producto no encontrado'; end if;
    v_precio := coalesce(nullif(e->>'precio', '')::numeric, pr.precio_venta);
    if v_precio < 0 then raise exception 'Precio no válido para "%"', pr.nombre; end if;
    if not v_de_cotizacion then
      if v_precio <> pr.precio_venta then v_necesita_cambio := true; end if;
      if v_precio = 0 or (pr.precio_minimo is not null and v_precio < pr.precio_minimo) then
        v_necesita_bajo := true;
      end if;
    end if;
  end loop;
  if v_necesita_bajo then
    v_autorizado_por := public._permiso_o_autorizacion('ventas.precio_bajo_minimo', v_autoriz, 'venta_precio');
  elsif v_necesita_cambio then
    v_autorizado_por := public._permiso_o_autorizacion('ventas.modificar_precio', v_autoriz, 'venta_precio');
  end if;

  v_folio := public.siguiente_folio(v_neg, 'venta', 'V');
  insert into public.ventas (negocio_id, sucursal_id, folio, cliente_id, fecha, tipo_pago, metodo_pago,
                             plan_cuotas_id, cuotas, recargo_pct, notas, usuario_id, autorizado_por,
                             id_local, hecha_sin_conexion)
  values (v_neg, v_suc, v_folio, v_cli, now(), v_tipo, nullif(p->>'metodo_pago', ''),
          v_plan.id, v_plan.cuotas, v_recargo, p->>'notas', auth.uid(),
          case when v_autorizado_por <> auth.uid() then v_autorizado_por end,
          v_id_local, v_offline)
  returning id into v_id;

  for e in select * from jsonb_array_elements(p->'items') loop
    select * into pr from public.productos where id = (e->>'producto_id')::uuid;
    v_cant := (e->>'cantidad')::numeric;
    if v_cant is null or v_cant <= 0 then
      raise exception 'Cantidad no válida para "%"', pr.nombre;
    end if;
    if not pr.activo then raise exception 'El producto "%" está inactivo', pr.nombre; end if;
    v_precio := coalesce(nullif(e->>'precio', '')::numeric, pr.precio_venta);
    v_final  := round(v_precio * (1 + v_recargo / 100), 2);

    insert into public.venta_detalle (venta_id, negocio_id, producto_id, descripcion, cantidad,
                                      precio_lista, precio_unitario, precio_final, subtotal, costo_unitario)
    values (v_id, v_neg, pr.id, pr.nombre, v_cant, pr.precio_venta, v_precio, v_final,
            round(v_cant * v_final, 2), pr.costo_promedio);

    perform public._mover_stock(v_neg, v_suc, pr.id, -v_cant, 'VENTA', 'venta', v_id, v_folio,
                                pr.costo_promedio);
    v_subtotal := v_subtotal + round(v_cant * v_precio, 2);
    v_total    := v_total + round(v_cant * v_final, 2);
  end loop;

  -- Crédito: cuenta del cliente, límite y vencimiento
  if v_tipo = 'CREDITO' then
    if not coalesce((v_neg_row.modulos->>'credito')::boolean, false) then
      raise exception 'Las ventas al crédito no están habilitadas';
    end if;
    perform public.exigir_permiso('credito.vender');
    if v_cli_cf then
      raise exception 'Para vender al crédito selecciona un cliente (no Consumidor final)';
    end if;
    select * into v_cuenta from public.cuentas_credito
    where negocio_id = v_neg and cliente_id = v_cli for update;
    if not found then
      if not public.tengo_permiso('credito.gestionar') then
        raise exception 'El cliente no tiene cuenta de crédito. Pide a un encargado que la abra.';
      end if;
      insert into public.cuentas_credito (negocio_id, cliente_id, limite, dias_credito)
      values (v_neg, v_cli, nullif(v_neg_row.credito_limite_default, 0), v_neg_row.credito_dias_default)
      returning * into v_cuenta;
    end if;
    if v_cuenta.estado <> 'ACTIVA' then
      raise exception 'La cuenta de crédito del cliente está %', lower(v_cuenta.estado);
    end if;
    if v_cuenta.limite is not null and v_cuenta.saldo + v_total > v_cuenta.limite then
      raise exception 'La venta excede el límite de crédito. Límite: %, saldo actual: %, venta: %',
        v_cuenta.limite, v_cuenta.saldo, v_total;
    end if;
    update public.cuentas_credito set saldo = saldo + v_total where id = v_cuenta.id;
    update public.ventas set cuenta_credito_id = v_cuenta.id, saldo_pendiente = v_total,
                             fecha_vencimiento = current_date + v_cuenta.dias_credito
    where id = v_id;
  end if;

  update public.ventas set subtotal = v_subtotal, recargo = v_total - v_subtotal, total = v_total
  where id = v_id;

  return jsonb_build_object('id', v_id, 'folio', v_folio, 'total', v_total,
                            'subtotal', v_subtotal, 'recargo', v_total - v_subtotal);
end $$;

notify pgrst, 'reload schema';
