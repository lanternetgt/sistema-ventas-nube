-- =====================================================================
--  ACTUALIZACIÓN 0025 a 0027 — funciones del sistema anterior
--  Requiere haber ejecutado antes hasta ACTUALIZAR_0021_a_0024.sql.
--  Supabase → SQL Editor → pega todo → "Run". Si ya lo habías ejecutado,
--  puedes ejecutarlo otra vez sin problema (solo reemplaza las funciones).
--   0025 · Clientes: se editan desde la venta (nombre, NIT, teléfono,
--          dirección), mismo nombre o NIT = mismo cliente, NIT único,
--          cliente general protegido y pantalla de Clientes
--   0026 · Crédito al vender: la cuenta de crédito debe existir (no se crea
--          sola) y exceder el límite requiere autorización de un encargado
--          (permiso nuevo "credito.exceder_limite", ya asignado a Gerente)
--   0027 · Anular una sola línea de un ingreso
-- =====================================================================

-- >>>>>>>>>>>>>>>>>>>> 0025_clientes_edicion.sql
-- =====================================================================
--  0025 · Clientes: editar al vender (como el sistema anterior) y pantalla Clientes
--
--  Al registrar una venta o cotización (_resolver_cliente):
--   - Cliente elegido de la lista + datos cambiados en pantalla (nombre, NIT,
--     teléfono, dirección, correo) → se ACTUALIZA ese cliente (permiso
--     clientes.editar) y queda en la auditoría con los datos de antes y después.
--   - Nombre escrito sin elegir de la lista:
--       · NIT distinto de CF que ya existe → se usa ese cliente (y se actualiza)
--       · nombre EXACTAMENTE igual al de un único cliente → se usa ese (y se actualiza),
--         como hacía el sistema anterior
--       · si no, se crea un cliente nuevo
--   - El cliente general ("Venta en local" / consumidor final) nunca se modifica.
--  Protecciones en la tabla (también para la pantalla Clientes):
--   - El cliente general no se puede renombrar, cambiar de NIT ni desactivar.
--   - No se puede asignar a un cliente un NIT (distinto de CF) que ya tiene otro
--     cliente activo. Los duplicados que ya existían no bloquean otras ediciones.
-- =====================================================================

create or replace function public.tg_clientes_proteger()
returns trigger language plpgsql set search_path = public as $$
declare v_otro record;
begin
  if tg_op = 'UPDATE' and current_user in ('authenticated', 'anon') then
    new.es_consumidor_final := old.es_consumidor_final;
    new.negocio_id := old.negocio_id;
    new.codigo := old.codigo;
    if old.es_consumidor_final and (new.nombre is distinct from old.nombre or new.nit is distinct from old.nit or not new.activo) then
      raise exception 'El cliente general (%) no se puede renombrar, cambiar de NIT ni desactivar', old.nombre;
    end if;
  end if;
  -- NIT repetido (solo cuando el NIT es nuevo o cambia)
  if new.nit <> 'CF' and new.activo and (tg_op = 'INSERT' or new.nit is distinct from old.nit or (new.activo and not old.activo)) then
    select codigo, nombre into v_otro from public.clientes
     where negocio_id = new.negocio_id and nit = new.nit and activo and id <> new.id limit 1;
    if found then
      raise exception 'El NIT % ya pertenece al cliente % (%)', new.nit, v_otro.nombre, v_otro.codigo;
    end if;
  end if;
  return new;
end $$;

-- Va después de tg_clientes (que normaliza nombre y NIT): los triggers corren en orden alfabético
drop trigger if exists clientes_proteger on public.clientes;
create trigger clientes_proteger before insert or update on public.clientes
  for each row execute function public.tg_clientes_proteger();

-- Actualiza al cliente con los datos de la pantalla, si cambiaron (devuelve true si hubo cambios)
create or replace function public._actualizar_cliente_desde_venta(p_negocio uuid, p_cliente uuid, d jsonb)
returns boolean language plpgsql security definer set search_path = public as $$
declare
  c       public.clientes;
  v_nom   text;
  v_nit   text;
  v_tel   text;
  v_dir   text;
  v_mail  text;
begin
  if d is null or jsonb_typeof(d) <> 'object' then return false; end if;
  select * into c from public.clientes where id = p_cliente and negocio_id = p_negocio for update;
  if not found or c.es_consumidor_final then return false; end if;

  v_nom  := coalesce(nullif(trim(regexp_replace(d->>'nombre', '\s+', ' ', 'g')), ''), c.nombre);
  v_nit  := case when d ? 'nit' then upper(regexp_replace(coalesce(nullif(trim(d->>'nit'), ''), 'CF'), '[\s-]', '', 'g')) else c.nit end;
  v_tel  := case when d ? 'telefono' then nullif(trim(d->>'telefono'), '') else c.telefono end;
  v_dir  := case when d ? 'direccion' then nullif(trim(d->>'direccion'), '') else c.direccion end;
  v_mail := case when d ? 'email' then nullif(trim(d->>'email'), '') else c.email end;

  if v_nom = c.nombre and v_nit = c.nit and v_tel is not distinct from c.telefono
     and v_dir is not distinct from c.direccion and v_mail is not distinct from c.email then
    return false;
  end if;
  if not public.tengo_permiso('clientes.editar') then
    raise exception 'No tienes permiso para modificar los datos del cliente %', c.nombre using errcode = '42501';
  end if;

  update public.clientes set nombre = v_nom, nit = v_nit, telefono = v_tel, direccion = v_dir, email = v_mail
   where id = p_cliente;
  perform public.auditar(p_negocio, 'cliente_actualizado', 'clientes', p_cliente::text,
    jsonb_build_object('antes', jsonb_build_object('nombre', c.nombre, 'nit', c.nit, 'telefono', c.telefono, 'direccion', c.direccion, 'email', c.email),
                       'despues', jsonb_build_object('nombre', v_nom, 'nit', v_nit, 'telefono', v_tel, 'direccion', v_dir, 'email', v_mail),
                       'origen', 'venta'));
  return true;
end $$;
revoke all on function public._actualizar_cliente_desde_venta(uuid, uuid, jsonb) from public, anon, authenticated;

-- Resuelve el cliente de una venta/cotización (ver reglas arriba)
create or replace function public._resolver_cliente(p_negocio uuid, p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v      uuid := nullif(p->>'cliente_id', '')::uuid;
  v_nit  text;
  v_nom  text;
  n      int;
begin
  if v is not null then
    if not exists (select 1 from public.clientes where id = v and negocio_id = p_negocio) then
      raise exception 'Cliente no encontrado';
    end if;
    perform public._actualizar_cliente_desde_venta(p_negocio, v, p->'cliente');
    return v;
  end if;

  v_nom := trim(regexp_replace(coalesce(p->'cliente'->>'nombre', ''), '\s+', ' ', 'g'));
  if v_nom = '' then
    return public._consumidor_final(p_negocio);
  end if;
  v_nit := upper(regexp_replace(coalesce(nullif(trim(p->'cliente'->>'nit'), ''), 'CF'), '[\s-]', '', 'g'));

  -- 1) Mismo NIT (distinto de CF): ese cliente
  if v_nit <> 'CF' then
    select id into v from public.clientes where negocio_id = p_negocio and nit = v_nit and activo limit 1;
  end if;
  -- 2) Mismo nombre exacto (sin importar mayúsculas ni tildes) y único: ese cliente
  if v is null then
    select count(*), min(id::text)::uuid into n, v from public.clientes
     where negocio_id = p_negocio and activo and not es_consumidor_final
       and public.normalizar(nombre) = public.normalizar(v_nom);
    if n <> 1 then v := null; end if;
  end if;
  if v is not null then
    perform public._actualizar_cliente_desde_venta(p_negocio, v, p->'cliente');
    return v;
  end if;

  -- 3) Cliente nuevo
  insert into public.clientes (negocio_id, codigo, nombre, nit, telefono, direccion, email)
  values (p_negocio, '', v_nom, v_nit, nullif(trim(p->'cliente'->>'telefono'), ''),
          nullif(trim(p->'cliente'->>'direccion'), ''), nullif(trim(p->'cliente'->>'email'), ''))
  returning id into v;
  return v;
end $$;
revoke execute on function public._resolver_cliente(uuid, jsonb) from public, anon, authenticated;

-- Pantalla Clientes: lista con totales de compras y saldo de crédito
create or replace function public.lista_clientes(p_incluir_inactivos boolean default false)
returns table (id uuid, codigo text, nombre text, nit text, telefono text, email text, direccion text, notas text,
               activo boolean, es_consumidor_final boolean, compras bigint, total_comprado numeric,
               ultima_compra timestamptz, saldo numeric, created_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('clientes.ver');
begin
  return query
    select c.id, c.codigo, c.nombre, c.nit, c.telefono, c.email, c.direccion, c.notas, c.activo, c.es_consumidor_final,
           coalesce(v.n, 0), coalesce(v.total, 0), v.ultima, coalesce(cc.saldo, 0), c.created_at
      from public.clientes c
      left join lateral (select count(*) n, sum(x.total) total, max(x.fecha) ultima
                           from public.ventas x where x.cliente_id = c.id and x.estado <> 'ANULADA') v on true
      left join public.cuentas_credito cc on cc.cliente_id = c.id and cc.negocio_id = c.negocio_id
     where c.negocio_id = v_neg and (p_incluir_inactivos or c.activo)
     order by c.es_consumidor_final desc, c.nombre;
end $$;
revoke all on function public.lista_clientes(boolean) from public, anon;
grant execute on function public.lista_clientes(boolean) to authenticated;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0026_credito_al_vender.sql
-- =====================================================================
--  0026 · Crédito al vender (como el sistema anterior)
--  * La cuenta de crédito del cliente debe existir antes de vender al
--    crédito (se abre en Cuentas Crédito con su límite); ya no se crea sola.
--  * Exceder el límite ya no es un rechazo seco: requiere el permiso nuevo
--    credito.exceder_limite o la autorización de un encargado (usuario y
--    contraseña), igual que en la versión anterior. Queda en la auditoría.
--  registrar_venta queda igual que en 0024, con esos dos cambios.
-- =====================================================================
insert into public.permisos_catalogo (clave, modulo, descripcion, orden)
values ('credito.exceder_limite', 'Crédito', 'Vender al crédito por encima del límite', 75)
on conflict (clave) do nothing;

-- Los roles "Gerente" existentes reciben el permiso (los negocios nuevos lo tienen por defecto)
insert into public.rol_permisos (rol_id, negocio_id, permiso)
select r.id, r.negocio_id, 'credito.exceder_limite'
from public.roles r
where r.nombre = 'Gerente' and not r.es_admin
on conflict do nothing;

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
  v_excede_por uuid;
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
      -- Como el sistema anterior: para vender al crédito la cuenta ya debe existir
      -- (se abre en Cuentas Crédito con su límite). No se crea automáticamente.
      raise exception 'El cliente % no tiene cuenta de crédito. Ábrela primero en Cuentas Crédito con su límite.',
        (select nombre from public.clientes where id = v_cli);
    end if;
    if v_cuenta.estado <> 'ACTIVA' then
      raise exception 'La cuenta de crédito del cliente está %', lower(v_cuenta.estado);
    end if;
    if v_cuenta.limite is not null and v_cuenta.saldo + v_total > v_cuenta.limite then
      -- Exceder el límite: con permiso propio, con la autorización que ya dio un encargado
      -- en esta misma venta (p. ej. por un cambio de precio) o con una nueva autorización.
      if public.tengo_permiso('credito.exceder_limite') then
        v_excede_por := auth.uid();
      elsif v_autorizado_por is not null and v_autorizado_por <> auth.uid() then
        v_excede_por := v_autorizado_por;   -- el pase de esta venta ya lo dio un encargado
      elsif v_autoriz is not null then
        v_excede_por := public._permiso_o_autorizacion('credito.exceder_limite', v_autoriz, 'venta_precio');
      else
        raise exception 'La venta excede el límite de crédito (límite %, saldo %, disponible %, venta %) (credito.exceder_limite)',
          v_cuenta.limite, v_cuenta.saldo, greatest(v_cuenta.limite - v_cuenta.saldo, 0), v_total
          using errcode = '42501', hint = 'requiere_autorizacion';
      end if;
      update public.ventas set autorizado_por = coalesce(autorizado_por, case when v_excede_por <> auth.uid() then v_excede_por end)
      where id = v_id;
      perform public.auditar(v_neg, 'credito_limite_excedido', 'ventas', v_id::text,
        jsonb_build_object('folio', v_folio, 'limite', v_cuenta.limite, 'saldo', v_cuenta.saldo,
                           'venta', v_total, 'autorizado_por', v_excede_por));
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

-- >>>>>>>>>>>>>>>>>>>> 0027_anular_linea_ingreso.sql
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

