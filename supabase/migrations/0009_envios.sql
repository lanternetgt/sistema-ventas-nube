-- =====================================================================
-- 0009_envios.sql — Envíos a domicilio (mismo flujo del sistema anterior)
--
--  1. Se elige una venta y qué cantidades de cada producto se envían
--     (o se entregan en mostrador). Puede haber varios envíos por venta.
--  2. PENDIENTE → EN_CAMINO (Iniciar Entrega) → ENTREGADO (foto + firma)
--     o CANCELADO (con motivo). Lo cancelado vuelve a quedar disponible.
--  3. Las fotos van a Supabase Storage, depósito privado "entregas",
--     en una carpeta por negocio.
-- =====================================================================

create table public.envios (
  id                    uuid primary key default gen_random_uuid(),
  negocio_id            uuid not null references public.negocios(id) on delete cascade,
  sucursal_id           uuid not null references public.sucursales(id),
  folio                 text not null,
  venta_id              uuid not null references public.ventas(id),
  cliente_id            uuid not null references public.clientes(id),
  estado                text not null default 'PENDIENTE' check (estado in ('PENDIENTE','EN_CAMINO','ENTREGADO','CANCELADO')),
  vehiculo              text not null default 'PROPIO' check (vehiculo in ('PROPIO','AJENO')),
  costo_envio           numeric(12,2) not null default 0 check (costo_envio >= 0),
  direccion_entrega     text,
  telefono_contacto     text,
  observaciones         text,
  repartidor_id         uuid references public.usuarios(id),
  fecha_envio           timestamptz,
  fecha_entrega         timestamptz,
  foto_path             text,               -- ruta en Storage (depósito "entregas")
  firma_recibido        boolean not null default false,
  observaciones_entrega text,
  motivo_cancelacion    text,
  usuario_id            uuid references public.usuarios(id),
  entregado_por         uuid references public.usuarios(id),
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  unique (negocio_id, folio)
);
create index on public.envios (negocio_id, created_at desc);
create index on public.envios (venta_id);
create trigger envios_updated before update on public.envios
  for each row execute function public.tg_updated_at();

create table public.envio_detalle (
  id                  uuid primary key default gen_random_uuid(),
  envio_id            uuid not null references public.envios(id) on delete cascade,
  negocio_id          uuid not null references public.negocios(id) on delete cascade,
  venta_detalle_id    uuid not null references public.venta_detalle(id),
  producto_id         uuid not null references public.productos(id),
  descripcion         text not null,
  cantidad            numeric(14,3) not null check (cantidad > 0),
  precio_final        numeric(12,2) not null,
  entregado_mostrador boolean not null default false
);
create index on public.envio_detalle (envio_id);
create index on public.envio_detalle (venta_detalle_id);

-- Cantidad todavía disponible para enviar de una línea de venta
create or replace function public._disponible_envio(p_detalle uuid)
returns numeric language sql stable security definer set search_path = public as $$
  select d.cantidad - d.cantidad_devuelta - coalesce((
           select sum(ed.cantidad) from public.envio_detalle ed
           join public.envios e on e.id = ed.envio_id
           where ed.venta_detalle_id = d.id and e.estado <> 'CANCELADO'), 0)
  from public.venta_detalle d where d.id = p_detalle
$$;

-- Ventas con productos pendientes de enviar (pantalla "1. Seleccionar Venta")
create or replace function public.ventas_para_envio(p_desde timestamptz, p_hasta timestamptz, p_sucursal uuid default null)
returns table (venta_id uuid, folio text, fecha timestamptz, cliente_id uuid, cliente text, telefono text,
               direccion text, total numeric, tipo_pago text, lineas_pendientes bigint, envios_previos bigint)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('envios.gestionar');
begin
  return query
  select v.id, v.folio, v.fecha, c.id, c.nombre, c.telefono, c.direccion, v.total, v.tipo_pago,
         (select count(*) from public.venta_detalle d where d.venta_id = v.id and public._disponible_envio(d.id) > 0),
         (select count(*) from public.envios e where e.venta_id = v.id and e.estado <> 'CANCELADO')
  from public.ventas v
  join public.clientes c on c.id = v.cliente_id
  where v.negocio_id = v_neg and v.estado = 'COMPLETADA'
    and v.fecha >= p_desde and v.fecha < p_hasta
    and (p_sucursal is null or v.sucursal_id = p_sucursal)
    and exists (select 1 from public.venta_detalle d where d.venta_id = v.id and public._disponible_envio(d.id) > 0)
  order by v.fecha desc
  limit 300;
end $$;

-- Productos de una venta con lo vendido, lo ya enviado y lo disponible
create or replace function public.venta_para_envio(p_venta uuid)
returns table (venta_detalle_id uuid, producto_id uuid, descripcion text, cantidad_vendida numeric,
               cantidad_devuelta numeric, cantidad_enviada numeric, disponible numeric, precio_final numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('envios.ver');
begin
  return query
  select d.id, d.producto_id, d.descripcion, d.cantidad, d.cantidad_devuelta,
         d.cantidad - d.cantidad_devuelta - public._disponible_envio(d.id),
         public._disponible_envio(d.id), d.precio_final
  from public.venta_detalle d
  join public.ventas v on v.id = d.venta_id
  where d.venta_id = p_venta and v.negocio_id = v_neg
  order by d.descripcion;
end $$;

-- p: {"venta_id", "vehiculo", "costo_envio", "direccion_entrega", "telefono_contacto",
--     "observaciones", "repartidor_id", "items": [{"venta_detalle_id", "cantidad", "mostrador"}]}
create or replace function public.crear_envio(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg   uuid := public.exigir_permiso('envios.gestionar');
  v       public.ventas;
  v_id    uuid;
  v_folio text;
  e       jsonb;
  d       public.venta_detalle;
  v_cant  numeric;
  v_disp  numeric;
  v_n     int := 0;
begin
  if not coalesce((select (modulos->>'envios')::boolean from public.negocios where id = v_neg), false) then
    raise exception 'El módulo de envíos no está habilitado';
  end if;
  select * into v from public.ventas where id = (p->>'venta_id')::uuid and negocio_id = v_neg for update;
  if not found then raise exception 'Venta no encontrada'; end if;
  if v.estado <> 'COMPLETADA' then raise exception 'La venta % está anulada', v.folio; end if;
  if jsonb_typeof(p->'items') <> 'array' or jsonb_array_length(p->'items') = 0 then
    raise exception 'Selecciona al menos un producto para el envío';
  end if;
  if nullif(p->>'repartidor_id', '') is not null and not exists (
       select 1 from public.usuarios where id = (p->>'repartidor_id')::uuid and negocio_id = v_neg and activo) then
    raise exception 'Repartidor no válido';
  end if;

  v_folio := public.siguiente_folio(v_neg, 'envio', 'ENV');
  insert into public.envios (negocio_id, sucursal_id, folio, venta_id, cliente_id, vehiculo, costo_envio,
                             direccion_entrega, telefono_contacto, observaciones, repartidor_id, usuario_id)
  values (v_neg, v.sucursal_id, v_folio, v.id, v.cliente_id,
          coalesce(nullif(upper(p->>'vehiculo'), ''), 'PROPIO'), coalesce((p->>'costo_envio')::numeric, 0),
          nullif(p->>'direccion_entrega', ''), nullif(p->>'telefono_contacto', ''), nullif(p->>'observaciones', ''),
          nullif(p->>'repartidor_id', '')::uuid, auth.uid())
  returning id into v_id;

  for e in select * from jsonb_array_elements(p->'items') loop
    v_cant := (e->>'cantidad')::numeric;
    continue when v_cant is null or v_cant <= 0;
    select * into d from public.venta_detalle where id = (e->>'venta_detalle_id')::uuid and venta_id = v.id for update;
    if not found then raise exception 'Producto no pertenece a la venta'; end if;
    v_disp := public._disponible_envio(d.id);
    if v_cant > v_disp then
      raise exception 'De "%" solo quedan % por enviar', d.descripcion, trim(to_char(v_disp, 'FM999999990.###'));
    end if;
    insert into public.envio_detalle (envio_id, negocio_id, venta_detalle_id, producto_id, descripcion, cantidad,
                                      precio_final, entregado_mostrador)
    values (v_id, v_neg, d.id, d.producto_id, d.descripcion, v_cant, d.precio_final, coalesce((e->>'mostrador')::boolean, false));
    v_n := v_n + 1;
  end loop;
  if v_n = 0 then raise exception 'Indica la cantidad a enviar de al menos un producto'; end if;

  return jsonb_build_object('id', v_id, 'folio', v_folio);
end $$;

-- Cambio de estado: EN_CAMINO, ENTREGADO (foto/firma) o CANCELADO (motivo)
create or replace function public.actualizar_envio(
  p_envio uuid, p_estado text, p_foto_path text default null, p_firma boolean default null,
  p_observaciones text default null, p_motivo text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg uuid := public.mi_negocio();
  x     public.envios;
  v_est text := upper(p_estado);
begin
  if v_neg is null then raise exception 'Sesión no válida' using errcode = '42501'; end if;
  select * into x from public.envios where id = p_envio and negocio_id = v_neg for update;
  if not found then raise exception 'Envío no encontrado'; end if;
  if x.estado in ('ENTREGADO', 'CANCELADO') then
    raise exception 'El envío % ya está %', x.folio, lower(x.estado);
  end if;

  if v_est = 'EN_CAMINO' then
    perform public.exigir_permiso('envios.entregar');
    if x.estado <> 'PENDIENTE' then raise exception 'El envío ya salió'; end if;
    update public.envios set estado = 'EN_CAMINO', fecha_envio = now(),
           repartidor_id = coalesce(repartidor_id, auth.uid()) where id = x.id;
  elsif v_est = 'ENTREGADO' then
    perform public.exigir_permiso('envios.entregar');
    if p_foto_path is not null and p_foto_path not like v_neg::text || '/%' then
      raise exception 'Ruta de foto no válida';
    end if;
    update public.envios set estado = 'ENTREGADO', fecha_entrega = now(),
           fecha_envio = coalesce(fecha_envio, now()), foto_path = coalesce(p_foto_path, foto_path),
           firma_recibido = coalesce(p_firma, false), observaciones_entrega = nullif(p_observaciones, ''),
           entregado_por = auth.uid()
    where id = x.id;
  elsif v_est = 'CANCELADO' then
    perform public.exigir_permiso('envios.gestionar');
    if coalesce(trim(p_motivo), '') = '' then raise exception 'Debes especificar el motivo de la cancelación'; end if;
    update public.envios set estado = 'CANCELADO', motivo_cancelacion = p_motivo where id = x.id;
    perform public.auditar(v_neg, 'cancelar_envio', 'envios', x.id::text, jsonb_build_object('folio', x.folio, 'motivo', p_motivo));
  else
    raise exception 'Estado no válido';
  end if;
  return jsonb_build_object('folio', x.folio, 'estado', v_est);
end $$;

-- Llamada desde anular_venta(): cancela envíos activos; si ya hubo entrega, bloquea.
create or replace function public._cancelar_envios_de_venta(p_venta uuid, p_motivo text)
returns void language plpgsql security definer set search_path = public as $$
declare v_entregados text;
begin
  select string_agg(folio, ', ') into v_entregados from public.envios
  where venta_id = p_venta and estado = 'ENTREGADO';
  if v_entregados is not null then
    raise exception 'La venta tiene envíos ya entregados (%). Registra una devolución en lugar de anularla.', v_entregados
      using hint = 'envio_entregado';
  end if;
  update public.envios set estado = 'CANCELADO', motivo_cancelacion = p_motivo
  where venta_id = p_venta and estado in ('PENDIENTE', 'EN_CAMINO');
end $$;

-- Lista de envíos con datos del cliente y resumen de productos
create or replace function public.lista_envios(p_desde timestamptz default null, p_hasta timestamptz default null,
                                               p_estado text default null, p_solo_mios boolean default false)
returns table (id uuid, folio text, venta_id uuid, venta text, estado text, vehiculo text, costo_envio numeric,
               cliente text, telefono text, direccion text, observaciones text, created_at timestamptz,
               fecha_envio timestamptz, fecha_entrega timestamptz, foto_path text, firma_recibido boolean,
               observaciones_entrega text, motivo_cancelacion text, creado_por text, repartidor text,
               productos jsonb, total numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('envios.ver');
begin
  return query
  select e.id, e.folio, e.venta_id, v.folio, e.estado, e.vehiculo, e.costo_envio, c.nombre,
         coalesce(e.telefono_contacto, c.telefono), coalesce(e.direccion_entrega, c.direccion), e.observaciones,
         e.created_at, e.fecha_envio, e.fecha_entrega, e.foto_path, e.firma_recibido, e.observaciones_entrega,
         e.motivo_cancelacion, uc.nombre, ur.nombre,
         (select coalesce(jsonb_agg(jsonb_build_object('descripcion', d.descripcion, 'cantidad', d.cantidad,
                   'precio_final', d.precio_final, 'subtotal', round(d.cantidad * d.precio_final, 2),
                   'mostrador', d.entregado_mostrador) order by d.descripcion), '[]'::jsonb)
          from public.envio_detalle d where d.envio_id = e.id),
         (select coalesce(sum(round(d.cantidad * d.precio_final, 2)), 0) from public.envio_detalle d where d.envio_id = e.id) + e.costo_envio
  from public.envios e
  join public.ventas v on v.id = e.venta_id
  join public.clientes c on c.id = e.cliente_id
  left join public.usuarios uc on uc.id = e.usuario_id
  left join public.usuarios ur on ur.id = e.repartidor_id
  where e.negocio_id = v_neg
    and (p_desde is null or e.created_at >= p_desde)
    and (p_hasta is null or e.created_at < p_hasta)
    and (p_estado is null or e.estado = p_estado)
    and (not p_solo_mios or e.repartidor_id is null or e.repartidor_id = auth.uid())
  order by e.created_at desc
  limit 500;
end $$;

-- RLS
alter table public.envios enable row level security;
alter table public.envio_detalle enable row level security;
create policy sel on public.envios for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('envios.ver'));
create policy sel on public.envio_detalle for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('envios.ver'));
grant select, insert, update, delete on public.envios, public.envio_detalle to authenticated;
grant all on public.envios, public.envio_detalle to service_role;

revoke execute on function public._disponible_envio(uuid) from public, anon, authenticated;
revoke execute on function public._cancelar_envios_de_venta(uuid, text) from public, anon, authenticated;
revoke execute on function public.ventas_para_envio(timestamptz, timestamptz, uuid) from public, anon;
revoke execute on function public.venta_para_envio(uuid) from public, anon;
revoke execute on function public.crear_envio(jsonb) from public, anon;
revoke execute on function public.actualizar_envio(uuid, text, text, boolean, text, text) from public, anon;
revoke execute on function public.lista_envios(timestamptz, timestamptz, text, boolean) from public, anon;
grant execute on function public.ventas_para_envio(timestamptz, timestamptz, uuid) to authenticated;
grant execute on function public.venta_para_envio(uuid) to authenticated;
grant execute on function public.crear_envio(jsonb) to authenticated;
grant execute on function public.actualizar_envio(uuid, text, text, boolean, text, text) to authenticated;
grant execute on function public.lista_envios(timestamptz, timestamptz, text, boolean) to authenticated;

-- Fotos de entrega: depósito PRIVADO; cada negocio solo ve y sube a su carpeta
do $$
begin
  if exists (select 1 from information_schema.schemata where schema_name = 'storage') then
    insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    values ('entregas', 'entregas', false, 3145728, array['image/jpeg','image/png','image/webp'])
    on conflict (id) do nothing;
    drop policy if exists "entregas: ver" on storage.objects;
    drop policy if exists "entregas: subir" on storage.objects;
    create policy "entregas: ver" on storage.objects for select to authenticated
      using (bucket_id = 'entregas' and (storage.foldername(name))[1] = public.mi_negocio()::text
             and public.tengo_permiso('envios.ver'));
    create policy "entregas: subir" on storage.objects for insert to authenticated
      with check (bucket_id = 'entregas' and (storage.foldername(name))[1] = public.mi_negocio()::text
                  and public.tengo_permiso('envios.entregar'));
  end if;
end $$;

-- Avisa a la API (PostgREST) que hay funciones nuevas
notify pgrst, 'reload schema';
