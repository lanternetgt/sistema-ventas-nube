-- =====================================================================
-- 0004_operaciones.sql — Autorizaciones, ingresos (compras), ventas,
-- crédito, cotizaciones, anulaciones y devoluciones.
--
-- Nada se borra: se ANULA. Anular crea el movimiento contrario en el
-- kardex, conserva el folio y registra quién, cuándo y por qué.
-- =====================================================================

-- ---------------------------------------------------------------------
-- Autorización de gerente (reemplaza la "contraseña de gerente" que hoy
-- solo se revisa en el navegador). Un usuario con permiso 'autorizar'
-- escribe su usuario y contraseña; se emite un pase de un solo uso
-- válido 5 minutos para una acción concreta.
-- ---------------------------------------------------------------------
create table public.autorizaciones (
  id             uuid primary key default gen_random_uuid(),
  negocio_id     uuid not null references public.negocios(id) on delete cascade,
  solicitado_por uuid,
  autorizado_por uuid,
  accion         text not null,
  exito          boolean not null,
  usado          boolean not null default false,
  expira         timestamptz not null default now() + interval '5 minutes',
  created_at     timestamptz not null default now()
);
create index on public.autorizaciones (solicitado_por, created_at desc);

create or replace function public.solicitar_autorizacion(
  p_usuario text, p_password text, p_accion text)
returns uuid language plpgsql security definer set search_path = public, extensions as $$
declare
  v_neg   uuid := public.mi_negocio();
  v_auto  record;
  v_ok    boolean := false;
  v_fallos int;
  v_id    uuid;
begin
  if v_neg is null then
    raise exception 'Sesión no válida' using errcode = '42501';
  end if;
  -- Freno contra adivinar contraseñas: máximo 5 intentos fallidos en 10 minutos
  select count(*) into v_fallos from public.autorizaciones
  where solicitado_por = auth.uid() and not exito and created_at > now() - interval '10 minutes';
  if v_fallos >= 5 then
    raise exception 'Demasiados intentos. Espera unos minutos.';
  end if;

  select u.id, u.negocio_id, au.encrypted_password,
         (r.es_admin or exists (select 1 from public.rol_permisos rp
                                where rp.rol_id = r.id and rp.permiso = 'autorizar')) as puede
  into v_auto
  from public.usuarios u
  join public.roles r on r.id = u.rol_id
  join auth.users au on au.id = u.id
  where u.negocio_id = v_neg and u.usuario = lower(trim(p_usuario)) and u.activo;

  if found and v_auto.puede and v_auto.encrypted_password is not null then
    v_ok := (crypt(p_password, v_auto.encrypted_password) = v_auto.encrypted_password);
  end if;

  insert into public.autorizaciones (negocio_id, solicitado_por, autorizado_por, accion, exito)
  values (v_neg, auth.uid(), case when v_ok then v_auto.id end, p_accion, v_ok)
  returning id into v_id;

  if not v_ok then
    -- Se registra el intento fallido y se devuelve null (sin revelar si el usuario existe)
    return null;
  end if;
  return v_id;
end $$;

-- Uso interno: ¿tiene el permiso o trae una autorización válida para esa acción?
-- Devuelve el id de quien autorizó (o del propio usuario si tiene el permiso).
create or replace function public._permiso_o_autorizacion(
  p_permiso text, p_autorizacion uuid, p_accion text)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_por uuid;
begin
  if public.tengo_permiso(p_permiso) then
    return auth.uid();
  end if;
  if p_autorizacion is not null then
    update public.autorizaciones
       set usado = true
     where id = p_autorizacion and solicitado_por = auth.uid() and exito and not usado
       and expira > now() and accion = p_accion
    returning autorizado_por into v_por;
    if v_por is not null then
      return v_por;
    end if;
  end if;
  raise exception 'Esta acción requiere autorización (%)', p_permiso
    using errcode = '42501', hint = 'requiere_autorizacion';
end $$;

-- ---------------------------------------------------------------------
-- INGRESOS DE MERCADERÍA (compras)
-- ---------------------------------------------------------------------
create table public.compras (
  id               uuid primary key default gen_random_uuid(),
  negocio_id       uuid not null references public.negocios(id) on delete cascade,
  sucursal_id      uuid not null references public.sucursales(id),
  folio            text not null,
  proveedor_id     uuid references public.proveedores(id),
  numero_documento text,                        -- factura del proveedor
  fecha            timestamptz not null default now(),
  total            numeric(14,2) not null default 0,
  estado           text not null default 'REGISTRADA' check (estado in ('REGISTRADA','ANULADA')),
  notas            text,
  usuario_id       uuid references public.usuarios(id),
  anulada_por      uuid,
  anulada_en       timestamptz,
  motivo_anulacion text,
  created_at       timestamptz not null default now(),
  unique (negocio_id, folio)
);
create index on public.compras (negocio_id, fecha desc);

create table public.compra_detalle (
  id             uuid primary key default gen_random_uuid(),
  compra_id      uuid not null references public.compras(id) on delete cascade,
  negocio_id     uuid not null references public.negocios(id) on delete cascade,
  producto_id    uuid not null references public.productos(id),
  cantidad       numeric(14,3) not null check (cantidad > 0),
  costo_unitario numeric(12,4) not null check (costo_unitario >= 0),
  subtotal       numeric(14,2) not null,
  precio_venta_anterior numeric(12,2),
  precio_venta_nuevo    numeric(12,2)       -- si en este ingreso se cambió el precio
);
create index on public.compra_detalle (compra_id);
create index on public.compra_detalle (producto_id);

-- p: {"sucursal_id", "proveedor_id" | "proveedor_nombre", "numero_documento", "fecha", "notas",
--     "items": [{"producto_id" | "producto": {"nombre","marca","codigo_barras"},
--                "cantidad", "costo", "precio_venta" (opcional: nuevo precio público)}]}
create or replace function public.registrar_compra(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg     uuid := public.exigir_permiso('compras.crear');
  v_suc     uuid := (p->>'sucursal_id')::uuid;
  v_prov    uuid := nullif(p->>'proveedor_id', '')::uuid;
  v_id      uuid;
  v_folio   text;
  v_total   numeric := 0;
  v_puede_precio boolean := public.tengo_permiso('productos.precios');
  e         jsonb;
  v_prod    uuid;
  v_cant    numeric;
  v_costo   numeric;
  v_pv      numeric;
  pr        record;
  v_stock_total numeric;
begin
  if not public.puedo_sucursal(v_suc) then
    raise exception 'No tienes acceso a esa sucursal' using errcode = '42501';
  end if;
  if jsonb_typeof(p->'items') <> 'array' or jsonb_array_length(p->'items') = 0 then
    raise exception 'El ingreso no tiene productos';
  end if;

  -- Proveedor: existente o nuevo por nombre
  if v_prov is not null then
    if not exists (select 1 from public.proveedores where id = v_prov and negocio_id = v_neg) then
      raise exception 'Proveedor no encontrado';
    end if;
  elsif coalesce(trim(p->>'proveedor_nombre'), '') <> '' then
    select id into v_prov from public.proveedores
    where negocio_id = v_neg and public.normalizar(nombre) = public.normalizar(p->>'proveedor_nombre')
    limit 1;
    if v_prov is null then
      insert into public.proveedores (negocio_id, codigo, nombre)
      values (v_neg, '', p->>'proveedor_nombre') returning id into v_prov;
    end if;
  end if;

  v_folio := public.siguiente_folio(v_neg, 'compra', 'I');
  insert into public.compras (negocio_id, sucursal_id, folio, proveedor_id, numero_documento,
                              fecha, notas, usuario_id)
  values (v_neg, v_suc, v_folio, v_prov, nullif(p->>'numero_documento', ''),
          coalesce((p->>'fecha')::timestamptz, now()), p->>'notas', auth.uid())
  returning id into v_id;

  for e in select * from jsonb_array_elements(p->'items') loop
    v_cant  := (e->>'cantidad')::numeric;
    v_costo := coalesce((e->>'costo')::numeric, 0);
    v_pv    := nullif(e->>'precio_venta', '')::numeric;
    if v_cant is null or v_cant <= 0 then raise exception 'Cantidad no válida'; end if;
    if v_costo < 0 then raise exception 'Costo no válido'; end if;

    v_prod := nullif(e->>'producto_id', '')::uuid;
    if v_prod is null then
      if coalesce(trim(e->'producto'->>'nombre'), '') = '' then
        raise exception 'Falta el producto en una línea del ingreso';
      end if;
      insert into public.productos (negocio_id, codigo, nombre, marca, codigo_barras, precio_venta)
      values (v_neg, coalesce(e->'producto'->>'codigo', ''), e->'producto'->>'nombre',
              nullif(e->'producto'->>'marca', ''), nullif(e->'producto'->>'codigo_barras', ''),
              coalesce(v_pv, 0))
      returning id into v_prod;
    end if;

    select * into pr from public.productos where id = v_prod and negocio_id = v_neg for update;
    if not found then raise exception 'Producto no encontrado'; end if;

    -- Costo promedio ponderado con el stock de todas las sucursales
    select coalesce(sum(cantidad), 0) into v_stock_total from public.stock where producto_id = v_prod;
    update public.productos set
      costo_promedio = case when v_stock_total > 0
                            then round((v_stock_total * costo_promedio + v_cant * v_costo) / (v_stock_total + v_cant), 4)
                            else v_costo end,
      ultimo_costo = v_costo
    where id = v_prod;

    -- Precio público nuevo (opcional) — requiere permiso de precios
    if v_pv is not null and v_pv <> pr.precio_venta then
      if not v_puede_precio then
        raise exception 'No tienes permiso para cambiar el precio de "%"', pr.nombre using errcode = '42501';
      end if;
      perform set_config('app.motivo_precio', 'Ingreso ' || v_folio, true);
      update public.productos set precio_venta = v_pv where id = v_prod;
    end if;

    insert into public.compra_detalle (compra_id, negocio_id, producto_id, cantidad, costo_unitario,
                                       subtotal, precio_venta_anterior, precio_venta_nuevo)
    values (v_id, v_neg, v_prod, v_cant, v_costo, round(v_cant * v_costo, 2), pr.precio_venta,
            case when v_pv is not null and v_pv <> pr.precio_venta then v_pv end);

    perform public._mover_stock(v_neg, v_suc, v_prod, v_cant, 'COMPRA', 'compra', v_id, v_folio, v_costo);
    v_total := v_total + round(v_cant * v_costo, 2);
  end loop;

  update public.compras set total = v_total where id = v_id;
  return jsonb_build_object('id', v_id, 'folio', v_folio, 'total', v_total);
end $$;

-- Anular ingreso: retira del stock lo que entró. Si esa mercadería ya se
-- vendió y el negocio no permite stock negativo, se bloquea con un mensaje claro.
create or replace function public.anular_compra(p_compra uuid, p_motivo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_permiso('compras.anular');
  c     record;
  d     record;
  v_stock_total numeric;
begin
  if coalesce(trim(p_motivo), '') = '' then raise exception 'Indica el motivo de la anulación'; end if;
  select * into c from public.compras where id = p_compra and negocio_id = v_neg for update;
  if not found then raise exception 'Ingreso no encontrado'; end if;
  if c.estado = 'ANULADA' then raise exception 'El ingreso % ya está anulado', c.folio; end if;

  for d in select * from public.compra_detalle where compra_id = p_compra loop
    perform public._mover_stock(v_neg, c.sucursal_id, d.producto_id, -d.cantidad, 'ANULA_COMPRA',
                                'compra', c.id, c.folio, d.costo_unitario, p_motivo);
    -- Revertir el efecto en el costo promedio (aproximado y nunca negativo)
    select coalesce(sum(cantidad), 0) into v_stock_total from public.stock where producto_id = d.producto_id;
    if v_stock_total > 0 then
      update public.productos
         set costo_promedio = greatest(0, round(((v_stock_total + d.cantidad) * costo_promedio
                                                 - d.cantidad * d.costo_unitario) / v_stock_total, 4))
       where id = d.producto_id
         and ((v_stock_total + d.cantidad) * costo_promedio - d.cantidad * d.costo_unitario) > 0;
    end if;
  end loop;

  update public.compras
     set estado = 'ANULADA', anulada_por = auth.uid(), anulada_en = now(), motivo_anulacion = p_motivo
   where id = p_compra;
  perform public.auditar(v_neg, 'anular_compra', 'compras', p_compra::text,
                         jsonb_build_object('folio', c.folio, 'motivo', p_motivo));
  return jsonb_build_object('folio', c.folio, 'estado', 'ANULADA');
end $$;

-- ---------------------------------------------------------------------
-- CRÉDITO
-- ---------------------------------------------------------------------
create table public.cuentas_credito (
  id           uuid primary key default gen_random_uuid(),
  negocio_id   uuid not null references public.negocios(id) on delete cascade,
  cliente_id   uuid not null references public.clientes(id),
  limite       numeric(12,2) check (limite >= 0),   -- null = sin límite
  dias_credito integer not null default 30,
  saldo        numeric(14,2) not null default 0,
  estado       text not null default 'ACTIVA' check (estado in ('ACTIVA','SUSPENDIDA','CERRADA')),
  notas        text,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  unique (negocio_id, cliente_id)
);
create trigger cuentas_credito_updated before update on public.cuentas_credito
  for each row execute function public.tg_updated_at();

-- ---------------------------------------------------------------------
-- VENTAS
-- ---------------------------------------------------------------------
create table public.ventas (
  id               uuid primary key default gen_random_uuid(),
  negocio_id       uuid not null references public.negocios(id) on delete cascade,
  sucursal_id      uuid not null references public.sucursales(id),
  folio            text not null,
  cliente_id       uuid not null references public.clientes(id),
  fecha            timestamptz not null default now(),
  tipo_pago        text not null default 'CONTADO' check (tipo_pago in ('CONTADO','CREDITO','CUOTAS')),
  metodo_pago      text,                       -- efectivo, tarjeta, transferencia...
  plan_cuotas_id   uuid references public.planes_cuotas(id),
  cuotas           integer,
  recargo_pct      numeric(6,2) not null default 0,
  subtotal         numeric(14,2) not null default 0,   -- a precio público
  recargo          numeric(14,2) not null default 0,   -- por cuotas
  total            numeric(14,2) not null default 0,
  saldo_pendiente  numeric(14,2) not null default 0,   -- solo crédito
  fecha_vencimiento date,
  cuenta_credito_id uuid references public.cuentas_credito(id),
  cotizacion_id    uuid,
  estado           text not null default 'COMPLETADA' check (estado in ('COMPLETADA','ANULADA')),
  notas            text,
  usuario_id       uuid references public.usuarios(id),
  autorizado_por   uuid,
  anulada_por      uuid,
  anulada_en       timestamptz,
  motivo_anulacion text,
  created_at       timestamptz not null default now(),
  unique (negocio_id, folio)
);
create index on public.ventas (negocio_id, fecha desc);
create index on public.ventas (cliente_id, fecha desc);
create index ventas_credito_pend on public.ventas (cuenta_credito_id)
  where tipo_pago = 'CREDITO' and estado = 'COMPLETADA' and saldo_pendiente > 0;

create table public.venta_detalle (
  id                uuid primary key default gen_random_uuid(),
  venta_id          uuid not null references public.ventas(id) on delete cascade,
  negocio_id        uuid not null references public.negocios(id) on delete cascade,
  producto_id       uuid not null references public.productos(id),
  descripcion       text not null,           -- nombre del producto al momento de vender
  cantidad          numeric(14,3) not null check (cantidad > 0),
  cantidad_devuelta numeric(14,3) not null default 0,
  precio_lista      numeric(12,2) not null,  -- precio público del producto en ese momento
  precio_unitario   numeric(12,2) not null,  -- precio cobrado (antes de recargo)
  precio_final      numeric(12,2) not null,  -- con recargo por cuotas
  subtotal          numeric(14,2) not null,  -- cantidad × precio_final
  costo_unitario    numeric(12,4),           -- para margen
  check (cantidad_devuelta >= 0 and cantidad_devuelta <= cantidad)
);
create index on public.venta_detalle (venta_id);
create index on public.venta_detalle (producto_id);

-- Cliente "Consumidor final" del negocio (se crea al primer uso)
create or replace function public._consumidor_final(p_negocio uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  select id into v from public.clientes where negocio_id = p_negocio and es_consumidor_final;
  if v is null then
    insert into public.clientes (negocio_id, codigo, nombre, nit, es_consumidor_final)
    values (p_negocio, '', 'Consumidor final', 'CF', true)
    on conflict do nothing
    returning id into v;
    if v is null then
      select id into v from public.clientes where negocio_id = p_negocio and es_consumidor_final;
    end if;
  end if;
  return v;
end $$;

-- Resuelve el cliente de una venta/cotización: id existente, nuevo por datos, o consumidor final.
create or replace function public._resolver_cliente(p_negocio uuid, p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid := nullif(p->>'cliente_id', '')::uuid; v_nit text;
begin
  if v is not null then
    if not exists (select 1 from public.clientes where id = v and negocio_id = p_negocio) then
      raise exception 'Cliente no encontrado';
    end if;
    return v;
  end if;
  if coalesce(trim(p->'cliente'->>'nombre'), '') = '' then
    return public._consumidor_final(p_negocio);
  end if;
  v_nit := upper(regexp_replace(coalesce(nullif(trim(p->'cliente'->>'nit'), ''), 'CF'), '[\s-]', '', 'g'));
  -- Si ya existe un cliente con ese NIT (distinto de CF), se usa ese
  if v_nit <> 'CF' then
    select id into v from public.clientes where negocio_id = p_negocio and nit = v_nit and activo limit 1;
    if v is not null then return v; end if;
  end if;
  insert into public.clientes (negocio_id, codigo, nombre, nit, telefono, direccion)
  values (p_negocio, '', p->'cliente'->>'nombre', v_nit, nullif(p->'cliente'->>'telefono', ''),
          nullif(p->'cliente'->>'direccion', ''))
  returning id into v;
  return v;
end $$;

-- p: {"sucursal_id", "cliente_id" | "cliente": {...}, "tipo_pago": "CONTADO|CREDITO|CUOTAS",
--     "metodo_pago", "plan_cuotas_id", "notas", "autorizacion_id",
--     "items": [{"producto_id", "cantidad", "precio"}]}   (precio opcional = precio público)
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
begin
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
                             plan_cuotas_id, cuotas, recargo_pct, notas, usuario_id, autorizado_por)
  values (v_neg, v_suc, v_folio, v_cli, now(), v_tipo, nullif(p->>'metodo_pago', ''),
          v_plan.id, v_plan.cuotas, v_recargo, p->>'notas', auth.uid(),
          case when v_autorizado_por <> auth.uid() then v_autorizado_por end)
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

-- ---------------------------------------------------------------------
-- ABONOS A CRÉDITO
-- ---------------------------------------------------------------------
create table public.abonos (
  id               uuid primary key default gen_random_uuid(),
  negocio_id       uuid not null references public.negocios(id) on delete cascade,
  folio            text not null,
  cuenta_id        uuid not null references public.cuentas_credito(id),
  cliente_id       uuid not null references public.clientes(id),
  sucursal_id      uuid references public.sucursales(id),
  monto            numeric(14,2) not null check (monto > 0),
  metodo_pago      text not null default 'EFECTIVO',
  referencia       text,
  fecha            timestamptz not null default now(),
  estado           text not null default 'REGISTRADO' check (estado in ('REGISTRADO','ANULADO')),
  notas            text,
  usuario_id       uuid,
  anulado_por      uuid,
  anulado_en       timestamptz,
  motivo_anulacion text,
  created_at       timestamptz not null default now(),
  unique (negocio_id, folio)
);
create index on public.abonos (cliente_id, fecha desc);

create table public.abono_aplicaciones (
  id         uuid primary key default gen_random_uuid(),
  abono_id   uuid not null references public.abonos(id) on delete cascade,
  venta_id   uuid not null references public.ventas(id),
  negocio_id uuid not null references public.negocios(id) on delete cascade,
  monto      numeric(14,2) not null check (monto > 0)
);
create index on public.abono_aplicaciones (venta_id);

-- Aplica el abono a las ventas pendientes, de la más antigua a la más nueva
-- (o primero a las ventas indicadas en p_ventas).
create or replace function public.registrar_abono(
  p_cliente uuid, p_monto numeric, p_metodo text default 'EFECTIVO', p_referencia text default null,
  p_notas text default null, p_ventas uuid[] default null, p_sucursal uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg    uuid := public.exigir_permiso('credito.abonar');
  v_cuenta public.cuentas_credito;
  v_id     uuid;
  v_folio  text;
  v_rest   numeric := round(p_monto, 2);
  v_apl    numeric;
  vt       record;
  v_detalle jsonb := '[]'::jsonb;
begin
  if p_monto is null or p_monto <= 0 then raise exception 'Monto no válido'; end if;
  select * into v_cuenta from public.cuentas_credito
  where negocio_id = v_neg and cliente_id = p_cliente for update;
  if not found then raise exception 'El cliente no tiene cuenta de crédito'; end if;
  if v_rest > v_cuenta.saldo then
    raise exception 'El abono (%) es mayor que el saldo pendiente (%)', v_rest, v_cuenta.saldo;
  end if;

  v_folio := public.siguiente_folio(v_neg, 'abono', 'AB');
  insert into public.abonos (negocio_id, folio, cuenta_id, cliente_id, sucursal_id, monto,
                             metodo_pago, referencia, notas, usuario_id)
  values (v_neg, v_folio, v_cuenta.id, p_cliente, p_sucursal, v_rest,
          coalesce(nullif(p_metodo, ''), 'EFECTIVO'), p_referencia, p_notas, auth.uid())
  returning id into v_id;

  for vt in
    select id, folio, saldo_pendiente from public.ventas
    where cuenta_credito_id = v_cuenta.id and tipo_pago = 'CREDITO'
      and estado = 'COMPLETADA' and saldo_pendiente > 0
    order by (p_ventas is not null and id = any(p_ventas)) desc, fecha, folio
    for update
  loop
    exit when v_rest <= 0;
    v_apl := least(v_rest, vt.saldo_pendiente);
    insert into public.abono_aplicaciones (abono_id, venta_id, negocio_id, monto)
    values (v_id, vt.id, v_neg, v_apl);
    update public.ventas set saldo_pendiente = saldo_pendiente - v_apl where id = vt.id;
    v_rest := v_rest - v_apl;
    v_detalle := v_detalle || jsonb_build_object('venta', vt.folio, 'monto', v_apl);
  end loop;

  if v_rest > 0 then
    raise exception 'No hay ventas pendientes suficientes para aplicar el abono';
  end if;
  update public.cuentas_credito set saldo = saldo - p_monto where id = v_cuenta.id;

  return jsonb_build_object('id', v_id, 'folio', v_folio, 'aplicado', v_detalle,
                            'saldo_nuevo', v_cuenta.saldo - p_monto);
end $$;

create or replace function public.anular_abono(p_abono uuid, p_motivo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_permiso('credito.anular_abono');
  a     public.abonos;
  ap    record;
begin
  if coalesce(trim(p_motivo), '') = '' then raise exception 'Indica el motivo de la anulación'; end if;
  select * into a from public.abonos where id = p_abono and negocio_id = v_neg for update;
  if not found then raise exception 'Abono no encontrado'; end if;
  if a.estado = 'ANULADO' then raise exception 'El abono % ya está anulado', a.folio; end if;

  for ap in select * from public.abono_aplicaciones where abono_id = p_abono loop
    update public.ventas set saldo_pendiente = saldo_pendiente + ap.monto where id = ap.venta_id;
  end loop;
  update public.cuentas_credito set saldo = saldo + a.monto where id = a.cuenta_id;
  update public.abonos set estado = 'ANULADO', anulado_por = auth.uid(), anulado_en = now(),
                           motivo_anulacion = p_motivo
  where id = p_abono;
  perform public.auditar(v_neg, 'anular_abono', 'abonos', p_abono::text,
                         jsonb_build_object('folio', a.folio, 'monto', a.monto, 'motivo', p_motivo));
  return jsonb_build_object('folio', a.folio, 'estado', 'ANULADO');
end $$;

create or replace function public.guardar_cuenta_credito(
  p_cliente uuid, p_limite numeric, p_dias int default null, p_estado text default 'ACTIVA',
  p_notas text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('credito.gestionar'); v_id uuid; v_ant record;
begin
  if not exists (select 1 from public.clientes where id = p_cliente and negocio_id = v_neg
                 and not es_consumidor_final) then
    raise exception 'Cliente no válido para crédito';
  end if;
  select * into v_ant from public.cuentas_credito where negocio_id = v_neg and cliente_id = p_cliente;
  insert into public.cuentas_credito (negocio_id, cliente_id, limite, dias_credito, estado, notas)
  values (v_neg, p_cliente, p_limite,
          coalesce(p_dias, (select credito_dias_default from public.negocios where id = v_neg)),
          p_estado, p_notas)
  on conflict (negocio_id, cliente_id) do update
    set limite = excluded.limite, dias_credito = excluded.dias_credito,
        estado = excluded.estado, notas = coalesce(excluded.notas, public.cuentas_credito.notas)
  returning id into v_id;
  perform public.auditar(v_neg, 'guardar_cuenta_credito', 'cuentas_credito', v_id::text,
    jsonb_build_object('antes', case when v_ant.id is not null then
                         jsonb_build_object('limite', v_ant.limite, 'estado', v_ant.estado) end,
                       'despues', jsonb_build_object('limite', p_limite, 'estado', p_estado)));
  return v_id;
end $$;

-- ---------------------------------------------------------------------
-- ANULAR VENTA: devuelve al stock lo no devuelto antes y revierte el crédito.
-- Si tiene abonos vigentes, se bloquea y se indican cuáles anular primero.
-- ---------------------------------------------------------------------
create or replace function public.anular_venta(
  p_venta uuid, p_motivo text, p_autorizacion uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg uuid := public.mi_negocio();
  v_por uuid;
  v     public.ventas;
  d     record;
  v_abonos text;
begin
  if v_neg is null then raise exception 'Sesión no válida' using errcode = '42501'; end if;
  v_por := public._permiso_o_autorizacion('ventas.anular', p_autorizacion, 'anular_venta');
  if coalesce(trim(p_motivo), '') = '' then raise exception 'Indica el motivo de la anulación'; end if;

  select * into v from public.ventas where id = p_venta and negocio_id = v_neg for update;
  if not found then raise exception 'Venta no encontrada'; end if;
  if v.estado = 'ANULADA' then raise exception 'La venta % ya está anulada', v.folio; end if;

  select string_agg(distinct a.folio, ', ') into v_abonos
  from public.abono_aplicaciones ap join public.abonos a on a.id = ap.abono_id
  where ap.venta_id = p_venta and a.estado = 'REGISTRADO';
  if v_abonos is not null then
    raise exception 'La venta % tiene abonos aplicados (%). Anúlalos primero o haz una devolución parcial.',
      v.folio, v_abonos using hint = 'tiene_abonos';
  end if;

  -- Envíos: si el módulo existe, se cancelan los envíos activos de la venta
  if to_regproc('public._cancelar_envios_de_venta') is not null then
    perform public._cancelar_envios_de_venta(p_venta, 'Venta anulada: ' || p_motivo);
  end if;

  for d in select * from public.venta_detalle where venta_id = p_venta loop
    if d.cantidad - d.cantidad_devuelta > 0 then
      perform public._mover_stock(v_neg, v.sucursal_id, d.producto_id, d.cantidad - d.cantidad_devuelta,
                                  'ANULA_VENTA', 'venta', v.id, v.folio, d.costo_unitario, p_motivo, true);
    end if;
  end loop;

  if v.tipo_pago = 'CREDITO' and v.saldo_pendiente > 0 then
    update public.cuentas_credito set saldo = greatest(0, saldo - v.saldo_pendiente)
    where id = v.cuenta_credito_id;
  end if;

  update public.ventas
     set estado = 'ANULADA', saldo_pendiente = 0, anulada_por = auth.uid(), anulada_en = now(),
         motivo_anulacion = p_motivo,
         autorizado_por = coalesce(case when v_por <> auth.uid() then v_por end, autorizado_por)
   where id = p_venta;
  perform public.auditar(v_neg, 'anular_venta', 'ventas', p_venta::text,
    jsonb_build_object('folio', v.folio, 'total', v.total, 'motivo', p_motivo, 'autorizo', v_por));
  return jsonb_build_object('folio', v.folio, 'estado', 'ANULADA');
end $$;

-- ---------------------------------------------------------------------
-- DEVOLUCIÓN PARCIAL: regresa unidades de algunas líneas.
-- En crédito reduce el saldo pendiente de la venta; en contado registra
-- el monto a devolver al cliente.
-- p_items: [{"detalle_id": "...", "cantidad": 1}]
-- ---------------------------------------------------------------------
create table public.devoluciones (
  id          uuid primary key default gen_random_uuid(),
  negocio_id  uuid not null references public.negocios(id) on delete cascade,
  folio       text not null,
  venta_id    uuid not null references public.ventas(id),
  monto       numeric(14,2) not null,
  motivo      text not null,
  detalle     jsonb not null,
  usuario_id  uuid,
  autorizado_por uuid,
  created_at  timestamptz not null default now(),
  unique (negocio_id, folio)
);

create or replace function public.devolver_items(
  p_venta uuid, p_items jsonb, p_motivo text, p_autorizacion uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg uuid := public.mi_negocio();
  v_por uuid;
  v     public.ventas;
  d     public.venta_detalle;
  e     jsonb;
  v_cant  numeric;
  v_monto numeric := 0;
  v_folio text;
  v_det   jsonb := '[]'::jsonb;
begin
  if v_neg is null then raise exception 'Sesión no válida' using errcode = '42501'; end if;
  v_por := public._permiso_o_autorizacion('ventas.anular', p_autorizacion, 'devolucion');
  if coalesce(trim(p_motivo), '') = '' then raise exception 'Indica el motivo de la devolución'; end if;
  select * into v from public.ventas where id = p_venta and negocio_id = v_neg for update;
  if not found then raise exception 'Venta no encontrada'; end if;
  if v.estado = 'ANULADA' then raise exception 'La venta está anulada'; end if;

  v_folio := public.siguiente_folio(v_neg, 'devolucion', 'DV');
  for e in select * from jsonb_array_elements(p_items) loop
    select * into d from public.venta_detalle
    where id = (e->>'detalle_id')::uuid and venta_id = p_venta for update;
    if not found then raise exception 'Línea de venta no encontrada'; end if;
    v_cant := (e->>'cantidad')::numeric;
    if v_cant is null or v_cant <= 0 or v_cant > d.cantidad - d.cantidad_devuelta then
      raise exception 'Cantidad a devolver no válida para "%" (máximo %)',
        d.descripcion, d.cantidad - d.cantidad_devuelta;
    end if;
    update public.venta_detalle set cantidad_devuelta = cantidad_devuelta + v_cant where id = d.id;
    perform public._mover_stock(v_neg, v.sucursal_id, d.producto_id, v_cant, 'DEVOLUCION',
                                'venta', v.id, v_folio, d.costo_unitario, p_motivo, true);
    v_monto := v_monto + round(v_cant * d.precio_final, 2);
    v_det := v_det || jsonb_build_object('producto', d.descripcion, 'cantidad', v_cant,
                                         'monto', round(v_cant * d.precio_final, 2));
  end loop;

  if v.tipo_pago = 'CREDITO' then
    if v_monto > v.saldo_pendiente then
      raise exception 'La devolución (%) supera el saldo pendiente de la venta (%). Anula primero un abono.',
        v_monto, v.saldo_pendiente;
    end if;
    update public.ventas set saldo_pendiente = saldo_pendiente - v_monto where id = p_venta;
    update public.cuentas_credito set saldo = greatest(0, saldo - v_monto) where id = v.cuenta_credito_id;
  end if;

  insert into public.devoluciones (negocio_id, folio, venta_id, monto, motivo, detalle, usuario_id, autorizado_por)
  values (v_neg, v_folio, p_venta, v_monto, p_motivo, v_det, auth.uid(),
          case when v_por <> auth.uid() then v_por end);
  return jsonb_build_object('folio', v_folio, 'monto', v_monto, 'detalle', v_det);
end $$;

-- ---------------------------------------------------------------------
-- COTIZACIONES
-- ---------------------------------------------------------------------
create table public.cotizaciones (
  id             uuid primary key default gen_random_uuid(),
  negocio_id     uuid not null references public.negocios(id) on delete cascade,
  sucursal_id    uuid not null references public.sucursales(id),
  folio          text not null,
  cliente_id     uuid not null references public.clientes(id),
  fecha          timestamptz not null default now(),
  validez_dias   integer not null default 15,
  tipo_pago      text not null default 'CONTADO' check (tipo_pago in ('CONTADO','CREDITO','CUOTAS')),
  plan_cuotas_id uuid references public.planes_cuotas(id),
  recargo_pct    numeric(6,2) not null default 0,
  subtotal       numeric(14,2) not null default 0,
  recargo        numeric(14,2) not null default 0,
  total          numeric(14,2) not null default 0,
  estado         text not null default 'PENDIENTE' check (estado in ('PENDIENTE','CONVERTIDA','ANULADA')),
  venta_id       uuid references public.ventas(id),
  notas          text,
  usuario_id     uuid references public.usuarios(id),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  unique (negocio_id, folio)
);
create index on public.cotizaciones (negocio_id, fecha desc);
create trigger cotizaciones_updated before update on public.cotizaciones
  for each row execute function public.tg_updated_at();

create table public.cotizacion_detalle (
  id              uuid primary key default gen_random_uuid(),
  cotizacion_id   uuid not null references public.cotizaciones(id) on delete cascade,
  negocio_id      uuid not null references public.negocios(id) on delete cascade,
  producto_id     uuid not null references public.productos(id),
  descripcion     text not null,
  cantidad        numeric(14,3) not null check (cantidad > 0),
  precio_unitario numeric(12,2) not null,
  precio_final    numeric(12,2) not null,
  subtotal        numeric(14,2) not null,
  orden           integer not null default 0
);
create index on public.cotizacion_detalle (cotizacion_id);

-- Crea o actualiza (si trae "id" y sigue PENDIENTE). Misma forma que registrar_venta.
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
  v_cambia boolean := public.tengo_permiso('ventas.modificar_precio');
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
    if v_precio <> pr.precio_venta and not v_cambia then
      raise exception 'No tienes permiso para cambiar el precio de "%"', pr.nombre using errcode = '42501';
    end if;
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

-- Convierte en venta respetando los precios cotizados. Valida stock al momento.
create or replace function public.convertir_cotizacion(
  p_cotizacion uuid, p_tipo_pago text default null, p_metodo_pago text default null,
  p_plan_cuotas uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_permiso('cotizaciones.convertir');
  c     public.cotizaciones;
  v_res jsonb;
  v_tipo text;
begin
  select * into c from public.cotizaciones where id = p_cotizacion and negocio_id = v_neg for update;
  if not found then raise exception 'Cotización no encontrada'; end if;
  if c.estado <> 'PENDIENTE' then raise exception 'La cotización % está %', c.folio, lower(c.estado); end if;
  v_tipo := coalesce(p_tipo_pago, c.tipo_pago);

  -- Los precios ya fueron aprobados al cotizar
  perform set_config('app.precios_cotizacion', 'on', true);
  v_res := public.registrar_venta(jsonb_build_object(
    'sucursal_id', c.sucursal_id, 'cliente_id', c.cliente_id, 'tipo_pago', v_tipo,
    'metodo_pago', p_metodo_pago, 'plan_cuotas_id', coalesce(p_plan_cuotas, c.plan_cuotas_id),
    'notas', 'Cotización ' || c.folio || coalesce(' — ' || c.notas, ''),
    'items', (select jsonb_agg(jsonb_build_object('producto_id', d.producto_id, 'cantidad', d.cantidad,
                                                  'precio', d.precio_unitario) order by d.orden)
              from public.cotizacion_detalle d where d.cotizacion_id = c.id)));
  perform set_config('app.precios_cotizacion', 'off', true);

  update public.ventas set cotizacion_id = c.id where id = (v_res->>'id')::uuid;
  update public.cotizaciones set estado = 'CONVERTIDA', venta_id = (v_res->>'id')::uuid where id = c.id;
  return v_res || jsonb_build_object('cotizacion', c.folio);
end $$;

create or replace function public.anular_cotizacion(p_cotizacion uuid, p_motivo text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('cotizaciones.anular');
begin
  update public.cotizaciones set estado = 'ANULADA',
         notas = concat_ws(E'\n', notas, '[ANULADA] ' || coalesce(p_motivo, ''))
  where id = p_cotizacion and negocio_id = v_neg and estado = 'PENDIENTE';
  if not found then raise exception 'Solo se pueden anular cotizaciones pendientes'; end if;
end $$;
