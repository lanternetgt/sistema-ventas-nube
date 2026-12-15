-- =====================================================================
-- 0003_inventario.sql — Stock por sucursal + kardex de movimientos
--
-- Regla de oro: el stock SOLO cambia a través de public._mover_stock(),
-- que en la misma transacción bloquea la fila, valida existencias y deja
-- el movimiento en el kardex. Ninguna pantalla escribe directo en stock.
-- =====================================================================

create table public.stock (
  negocio_id  uuid not null references public.negocios(id) on delete cascade,
  sucursal_id uuid not null references public.sucursales(id) on delete cascade,
  producto_id uuid not null references public.productos(id) on delete cascade,
  cantidad    numeric(14,3) not null default 0,
  updated_at  timestamptz not null default now(),
  primary key (sucursal_id, producto_id)
);
create index on public.stock (negocio_id, producto_id);

create table public.movimientos (
  id             bigserial primary key,
  negocio_id     uuid not null references public.negocios(id) on delete cascade,
  sucursal_id    uuid not null references public.sucursales(id),
  producto_id    uuid not null references public.productos(id),
  tipo           text not null check (tipo in (
                   'INICIAL','COMPRA','ANULA_COMPRA','VENTA','ANULA_VENTA','DEVOLUCION',
                   'AJUSTE','TRASLADO_SALIDA','TRASLADO_ENTRADA')),
  cantidad       numeric(14,3) not null,         -- + entra, − sale
  saldo          numeric(14,3) not null,         -- existencia después del movimiento
  costo_unitario numeric(12,4),
  documento_tipo text,                           -- 'venta','compra','ajuste','traslado'
  documento_id   uuid,
  folio          text,
  motivo         text,
  usuario_id     uuid,
  created_at     timestamptz not null default now()
);
create index on public.movimientos (producto_id, sucursal_id, id);
create index on public.movimientos (negocio_id, created_at desc);
create index on public.movimientos (documento_tipo, documento_id);

-- ---------------------------------------------------------------------
-- Motor de stock (uso interno; no se expone a la API)
-- ---------------------------------------------------------------------
create or replace function public._mover_stock(
  p_negocio uuid, p_sucursal uuid, p_producto uuid, p_delta numeric, p_tipo text,
  p_doc_tipo text default null, p_doc_id uuid default null, p_folio text default null,
  p_costo numeric default null, p_motivo text default null, p_forzar boolean default false)
returns numeric language plpgsql security definer set search_path = public as $$
declare
  v_actual numeric;
  v_nuevo  numeric;
  v_neg_ok boolean;
  v_nombre text;
begin
  if p_delta = 0 then
    raise exception 'La cantidad no puede ser cero';
  end if;

  -- La fila se crea si no existe y queda BLOQUEADA hasta el fin de la transacción
  insert into public.stock (negocio_id, sucursal_id, producto_id, cantidad)
  values (p_negocio, p_sucursal, p_producto, 0)
  on conflict (sucursal_id, producto_id) do nothing;

  select cantidad into v_actual from public.stock
  where sucursal_id = p_sucursal and producto_id = p_producto
  for update;

  v_nuevo := v_actual + p_delta;

  if v_nuevo < 0 and not p_forzar then
    select permite_stock_negativo into v_neg_ok from public.negocios where id = p_negocio;
    if not v_neg_ok then
      select nombre into v_nombre from public.productos where id = p_producto;
      raise exception 'Stock insuficiente de "%": hay %, se necesitan %',
        v_nombre, trim(to_char(v_actual, 'FM999999990.###')),
        trim(to_char(-p_delta, 'FM999999990.###'))
        using errcode = 'P0001', hint = 'stock_insuficiente';
    end if;
  end if;

  update public.stock set cantidad = v_nuevo, updated_at = now()
  where sucursal_id = p_sucursal and producto_id = p_producto;

  insert into public.movimientos
    (negocio_id, sucursal_id, producto_id, tipo, cantidad, saldo, costo_unitario,
     documento_tipo, documento_id, folio, motivo, usuario_id)
  values (p_negocio, p_sucursal, p_producto, p_tipo, p_delta, v_nuevo, p_costo,
          p_doc_tipo, p_doc_id, p_folio, p_motivo, auth.uid());

  return v_nuevo;
end $$;

-- ---------------------------------------------------------------------
-- Ajuste de inventario (conteo físico, merma, daño, etc.)
-- p_cantidad_contada: lo que hay físicamente; se registra la diferencia.
-- ---------------------------------------------------------------------
create or replace function public.ajustar_stock(
  p_sucursal uuid, p_producto uuid, p_cantidad_contada numeric, p_motivo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg    uuid := public.exigir_permiso('inventario.ajustar');
  v_actual numeric;
  v_delta  numeric;
  v_folio  text;
  v_costo  numeric;
begin
  if coalesce(trim(p_motivo), '') = '' then
    raise exception 'Indica el motivo del ajuste';
  end if;
  if not public.puedo_sucursal(p_sucursal) then
    raise exception 'No tienes acceso a esa sucursal' using errcode = '42501';
  end if;
  if not exists (select 1 from public.productos where id = p_producto and negocio_id = v_neg) then
    raise exception 'Producto no encontrado';
  end if;

  select coalesce((select cantidad from public.stock
                   where sucursal_id = p_sucursal and producto_id = p_producto for update), 0)
  into v_actual;
  v_delta := p_cantidad_contada - v_actual;
  if v_delta = 0 then
    return jsonb_build_object('ajustado', false, 'stock', v_actual);
  end if;

  select costo_promedio into v_costo from public.productos where id = p_producto;
  v_folio := public.siguiente_folio(v_neg, 'ajuste', 'AJ');
  perform public._mover_stock(v_neg, p_sucursal, p_producto, v_delta, 'AJUSTE',
                              'ajuste', null, v_folio, v_costo, p_motivo, true);
  perform public.auditar(v_neg, 'ajuste_stock', 'stock', p_producto::text,
    jsonb_build_object('sucursal', p_sucursal, 'antes', v_actual, 'despues', p_cantidad_contada,
                       'motivo', p_motivo, 'folio', v_folio));
  return jsonb_build_object('ajustado', true, 'folio', v_folio, 'antes', v_actual,
                            'despues', p_cantidad_contada, 'diferencia', v_delta);
end $$;

-- ---------------------------------------------------------------------
-- Traslados entre sucursales
-- ---------------------------------------------------------------------
create table public.traslados (
  id          uuid primary key default gen_random_uuid(),
  negocio_id  uuid not null references public.negocios(id) on delete cascade,
  folio       text not null,
  origen_id   uuid not null references public.sucursales(id),
  destino_id  uuid not null references public.sucursales(id),
  notas       text,
  usuario_id  uuid,
  created_at  timestamptz not null default now(),
  unique (negocio_id, folio),
  check (origen_id <> destino_id)
);

create table public.traslado_detalle (
  id          uuid primary key default gen_random_uuid(),
  traslado_id uuid not null references public.traslados(id) on delete cascade,
  negocio_id  uuid not null references public.negocios(id) on delete cascade,
  producto_id uuid not null references public.productos(id),
  cantidad    numeric(14,3) not null check (cantidad > 0)
);

-- p_items: [{"producto_id": "...", "cantidad": 3}]
create or replace function public.registrar_traslado(
  p_origen uuid, p_destino uuid, p_items jsonb, p_notas text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg   uuid := public.exigir_permiso('inventario.trasladar');
  v_id    uuid;
  v_folio text;
  it      record;
begin
  if not public.puedo_sucursal(p_origen) then
    raise exception 'No tienes acceso a la sucursal de origen' using errcode = '42501';
  end if;
  if not exists (select 1 from public.sucursales where id = p_destino and negocio_id = v_neg and activo) then
    raise exception 'Sucursal de destino no válida';
  end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'El traslado no tiene productos';
  end if;

  v_folio := public.siguiente_folio(v_neg, 'traslado', 'T');
  insert into public.traslados (negocio_id, folio, origen_id, destino_id, notas, usuario_id)
  values (v_neg, v_folio, p_origen, p_destino, p_notas, auth.uid()) returning id into v_id;

  for it in select (e->>'producto_id')::uuid as producto_id, (e->>'cantidad')::numeric as cantidad
            from jsonb_array_elements(p_items) e
  loop
    if it.cantidad is null or it.cantidad <= 0 then
      raise exception 'Cantidad no válida en el traslado';
    end if;
    if not exists (select 1 from public.productos where id = it.producto_id and negocio_id = v_neg) then
      raise exception 'Producto no encontrado';
    end if;
    insert into public.traslado_detalle (traslado_id, negocio_id, producto_id, cantidad)
    values (v_id, v_neg, it.producto_id, it.cantidad);
    perform public._mover_stock(v_neg, p_origen,  it.producto_id, -it.cantidad, 'TRASLADO_SALIDA',
                                'traslado', v_id, v_folio);
    perform public._mover_stock(v_neg, p_destino, it.producto_id,  it.cantidad, 'TRASLADO_ENTRADA',
                                'traslado', v_id, v_folio);
  end loop;

  return jsonb_build_object('id', v_id, 'folio', v_folio);
end $$;

-- ---------------------------------------------------------------------
-- Kardex de un producto
-- ---------------------------------------------------------------------
create or replace function public.kardex(
  p_producto uuid, p_sucursal uuid default null, p_desde date default null,
  p_hasta date default null, p_limite int default 200)
returns table (id bigint, fecha timestamptz, sucursal text, tipo text, folio text,
               cantidad numeric, saldo numeric, costo_unitario numeric, motivo text, usuario text)
language plpgsql stable security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_permiso('inventario.ver');
  v_costos boolean := public.tengo_permiso('inventario.ver_costos');
begin
  return query
  select m.id, m.created_at, s.nombre, m.tipo, m.folio, m.cantidad, m.saldo,
         case when v_costos then m.costo_unitario end, m.motivo, u.nombre
  from public.movimientos m
  join public.sucursales s on s.id = m.sucursal_id
  left join public.usuarios u on u.id = m.usuario_id
  where m.negocio_id = v_neg and m.producto_id = p_producto
    and (p_sucursal is null or m.sucursal_id = p_sucursal)
    and (p_desde is null or m.created_at >= p_desde)
    and (p_hasta is null or m.created_at < p_hasta + 1)
  order by m.id desc
  limit greatest(1, least(p_limite, 1000));
end $$;

-- ---------------------------------------------------------------------
-- Verificación de integridad: el stock debe ser igual a la suma del kardex.
-- Devuelve solo las diferencias (lo normal es que no devuelva filas).
-- ---------------------------------------------------------------------
create or replace function public.verificar_stock()
returns table (sucursal text, producto text, stock numeric, suma_kardex numeric, diferencia numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('inventario.ver');
begin
  return query
  select s.nombre, p.nombre, st.cantidad, coalesce(k.total, 0), st.cantidad - coalesce(k.total, 0)
  from public.stock st
  join public.sucursales s on s.id = st.sucursal_id
  join public.productos p on p.id = st.producto_id
  left join (select m.sucursal_id, m.producto_id, sum(m.cantidad) total
             from public.movimientos m where m.negocio_id = v_neg
             group by 1, 2) k
    on k.sucursal_id = st.sucursal_id and k.producto_id = st.producto_id
  where st.negocio_id = v_neg and st.cantidad <> coalesce(k.total, 0);
end $$;
