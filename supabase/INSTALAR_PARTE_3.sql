-- =====================================================================
--  INSTALACIÓN NUEVA — PARTE 3 de 4
--  Solo para un proyecto de Supabase VACÍO. Ejecuta las partes en orden
--  (1, 2, ...) en SQL Editor → "Run". No ejecutes después los ACTUALIZAR_00xx:
--  estas partes ya los incluyen (migraciones 0001 a 0024).
--  Contiene: 0009_envios.sql, 0010_gastos.sql, 0011_reportes.sql, 0012_inventario_config.sql, 0013_envios_tarjetas.sql, 0014_fotos_entrega.sql, 0015_orden_lineas.sql, 0016_catalogo_conteo.sql, 0017_resumen_compatible.sql, 0018_resumen_pagos_rango.sql, 0019_respaldo_escritura.sql, 0020_respaldo_controlado.sql, 0021_inactividad.sql, 0022_superadmin_2fa.sql
-- =====================================================================

-- >>>>>>>>>>>>>>>>>>>> 0009_envios.sql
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

-- >>>>>>>>>>>>>>>>>>>> 0010_gastos.sql
-- =====================================================================
-- 0010_gastos.sql — Gastos operativos por categoría (mismo flujo del
-- sistema anterior: registrar, lista y estadísticas). Los gastos no se
-- borran: se anulan.
-- =====================================================================

create table public.categorias_gasto (
  id          uuid primary key default gen_random_uuid(),
  negocio_id  uuid not null references public.negocios(id) on delete cascade,
  nombre      text not null,
  descripcion text,
  tipo        text not null default 'OPERACION' check (tipo in ('OPERACION','ADMINISTRATIVO','PERSONAL','OTROS')),
  frecuencia  text not null default 'UNICO' check (frecuencia in ('UNICO','MENSUAL','TRIMESTRAL','ANUAL')),
  es_fijo     boolean not null default false,
  activo      boolean not null default true,
  created_at  timestamptz not null default now(),
  unique (negocio_id, nombre)
);

create table public.gastos (
  id               uuid primary key default gen_random_uuid(),
  negocio_id       uuid not null references public.negocios(id) on delete cascade,
  sucursal_id      uuid references public.sucursales(id),
  folio            text not null default '',
  categoria_id     uuid not null references public.categorias_gasto(id),
  concepto         text,
  monto            numeric(12,2) not null check (monto > 0),
  fecha            date not null default current_date,
  metodo_pago      text not null default 'EFECTIVO',
  referencia       text,
  proveedor        text,
  nit_proveedor    text,
  periodicidad     text not null default 'UNICO' check (periodicidad in ('UNICO','MENSUAL','TRIMESTRAL','ANUAL')),
  es_deducible     boolean not null default false,
  estado           text not null default 'REGISTRADO' check (estado in ('REGISTRADO','ANULADO')),
  notas            text,
  usuario_id       uuid references public.usuarios(id),
  motivo_anulacion text,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);
create index on public.gastos (negocio_id, fecha desc);
create unique index gastos_folio_uq on public.gastos (negocio_id, folio);

create or replace function public.tg_gastos()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.folio := public.siguiente_folio(new.negocio_id, 'gasto', 'G');
    new.usuario_id := auth.uid();
    if not exists (select 1 from public.categorias_gasto where id = new.categoria_id and negocio_id = new.negocio_id) then
      raise exception 'Categoría no válida';
    end if;
  else
    new.folio := old.folio;
    new.negocio_id := old.negocio_id;
    new.usuario_id := old.usuario_id;
    if old.estado = 'ANULADO' then raise exception 'El gasto % está anulado', old.folio; end if;
    if new.estado = 'ANULADO' and coalesce(trim(new.motivo_anulacion), '') = '' then
      raise exception 'Indica el motivo de la anulación';
    end if;
  end if;
  new.updated_at := now();
  return new;
end $$;
create trigger gastos_biu before insert or update on public.gastos
  for each row execute function public.tg_gastos();

-- Categorías sugeridas (las mismas del sistema anterior)
create or replace function public._categorias_gasto_default(p_negocio uuid)
returns void language sql security definer set search_path = public as $$
  insert into public.categorias_gasto (negocio_id, nombre, tipo, frecuencia, es_fijo, descripcion) values
   (p_negocio, 'Alquiler Local', 'OPERACION', 'MENSUAL', true, 'Renta del local comercial'),
   (p_negocio, 'Compra de Materiales', 'OPERACION', 'UNICO', false, 'Materiales para producción/venta'),
   (p_negocio, 'Mantenimiento Correctivo', 'OPERACION', 'UNICO', false, 'Reparaciones no programadas'),
   (p_negocio, 'Mantenimiento Preventivo', 'OPERACION', 'MENSUAL', true, 'Mantenimiento programado de equipos'),
   (p_negocio, 'Publicidad y Marketing', 'OPERACION', 'UNICO', false, 'Anuncios, redes sociales, promociones'),
   (p_negocio, 'Seguros', 'OPERACION', 'MENSUAL', true, 'Seguros del local, vehículos, etc.'),
   (p_negocio, 'Servicios Básicos', 'OPERACION', 'MENSUAL', true, 'Luz, agua, teléfono, internet'),
   (p_negocio, 'Transporte y Fletes', 'OPERACION', 'UNICO', false, 'Fletes, combustible, transporte'),
   (p_negocio, 'Viáticos', 'OPERACION', 'UNICO', false, 'Gastos de viaje y alimentación'),
   (p_negocio, 'Capacitación', 'ADMINISTRATIVO', 'UNICO', false, 'Cursos, talleres para personal'),
   (p_negocio, 'Gastos Bancarios', 'ADMINISTRATIVO', 'MENSUAL', false, 'Comisiones, intereses, tarjetas'),
   (p_negocio, 'Gastos Legales', 'ADMINISTRATIVO', 'UNICO', false, 'Honorarios de abogados, trámites'),
   (p_negocio, 'IGSS', 'ADMINISTRATIVO', 'MENSUAL', true, 'Aportes al IGSS de empleados'),
   (p_negocio, 'Impuestos Municipales', 'ADMINISTRATIVO', 'TRIMESTRAL', false, 'IUSI, patentes municipales'),
   (p_negocio, 'IVA e ISR', 'ADMINISTRATIVO', 'MENSUAL', false, 'Impuestos nacionales'),
   (p_negocio, 'Papelería y Útiles', 'ADMINISTRATIVO', 'UNICO', false, 'Material de oficina, impresiones'),
   (p_negocio, 'Sueldos y Salarios', 'PERSONAL', 'MENSUAL', true, 'Pagos a empleados permanentes'),
   (p_negocio, 'Donaciones', 'OTROS', 'UNICO', false, 'Donaciones a instituciones'),
   (p_negocio, 'Otros Gastos', 'OTROS', 'UNICO', false, 'Gastos varios no clasificados')
  on conflict (negocio_id, nombre) do nothing
$$;

create or replace function public.tg_negocios_categorias()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public._categorias_gasto_default(new.id);
  return new;
end $$;
create trigger negocios_categorias after insert on public.negocios
  for each row execute function public.tg_negocios_categorias();

-- Negocios que ya existen
select public._categorias_gasto_default(id) from public.negocios;

-- Resumen de gastos por categoría y comparación con ingresos del período
create or replace function public.resumen_gastos(p_desde date, p_hasta date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_permiso('gastos.ver');
  v_tz  text := (select zona_horaria from public.negocios where id = v_neg);
  v_ini timestamptz := (p_desde::timestamp at time zone v_tz);
  v_fin timestamptz := ((p_hasta + 1)::timestamp at time zone v_tz);
  v_gastos numeric; v_compras numeric; v_contado numeric; v_abonos numeric;
begin
  select coalesce(sum(monto), 0) into v_gastos from public.gastos
  where negocio_id = v_neg and estado = 'REGISTRADO' and fecha between p_desde and p_hasta;
  select coalesce(sum(total), 0) into v_compras from public.compras
  where negocio_id = v_neg and estado = 'REGISTRADA' and fecha >= v_ini and fecha < v_fin;
  select coalesce(sum(total), 0) into v_contado from public.ventas
  where negocio_id = v_neg and estado = 'COMPLETADA' and tipo_pago <> 'CREDITO' and fecha >= v_ini and fecha < v_fin;
  select coalesce(sum(monto), 0) into v_abonos from public.abonos
  where negocio_id = v_neg and estado = 'REGISTRADO' and fecha >= v_ini and fecha < v_fin;

  return jsonb_build_object(
    'gastos_operativos', v_gastos,
    'compras_mercaderia', v_compras,
    'total_gastos_reales', v_gastos + v_compras,
    'ventas_contado', v_contado,
    'cobros_credito', v_abonos,
    'ingresos_totales', v_contado + v_abonos,
    'balance_neto', v_contado + v_abonos - v_gastos - v_compras,
    'margen_pct', case when v_contado + v_abonos > 0
                       then round((v_contado + v_abonos - v_gastos - v_compras) / (v_contado + v_abonos) * 100, 2) else 0 end,
    'por_categoria', coalesce((
      select jsonb_agg(jsonb_build_object('categoria', c.nombre, 'tipo', c.tipo, 'cantidad', x.n, 'total', x.total)
                       order by x.total desc)
      from (select categoria_id, count(*) n, sum(monto) total from public.gastos
            where negocio_id = v_neg and estado = 'REGISTRADO' and fecha between p_desde and p_hasta
            group by categoria_id) x
      join public.categorias_gasto c on c.id = x.categoria_id), '[]'::jsonb),
    'por_tipo', coalesce((
      select jsonb_agg(jsonb_build_object('tipo', t.tipo, 'total', t.total) order by t.total desc)
      from (select c.tipo, sum(g.monto) total from public.gastos g join public.categorias_gasto c on c.id = g.categoria_id
            where g.negocio_id = v_neg and g.estado = 'REGISTRADO' and g.fecha between p_desde and p_hasta
            group by c.tipo) t), '[]'::jsonb)
  );
end $$;

-- RLS: los gastos se registran y anulan directamente (con permiso gastos.editar)
alter table public.categorias_gasto enable row level security;
alter table public.gastos enable row level security;
create policy sel on public.categorias_gasto for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('gastos.ver'));
create policy ins on public.categorias_gasto for insert to authenticated
  with check (negocio_id = public.mi_negocio() and public.tengo_permiso('gastos.editar'));
create policy upd on public.categorias_gasto for update to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('gastos.editar'))
  with check (negocio_id = public.mi_negocio());
create policy sel on public.gastos for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('gastos.ver'));
create policy ins on public.gastos for insert to authenticated
  with check (negocio_id = public.mi_negocio() and public.tengo_permiso('gastos.editar'));
create policy upd on public.gastos for update to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('gastos.editar'))
  with check (negocio_id = public.mi_negocio());
grant select, insert, update on public.categorias_gasto, public.gastos to authenticated;
grant all on public.categorias_gasto, public.gastos to service_role;

revoke execute on function public._categorias_gasto_default(uuid) from public, anon, authenticated;
revoke execute on function public.resumen_gastos(date, date) from public, anon;
grant execute on function public.resumen_gastos(date, date) to authenticated;

-- Avisa a la API (PostgREST) que hay funciones nuevas
notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0011_reportes.sql
-- =====================================================================
-- 0011_reportes.sql — Resumen de ventas (mismas cifras del sistema anterior)
--
--  Dinero real en caja = ventas de contado (incluye cuotas con tarjeta) + pagos recibidos
--  Inversión           = costo de lo vendido en el período (contado + crédito)
--  Ganancia neta       = ganancia de contado + ganancia de pagos
--  Ganancia de un pago = monto − monto × (costo de la venta / total de la venta)
--  Ventas anuladas no cuentan; las devoluciones se descuentan.
--  p_desfase_min: para "día contable" (corte a una hora): minutos que se suman
--  a la hora local para agrupar por día (ej. corte 16:00 → 480).
-- =====================================================================

create or replace function public.resumen_periodo(
  p_desde timestamptz, p_hasta timestamptz, p_sucursal uuid default null, p_desfase_min int default 0)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_permiso('reportes.ver');
  v_tz  text := (select zona_horaria from public.negocios where id = v_neg);
  v_res jsonb;
begin
  with v as (
    select x.id, x.folio, x.fecha, x.tipo_pago, x.cliente_id, x.usuario_id, x.saldo_pendiente, x.cuotas, x.recargo,
           coalesce(sum(round((d.cantidad - d.cantidad_devuelta) * d.precio_final, 2)), 0) as total,
           coalesce(sum((d.cantidad - d.cantidad_devuelta) * coalesce(d.costo_unitario, 0)), 0) as costo,
           count(d.id) as items
    from public.ventas x
    left join public.venta_detalle d on d.venta_id = x.id
    where x.negocio_id = v_neg and x.estado = 'COMPLETADA'
      and x.fecha >= p_desde and x.fecha < p_hasta
      and (p_sucursal is null or x.sucursal_id = p_sucursal)
    group by x.id
  ),
  pg as (   -- pagos (abonos) del período con su ganancia proporcional
    select a.id, a.folio, a.fecha, a.monto, a.metodo_pago, a.cliente_id, a.usuario_id,
           coalesce((
             select sum(ap.monto * (1 - case when vt.t > 0 then least(1, vt.c / vt.t) else 0 end))
             from public.abono_aplicaciones ap
             cross join lateral (
               select sum(round(d.cantidad * d.precio_final, 2)) t, sum(d.cantidad * coalesce(d.costo_unitario, 0)) c
               from public.venta_detalle d where d.venta_id = ap.venta_id) vt
             where ap.abono_id = a.id), 0) as ganancia,
           (select coalesce(jsonb_agg(jsonb_build_object('venta', vv.folio, 'monto', ap.monto,
                     'saldo_venta', vv.saldo_pendiente, 'total_venta', vv.total)), '[]'::jsonb)
            from public.abono_aplicaciones ap join public.ventas vv on vv.id = ap.venta_id
            where ap.abono_id = a.id) as aplicado
    from public.abonos a
    where a.negocio_id = v_neg and a.estado = 'REGISTRADO'
      and a.fecha >= p_desde and a.fecha < p_hasta
      and (p_sucursal is null or a.sucursal_id is null or a.sucursal_id = p_sucursal)
  ),
  lineas as (
    select d.producto_id, d.descripcion, x.tipo_pago,
           (d.cantidad - d.cantidad_devuelta) as cant, round((d.cantidad - d.cantidad_devuelta) * d.precio_final, 2) as total
    from v x join public.venta_detalle d on d.venta_id = x.id
  )
  select jsonb_build_object(
    'contado', jsonb_build_object(
        'total', coalesce((select sum(total) from v where tipo_pago <> 'CREDITO'), 0),
        'cantidad', (select count(*) from v where tipo_pago <> 'CREDITO'),
        'costo', coalesce((select sum(costo) from v where tipo_pago <> 'CREDITO'), 0),
        'cuotas_total', coalesce((select sum(total) from v where tipo_pago = 'CUOTAS'), 0),
        'recargos', coalesce((select sum(recargo) from v where tipo_pago = 'CUOTAS'), 0)),
    'credito', jsonb_build_object(
        'total', coalesce((select sum(total) from v where tipo_pago = 'CREDITO'), 0),
        'cantidad', (select count(*) from v where tipo_pago = 'CREDITO'),
        'costo', coalesce((select sum(costo) from v where tipo_pago = 'CREDITO'), 0)),
    'pagos', jsonb_build_object(
        'total', coalesce((select sum(monto) from pg), 0),
        'cantidad', (select count(*) from pg),
        'ganancia', coalesce((select sum(ganancia) from pg), 0)),
    'saldo_pendiente', jsonb_build_object(
        'total', coalesce((select sum(saldo) from public.cuentas_credito where negocio_id = v_neg), 0),
        'clientes', (select count(*) from public.cuentas_credito where negocio_id = v_neg and saldo > 0)),
    'gastos', coalesce((select sum(monto) from public.gastos
                        where negocio_id = v_neg and estado = 'REGISTRADO'
                          and fecha >= (p_desde at time zone v_tz)::date
                          and fecha < (p_hasta at time zone v_tz)::date
                          and (p_sucursal is null or sucursal_id is null or sucursal_id = p_sucursal)), 0),
    'por_dia', coalesce((
        select jsonb_agg(jsonb_build_object('dia', dia, 'contado', contado, 'credito', credito, 'pagos', pagos) order by dia)
        from (
          select dia, sum(contado) contado, sum(credito) credito, sum(pagos) pagos from (
            select ((fecha at time zone v_tz) + make_interval(mins => p_desfase_min))::date as dia,
                   case when tipo_pago <> 'CREDITO' then total else 0 end contado,
                   case when tipo_pago = 'CREDITO' then total else 0 end credito, 0 pagos
            from v
            union all
            select ((fecha at time zone v_tz) + make_interval(mins => p_desfase_min))::date, 0, 0, monto from pg
          ) u group by dia
        ) z), '[]'::jsonb),
    'top_productos', coalesce((
        select jsonb_agg(t order by (t->>'total')::numeric desc) from (
          select jsonb_build_object('producto', max(descripcion), 'cantidad', sum(cant),
                   'total', sum(total),
                   'total_contado', sum(total) filter (where tipo_pago <> 'CREDITO'),
                   'total_credito', sum(total) filter (where tipo_pago = 'CREDITO')) t
          from lineas group by producto_id order by sum(total) desc limit 15) q), '[]'::jsonb),
    'ventas', coalesce((
        select jsonb_agg(jsonb_build_object('id', x.id, 'folio', x.folio, 'fecha', x.fecha, 'tipo_pago', x.tipo_pago,
                 'cliente', c.nombre, 'vendedor', u.nombre, 'items', x.items, 'total', x.total, 'costo', round(x.costo, 2),
                 'saldo_pendiente', x.saldo_pendiente, 'cuotas', x.cuotas) order by x.fecha desc)
        from (select * from v order by fecha desc limit 1000) x
        join public.clientes c on c.id = x.cliente_id
        left join public.usuarios u on u.id = x.usuario_id), '[]'::jsonb),
    'lista_pagos', coalesce((
        select jsonb_agg(jsonb_build_object('folio', p.folio, 'fecha', p.fecha, 'cliente', c.nombre, 'monto', p.monto,
                 'metodo_pago', p.metodo_pago, 'recibido_por', u.nombre, 'ganancia', round(p.ganancia, 2),
                 'aplicado', p.aplicado) order by p.fecha desc)
        from pg p join public.clientes c on c.id = p.cliente_id left join public.usuarios u on u.id = p.usuario_id), '[]'::jsonb)
  ) into v_res;
  return v_res;
end $$;

revoke execute on function public.resumen_periodo(timestamptz, timestamptz, uuid, int) from public, anon;
grant execute on function public.resumen_periodo(timestamptz, timestamptz, uuid, int) to authenticated;

-- El respaldo por negocio ahora incluye envíos y gastos
create or replace function public.exportar_negocio()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_neg  uuid := public.exigir_permiso('config.respaldo');
  v_res  jsonb;
  v_tab  jsonb;
  t      text;
begin
  v_res := jsonb_build_object(
    'version', 2, 'generado', now(),
    'negocio', (select to_jsonb(n) - 'fel_config' from public.negocios n where n.id = v_neg));
  foreach t in array array[
    'sucursales','roles','rol_permisos','usuarios','usuario_sucursales','secuencias','categorias',
    'productos','historial_precios','clientes','proveedores','planes_cuotas','stock','movimientos',
    'traslados','traslado_detalle','compras','compra_detalle','cuentas_credito','ventas','venta_detalle',
    'abonos','abono_aplicaciones','devoluciones','cotizaciones','cotizacion_detalle',
    'envios','envio_detalle','categorias_gasto','gastos','auditoria']
  loop
    execute format('select coalesce(jsonb_agg(to_jsonb(x)), ''[]''::jsonb) from public.%I x where x.negocio_id = $1', t)
      into v_tab using v_neg;
    v_res := v_res || jsonb_build_object(t, v_tab);
  end loop;
  perform public.auditar(v_neg, 'exportar_negocio', null, null, null);
  return v_res;
end $$;

-- Detalle de una venta para el Resumen (no exige ventas.ver, solo reportes.ver)
create or replace function public.detalle_venta_reporte(p_venta uuid)
returns table (descripcion text, cantidad numeric, cantidad_devuelta numeric, precio_final numeric, costo_unitario numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('reportes.ver');
begin
  return query select d.descripcion, d.cantidad, d.cantidad_devuelta, d.precio_final, d.costo_unitario
  from public.venta_detalle d join public.ventas v on v.id = d.venta_id
  where d.venta_id = p_venta and v.negocio_id = v_neg order by d.descripcion;
end $$;
revoke execute on function public.detalle_venta_reporte(uuid) from public, anon;
grant execute on function public.detalle_venta_reporte(uuid) to authenticated;

-- Avisa a la API (PostgREST) que hay funciones nuevas
notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0012_inventario_config.sql
-- =====================================================================
-- 0012_inventario_config.sql — Configuración e indicadores del Inventario
-- (lo que tenía inventario.html del sistema anterior)
--
--  * Umbral general de "Bajo Stock" por negocio (antes se guardaba solo en
--    el navegador). Cada producto puede tener su propio mínimo; si es 0
--    se usa el umbral general.
--  * Inversión por producto (stock × costo promedio) para quien ve costos.
--  * "Lotes disponibles": de qué ingresos viene la existencia actual,
--    con el criterio PEPS/FIFO del sistema anterior (lo más antiguo sale primero).
-- =====================================================================

alter table public.negocios add column if not exists stock_minimo_general numeric(14,3) not null default 5
  check (stock_minimo_general >= 0);

-- Umbral general del negocio
create or replace function public.configurar_stock_minimo(p_general numeric)
returns numeric language plpgsql security definer set search_path = public as $$
declare v_neg uuid := public.mi_negocio();
begin
  if v_neg is null or not (public.tengo_permiso('inventario.ajustar') or public.tengo_permiso('config.editar')) then
    raise exception 'No tienes permiso para cambiar el umbral de stock' using errcode = '42501';
  end if;
  if p_general is null or p_general < 0 then raise exception 'El umbral debe ser un número mayor o igual a 0'; end if;
  update public.negocios set stock_minimo_general = round(p_general, 3) where id = v_neg;
  return round(p_general, 3);
end $$;

-- Mínimo propio de un producto (0 = usar el umbral general)
create or replace function public.definir_stock_minimo(p_producto uuid, p_minimo numeric)
returns void language plpgsql security definer set search_path = public as $$
declare v_neg uuid := public.mi_negocio();
begin
  if v_neg is null or not (public.tengo_permiso('inventario.ajustar') or public.tengo_permiso('productos.editar')) then
    raise exception 'No tienes permiso para cambiar el stock mínimo' using errcode = '42501';
  end if;
  if p_minimo is null or p_minimo < 0 then raise exception 'El mínimo debe ser mayor o igual a 0'; end if;
  update public.productos set stock_minimo = round(p_minimo, 3) where id = p_producto and negocio_id = v_neg;
  if not found then raise exception 'Producto no encontrado'; end if;
end $$;

-- Costos para calcular la inversión (solo con permiso de ver costos)
create or replace function public.costos_inventario()
returns table (producto_id uuid, costo_promedio numeric, ultimo_costo numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('inventario.ver_costos');
begin
  return query select p.id, p.costo_promedio, p.ultimo_costo from public.productos p where p.negocio_id = v_neg;
end $$;

-- Lotes disponibles de un producto en una sucursal (PEPS/FIFO)
create or replace function public.lotes_disponibles(p_producto uuid, p_sucursal uuid)
returns table (fecha timestamptz, documento text, proveedor text, cantidad_ingresada numeric,
               restante numeric, costo_unitario numeric, inversion numeric)
language plpgsql stable security definer set search_path = public as $$
declare
  v_neg    uuid := public.exigir_permiso('inventario.ver');
  v_costos boolean := public.tengo_permiso('inventario.ver_costos');
  v_stock  numeric;
  v_prom   numeric;
begin
  if not public.puedo_sucursal(p_sucursal) then raise exception 'Sin acceso a esa sucursal' using errcode = '42501'; end if;
  select coalesce((select s.cantidad from public.stock s where s.sucursal_id = p_sucursal and s.producto_id = p_producto), 0),
         p.costo_promedio
    into v_stock, v_prom
  from public.productos p where p.id = p_producto and p.negocio_id = v_neg;
  if not found then raise exception 'Producto no encontrado'; end if;

  return query
  with ing as (
    select c.fecha, c.folio || coalesce(' · Doc. ' || c.numero_documento, '') as doc, pr.nombre as prov,
           d.cantidad, d.costo_unitario,
           sum(d.cantidad) over (order by c.fecha desc, d.id rows unbounded preceding) as acum
    from public.compra_detalle d
    join public.compras c on c.id = d.compra_id
    left join public.proveedores pr on pr.id = c.proveedor_id
    where d.producto_id = p_producto and c.sucursal_id = p_sucursal and c.estado = 'REGISTRADA'
  ),
  lotes as (
    -- la existencia actual corresponde a los ingresos más recientes
    select i.fecha, i.doc, i.prov, i.cantidad,
           greatest(0, least(i.cantidad, v_stock - (i.acum - i.cantidad))) as rest, i.costo_unitario
    from ing i
  ),
  sin_ingreso as (
    select greatest(0, v_stock - coalesce((select sum(cantidad) from ing), 0)) as rest
  )
  select null::timestamptz, 'Inventario inicial / traslados'::text, null::text, null::numeric, x.rest,
         case when v_costos then v_prom end, case when v_costos then round(x.rest * v_prom, 2) end
  from sin_ingreso x where x.rest > 0
  union all
  select l.fecha, l.doc, l.prov, l.cantidad, l.rest,
         case when v_costos then l.costo_unitario end, case when v_costos then round(l.rest * l.costo_unitario, 2) end
  from lotes l where l.rest > 0
  order by 1 nulls first;
end $$;

revoke execute on function public.configurar_stock_minimo(numeric) from public, anon;
revoke execute on function public.definir_stock_minimo(uuid, numeric) from public, anon;
revoke execute on function public.costos_inventario() from public, anon;
revoke execute on function public.lotes_disponibles(uuid, uuid) from public, anon;
grant execute on function public.configurar_stock_minimo(numeric) to authenticated;
grant execute on function public.definir_stock_minimo(uuid, numeric) to authenticated;
grant execute on function public.costos_inventario() to authenticated;
grant execute on function public.lotes_disponibles(uuid, uuid) to authenticated;

-- Avisa a la API (PostgREST) que hay funciones nuevas
notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0013_envios_tarjetas.sql
-- =====================================================================
-- 0013_envios_tarjetas.sql — Ajustes de Envíos para igualar el sistema anterior
--
--  * Las ventas del período se muestran TODAS como tarjetas, con su estado:
--    disponible, envío parcial, envío completado o envío cancelado.
--  * "Entregado en mostrador": la línea se entrega completa en el local; no
--    va en la nota de envío ni suma al total del envío. Si TODO lo elegido
--    se entregó en mostrador, el registro queda directamente ENTREGADO.
--  * La lista de envíos devuelve marca, email y el total sin lo de mostrador.
-- =====================================================================

drop function if exists public.ventas_para_envio(timestamptz, timestamptz, uuid);
create function public.ventas_para_envio(p_desde timestamptz, p_hasta timestamptz, p_sucursal uuid default null)
returns table (venta_id uuid, folio text, fecha timestamptz, cliente_id uuid, cliente text, telefono text,
               direccion text, total numeric, tipo_pago text, num_items bigint,
               lineas_pendientes bigint, lineas_parciales bigint, lineas_completas bigint,
               envios_activos bigint, envios_entregados bigint, envios_cancelados bigint)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('envios.gestionar');
begin
  return query
  with v as (
    select x.* from public.ventas x
    where x.negocio_id = v_neg and x.estado = 'COMPLETADA'
      and x.fecha >= p_desde and x.fecha < p_hasta
      and (p_sucursal is null or x.sucursal_id = p_sucursal)
    order by x.fecha desc
    limit 300
  ),
  l as (
    select d.venta_id, d.cantidad - d.cantidad_devuelta as neto, public._disponible_envio(d.id) as disp
    from public.venta_detalle d where d.venta_id in (select id from v)
  )
  select v.id, v.folio, v.fecha, c.id, c.nombre, c.telefono, c.direccion, v.total, v.tipo_pago,
         (select count(*) from l where l.venta_id = v.id),
         (select count(*) from l where l.venta_id = v.id and l.disp > 0 and l.disp >= l.neto),
         (select count(*) from l where l.venta_id = v.id and l.disp > 0 and l.disp < l.neto),
         (select count(*) from l where l.venta_id = v.id and l.disp <= 0),
         (select count(*) from public.envios e where e.venta_id = v.id and e.estado in ('PENDIENTE','EN_CAMINO')),
         (select count(*) from public.envios e where e.venta_id = v.id and e.estado = 'ENTREGADO'),
         (select count(*) from public.envios e where e.venta_id = v.id and e.estado = 'CANCELADO')
  from v join public.clientes c on c.id = v.cliente_id
  order by v.fecha desc;
end $$;

drop function if exists public.venta_para_envio(uuid);
create function public.venta_para_envio(p_venta uuid)
returns table (venta_detalle_id uuid, producto_id uuid, descripcion text, marca text, cantidad_vendida numeric,
               cantidad_devuelta numeric, cantidad_enviada numeric, cantidad_mostrador numeric,
               disponible numeric, precio_final numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('envios.ver');
begin
  return query
  select d.id, d.producto_id, d.descripcion, p.marca, d.cantidad, d.cantidad_devuelta,
         coalesce((select sum(ed.cantidad) from public.envio_detalle ed join public.envios e on e.id = ed.envio_id
                   where ed.venta_detalle_id = d.id and e.estado <> 'CANCELADO' and not ed.entregado_mostrador), 0),
         coalesce((select sum(ed.cantidad) from public.envio_detalle ed join public.envios e on e.id = ed.envio_id
                   where ed.venta_detalle_id = d.id and e.estado <> 'CANCELADO' and ed.entregado_mostrador), 0),
         public._disponible_envio(d.id), d.precio_final
  from public.venta_detalle d
  join public.ventas v on v.id = d.venta_id
  left join public.productos p on p.id = d.producto_id
  where d.venta_id = p_venta and v.negocio_id = v_neg
  order by d.descripcion;
end $$;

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
  v_most  boolean;
  v_n     int := 0;
  v_nenv  int := 0;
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
    v_most := coalesce((e->>'mostrador')::boolean, false);
    select * into d from public.venta_detalle where id = (e->>'venta_detalle_id')::uuid and venta_id = v.id for update;
    if not found then raise exception 'Producto no pertenece a la venta'; end if;
    v_disp := public._disponible_envio(d.id);
    if v_cant > v_disp then
      raise exception 'De "%" solo quedan % por enviar', d.descripcion, trim(to_char(v_disp, 'FM999999990.###'));
    end if;
    insert into public.envio_detalle (envio_id, negocio_id, venta_detalle_id, producto_id, descripcion, cantidad,
                                      precio_final, entregado_mostrador)
    values (v_id, v_neg, d.id, d.producto_id, d.descripcion, v_cant, d.precio_final, v_most);
    v_n := v_n + 1;
    if not v_most then v_nenv := v_nenv + 1; end if;
  end loop;
  if v_n = 0 then raise exception 'Indica la cantidad a enviar de al menos un producto'; end if;

  -- Todo se entregó en el local: queda registrado como entregado
  if v_nenv = 0 then
    update public.envios set estado = 'ENTREGADO', fecha_envio = now(), fecha_entrega = now(), entregado_por = auth.uid(),
           firma_recibido = true, observaciones_entrega = 'Entregado en mostrador', costo_envio = 0
    where id = v_id;
  end if;

  return jsonb_build_object('id', v_id, 'folio', v_folio, 'solo_mostrador', v_nenv = 0);
end $$;

drop function if exists public.lista_envios(timestamptz, timestamptz, text, boolean);
create function public.lista_envios(p_desde timestamptz default null, p_hasta timestamptz default null,
                                    p_estado text default null, p_solo_mios boolean default false)
returns table (id uuid, folio text, venta_id uuid, venta text, estado text, vehiculo text, costo_envio numeric,
               cliente text, telefono text, email text, direccion text, observaciones text, created_at timestamptz,
               fecha_envio timestamptz, fecha_entrega timestamptz, foto_path text, firma_recibido boolean,
               observaciones_entrega text, motivo_cancelacion text, creado_por text, repartidor text,
               productos jsonb, total numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('envios.ver');
begin
  return query
  select e.id, e.folio, e.venta_id, v.folio, e.estado, e.vehiculo, e.costo_envio, c.nombre,
         coalesce(e.telefono_contacto, c.telefono), c.email, coalesce(e.direccion_entrega, c.direccion), e.observaciones,
         e.created_at, e.fecha_envio, e.fecha_entrega, e.foto_path, e.firma_recibido, e.observaciones_entrega,
         e.motivo_cancelacion, uc.nombre, ur.nombre,
         (select coalesce(jsonb_agg(jsonb_build_object('descripcion', d.descripcion, 'marca', p.marca, 'cantidad', d.cantidad,
                   'precio_final', d.precio_final, 'subtotal', round(d.cantidad * d.precio_final, 2),
                   'mostrador', d.entregado_mostrador) order by d.entregado_mostrador, d.descripcion), '[]'::jsonb)
          from public.envio_detalle d left join public.productos p on p.id = d.producto_id where d.envio_id = e.id),
         (select coalesce(sum(round(d.cantidad * d.precio_final, 2)), 0) from public.envio_detalle d
          where d.envio_id = e.id and not d.entregado_mostrador) + e.costo_envio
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

revoke execute on function public.ventas_para_envio(timestamptz, timestamptz, uuid) from public, anon;
revoke execute on function public.venta_para_envio(uuid) from public, anon;
revoke execute on function public.lista_envios(timestamptz, timestamptz, text, boolean) from public, anon;
grant execute on function public.ventas_para_envio(timestamptz, timestamptz, uuid) to authenticated;
grant execute on function public.venta_para_envio(uuid) to authenticated;
grant execute on function public.lista_envios(timestamptz, timestamptz, text, boolean) to authenticated;

-- ---------------------------------------------------------------------
-- Inventario: la inversión por producto se calcula con los mismos lotes
-- (PEPS) que muestra el detalle, para que ambas cifras coincidan.
-- ---------------------------------------------------------------------
drop function if exists public.costos_inventario();
create function public.costos_inventario(p_sucursal uuid default null)
returns table (producto_id uuid, costo_promedio numeric, inversion numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('inventario.ver_costos');
begin
  if p_sucursal is not null and not public.puedo_sucursal(p_sucursal) then
    raise exception 'Sin acceso a esa sucursal' using errcode = '42501';
  end if;
  return query
  with st as (
    select s.sucursal_id, s.producto_id, greatest(s.cantidad, 0) as cant
    from public.stock s
    where s.negocio_id = v_neg and (p_sucursal is null or s.sucursal_id = p_sucursal)
  ),
  ing as (
    select c.sucursal_id, d.producto_id, d.cantidad, d.costo_unitario,
           sum(d.cantidad) over (partition by c.sucursal_id, d.producto_id order by c.fecha desc, d.id rows unbounded preceding) as acum
    from public.compra_detalle d
    join public.compras c on c.id = d.compra_id
    where c.negocio_id = v_neg and c.estado = 'REGISTRADA' and (p_sucursal is null or c.sucursal_id = p_sucursal)
  ),
  por_lote as (
    select i.sucursal_id, i.producto_id,
           sum(greatest(0, least(i.cantidad, st.cant - (i.acum - i.cantidad))) * i.costo_unitario) as inv,
           sum(i.cantidad) as comprado
    from ing i join st on st.sucursal_id = i.sucursal_id and st.producto_id = i.producto_id
    group by i.sucursal_id, i.producto_id
  )
  select p.id, p.costo_promedio,
         round(coalesce(sum(coalesce(l.inv, 0) + greatest(0, st.cant - coalesce(l.comprado, 0)) * p.costo_promedio), 0), 2)
  from public.productos p
  left join st on st.producto_id = p.id
  left join por_lote l on l.sucursal_id = st.sucursal_id and l.producto_id = p.id
  where p.negocio_id = v_neg
  group by p.id, p.costo_promedio;
end $$;
revoke execute on function public.costos_inventario(uuid) from public, anon;
grant execute on function public.costos_inventario(uuid) to authenticated;

-- Avisa a la API (PostgREST) que hay funciones nuevas
notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0014_fotos_entrega.sql
-- =====================================================================
-- 0014_fotos_entrega.sql — Fotos de comprobante de entrega
--
--  * Las fotos se comprimen en el navegador antes de subirlas (≈100–250 KB),
--    así que el depósito "entregas" ahora acepta como máximo 1 MB por foto.
--  * Si la entrega no se pudo guardar, el sistema borra la foto que acababa
--    de subir (para no dejar archivos huérfanos ocupando espacio).
-- =====================================================================
do $$
begin
  if exists (select 1 from information_schema.schemata where schema_name = 'storage') then
    insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    values ('entregas', 'entregas', false, 1048576, array['image/jpeg','image/webp'])
    on conflict (id) do update set public = false, file_size_limit = 1048576,
                                   allowed_mime_types = array['image/jpeg','image/webp'];

    drop policy if exists "entregas: ver" on storage.objects;
    drop policy if exists "entregas: subir" on storage.objects;
    drop policy if exists "entregas: borrar huerfana" on storage.objects;
    create policy "entregas: ver" on storage.objects for select to authenticated
      using (bucket_id = 'entregas' and (storage.foldername(name))[1] = public.mi_negocio()::text
             and public.tengo_permiso('envios.ver'));
    create policy "entregas: subir" on storage.objects for insert to authenticated
      with check (bucket_id = 'entregas' and (storage.foldername(name))[1] = public.mi_negocio()::text
                  and public.tengo_permiso('envios.entregar'));
    -- solo puede borrar quien la subió, y solo si ningún envío la usa
    create policy "entregas: borrar huerfana" on storage.objects for delete to authenticated
      using (bucket_id = 'entregas' and (storage.foldername(name))[1] = public.mi_negocio()::text
             and owner_id = auth.uid()::text
             and not exists (select 1 from public.envios e where e.foto_path = storage.objects.name));
  end if;
end $$;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0015_orden_lineas.sql
-- =====================================================================
-- 0015_orden_lineas.sql — Orden estable de las líneas de cada ingreso
--
-- Cuando un mismo ingreso trae el mismo producto en varias líneas con
-- distinto costo, los lotes (PEPS) necesitan saber cuál se registró primero.
-- "linea" es un número que crece con cada línea guardada.
-- =====================================================================
alter table public.compra_detalle add column if not exists linea bigserial;
create index if not exists compra_detalle_prod_linea on public.compra_detalle (producto_id, linea);

create or replace function public.lotes_disponibles(p_producto uuid, p_sucursal uuid)
returns table (fecha timestamptz, documento text, proveedor text, cantidad_ingresada numeric,
               restante numeric, costo_unitario numeric, inversion numeric)
language plpgsql stable security definer set search_path = public as $$
declare
  v_neg    uuid := public.exigir_permiso('inventario.ver');
  v_costos boolean := public.tengo_permiso('inventario.ver_costos');
  v_stock  numeric;
  v_prom   numeric;
begin
  if not public.puedo_sucursal(p_sucursal) then raise exception 'Sin acceso a esa sucursal' using errcode = '42501'; end if;
  select coalesce((select s.cantidad from public.stock s where s.sucursal_id = p_sucursal and s.producto_id = p_producto), 0),
         p.costo_promedio
    into v_stock, v_prom
  from public.productos p where p.id = p_producto and p.negocio_id = v_neg;
  if not found then raise exception 'Producto no encontrado'; end if;

  return query
  with ing as (
    select c.fecha, c.folio || coalesce(' · Doc. ' || c.numero_documento, '') as doc, pr.nombre as prov,
           d.cantidad, d.costo_unitario,
           sum(d.cantidad) over (order by c.fecha desc, d.linea desc rows unbounded preceding) as acum
    from public.compra_detalle d
    join public.compras c on c.id = d.compra_id
    left join public.proveedores pr on pr.id = c.proveedor_id
    where d.producto_id = p_producto and c.sucursal_id = p_sucursal and c.estado = 'REGISTRADA'
  ),
  lotes as (
    -- la existencia actual corresponde a los ingresos más recientes
    select i.fecha, i.doc, i.prov, i.cantidad,
           greatest(0, least(i.cantidad, v_stock - (i.acum - i.cantidad))) as rest, i.costo_unitario
    from ing i
  ),
  sin_ingreso as (
    select greatest(0, v_stock - coalesce((select sum(cantidad) from ing), 0)) as rest
  )
  select null::timestamptz, 'Inventario inicial / traslados'::text, null::text, null::numeric, x.rest,
         case when v_costos then v_prom end, case when v_costos then round(x.rest * v_prom, 2) end
  from sin_ingreso x where x.rest > 0
  union all
  select l.fecha, l.doc, l.prov, l.cantidad, l.rest,
         case when v_costos then l.costo_unitario end, case when v_costos then round(l.rest * l.costo_unitario, 2) end
  from lotes l where l.rest > 0
  order by 1 nulls first;
end $$;


create or replace function public.costos_inventario(p_sucursal uuid default null)
returns table (producto_id uuid, costo_promedio numeric, inversion numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('inventario.ver_costos');
begin
  if p_sucursal is not null and not public.puedo_sucursal(p_sucursal) then
    raise exception 'Sin acceso a esa sucursal' using errcode = '42501';
  end if;
  return query
  with st as (
    select s.sucursal_id, s.producto_id, greatest(s.cantidad, 0) as cant
    from public.stock s
    where s.negocio_id = v_neg and (p_sucursal is null or s.sucursal_id = p_sucursal)
  ),
  ing as (
    select c.sucursal_id, d.producto_id, d.cantidad, d.costo_unitario,
           sum(d.cantidad) over (partition by c.sucursal_id, d.producto_id order by c.fecha desc, d.linea desc rows unbounded preceding) as acum
    from public.compra_detalle d
    join public.compras c on c.id = d.compra_id
    where c.negocio_id = v_neg and c.estado = 'REGISTRADA' and (p_sucursal is null or c.sucursal_id = p_sucursal)
  ),
  por_lote as (
    select i.sucursal_id, i.producto_id,
           sum(greatest(0, least(i.cantidad, st.cant - (i.acum - i.cantidad))) * i.costo_unitario) as inv,
           sum(i.cantidad) as comprado
    from ing i join st on st.sucursal_id = i.sucursal_id and st.producto_id = i.producto_id
    group by i.sucursal_id, i.producto_id
  )
  select p.id, p.costo_promedio,
         round(coalesce(sum(coalesce(l.inv, 0) + greatest(0, st.cant - coalesce(l.comprado, 0)) * p.costo_promedio), 0), 2)
  from public.productos p
  left join st on st.producto_id = p.id
  left join por_lote l on l.sucursal_id = st.sucursal_id and l.producto_id = p.id
  where p.negocio_id = v_neg
  group by p.id, p.costo_promedio;
end $$;

revoke execute on function public.lotes_disponibles(uuid, uuid) from public, anon;
grant execute on function public.lotes_disponibles(uuid, uuid) to authenticated;
revoke execute on function public.costos_inventario(uuid) from public, anon;
grant execute on function public.costos_inventario(uuid) to authenticated;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0016_catalogo_conteo.sql
-- =====================================================================
-- 0016_catalogo_conteo.sql — Detectar registros borrados en el catálogo local
--
-- El navegador guarda productos y clientes y solo descarga los cambios.
-- Si se borran registros directamente en la base (por ejemplo con
-- LIMPIAR_NEGOCIO.sql), el navegador no se entera. Con este conteo el
-- navegador compara y, si no coincide, vuelve a descargar todo.
-- =====================================================================
create or replace function public.catalogo_conteo()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.mi_negocio();
begin
  if v_neg is null then raise exception 'Sesión no válida' using errcode = '42501'; end if;
  return jsonb_build_object(
    'productos', case when public.tengo_permiso('productos.ver') then (select count(*) from public.productos where negocio_id = v_neg) end,
    'clientes',  case when public.tengo_permiso('clientes.ver')  then (select count(*) from public.clientes  where negocio_id = v_neg) end);
end $$;
revoke execute on function public.catalogo_conteo() from public, anon;
grant execute on function public.catalogo_conteo() to authenticated;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0017_resumen_compatible.sql
-- =====================================================================
-- 0017_resumen_compatible.sql — Resumen calculado igual que el sistema anterior
--
--  * Inversión: el costo de cada producto vendido se toma de los ingresos
--    más antiguos (PEPS desde el primer lote, igual que resumen.html).
--    Se cuentan las ventas de contado y de crédito del período.
--  * Ganancia neta: (contado − inversión del contado) + ganancia de los pagos;
--    cada pago gana  monto − inversión de su venta × (monto / total de la venta).
--  * N° transacciones: líneas vendidas (productos), como en el sistema anterior.
--  * Saldo pendiente: de las ventas a crédito del período, menos los pagos del período.
--    (El saldo actual de todas las cuentas sigue disponible como "saldo_actual".)
-- =====================================================================

-- Costo de vender p_cant unidades según los ingresos más antiguos del producto
create or replace function public._costo_resumen(p_negocio uuid, p_producto uuid, p_cant numeric)
returns numeric language sql stable security definer set search_path = public as $$
  select coalesce(sum(greatest(0, least(l.cantidad, p_cant - (l.acum - l.cantidad))) * l.costo_unitario), 0)
  from (select d.cantidad, d.costo_unitario,
               sum(d.cantidad) over (order by c.fecha, d.linea rows unbounded preceding) as acum
        from public.compra_detalle d
        join public.compras c on c.id = d.compra_id
        where c.negocio_id = p_negocio and d.producto_id = p_producto and c.estado = 'REGISTRADA'
          and d.cantidad > 0 and d.costo_unitario > 0) l
$$;
revoke execute on function public._costo_resumen(uuid, uuid, numeric) from public, anon, authenticated;

create or replace function public.resumen_periodo(
  p_desde timestamptz, p_hasta timestamptz, p_sucursal uuid default null, p_desfase_min int default 0)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_permiso('reportes.ver');
  v_tz  text := (select zona_horaria from public.negocios where id = v_neg);
  v_res jsonb;
begin
  with v as (
    select x.id, x.folio, x.fecha, x.tipo_pago, x.cliente_id, x.usuario_id, x.saldo_pendiente, x.cuotas, x.recargo,
           coalesce(sum(round((d.cantidad - d.cantidad_devuelta) * d.precio_final, 2)), 0) as total,
           coalesce(sum(public._costo_resumen(x.negocio_id, d.producto_id, d.cantidad - d.cantidad_devuelta)), 0) as costo,
           count(d.id) as items
    from public.ventas x
    left join public.venta_detalle d on d.venta_id = x.id
    where x.negocio_id = v_neg and x.estado = 'COMPLETADA'
      and x.fecha >= p_desde and x.fecha < p_hasta
      and (p_sucursal is null or x.sucursal_id = p_sucursal)
    group by x.id
  ),
  pg as (   -- pagos (abonos) del período con su ganancia proporcional
    select a.id, a.folio, a.fecha, a.monto, a.metodo_pago, a.cliente_id, a.usuario_id,
           coalesce((
             select sum(ap.monto - case when vt.t > 0 then vt.c * (ap.monto / vt.t) else 0 end)
             from public.abono_aplicaciones ap
             cross join lateral (
               select sum(round((d.cantidad - d.cantidad_devuelta) * d.precio_final, 2)) t,
                      sum(public._costo_resumen(a.negocio_id, d.producto_id, d.cantidad - d.cantidad_devuelta)) c
               from public.venta_detalle d where d.venta_id = ap.venta_id) vt
             where ap.abono_id = a.id), 0) as ganancia,
           (select coalesce(jsonb_agg(jsonb_build_object('venta', vv.folio, 'monto', ap.monto,
                     'saldo_venta', vv.saldo_pendiente, 'total_venta', vv.total)), '[]'::jsonb)
            from public.abono_aplicaciones ap join public.ventas vv on vv.id = ap.venta_id
            where ap.abono_id = a.id) as aplicado
    from public.abonos a
    where a.negocio_id = v_neg and a.estado = 'REGISTRADO'
      and a.fecha >= p_desde and a.fecha < p_hasta
      and (p_sucursal is null or a.sucursal_id is null or a.sucursal_id = p_sucursal)
  ),
  lineas as (
    select d.producto_id, d.descripcion, x.tipo_pago,
           (d.cantidad - d.cantidad_devuelta) as cant, round((d.cantidad - d.cantidad_devuelta) * d.precio_final, 2) as total
    from v x join public.venta_detalle d on d.venta_id = x.id
  )
  select jsonb_build_object(
    'contado', jsonb_build_object(
        'total', coalesce((select sum(total) from v where tipo_pago <> 'CREDITO'), 0),
        'cantidad', (select count(*) from v where tipo_pago <> 'CREDITO'),
        'costo', coalesce((select sum(costo) from v where tipo_pago <> 'CREDITO'), 0),
        'cuotas_total', coalesce((select sum(total) from v where tipo_pago = 'CUOTAS'), 0),
        'recargos', coalesce((select sum(recargo) from v where tipo_pago = 'CUOTAS'), 0)),
    'credito', jsonb_build_object(
        'total', coalesce((select sum(total) from v where tipo_pago = 'CREDITO'), 0),
        'cantidad', (select count(*) from v where tipo_pago = 'CREDITO'),
        'costo', coalesce((select sum(costo) from v where tipo_pago = 'CREDITO'), 0)),
    'pagos', jsonb_build_object(
        'total', coalesce((select sum(monto) from pg), 0),
        'cantidad', (select count(*) from pg),
        'ganancia', coalesce((select sum(ganancia) from pg), 0)),
    -- Igual que el sistema anterior: lo que quedó por cobrar de las ventas a crédito
    -- DEL PERÍODO, restando los pagos recibidos EN EL PERÍODO.
    'saldo_pendiente', (
        select jsonb_build_object('total', coalesce(sum(s.saldo), 0), 'clientes', count(distinct s.cliente_id) filter (where s.saldo > 0))
        from (select x.cliente_id,
                     greatest(0, x.total - coalesce((select sum(ap.monto) from public.abono_aplicaciones ap
                                                     join pg on pg.id = ap.abono_id where ap.venta_id = x.id), 0)) as saldo
              from v x where x.tipo_pago = 'CREDITO') s),
    'saldo_actual', jsonb_build_object(
        'total', coalesce((select sum(saldo) from public.cuentas_credito where negocio_id = v_neg), 0),
        'clientes', (select count(*) from public.cuentas_credito where negocio_id = v_neg and saldo > 0)),
    'lineas', (select count(*) from lineas),
    'gastos', coalesce((select sum(monto) from public.gastos
                        where negocio_id = v_neg and estado = 'REGISTRADO'
                          and fecha >= (p_desde at time zone v_tz)::date
                          and fecha < (p_hasta at time zone v_tz)::date
                          and (p_sucursal is null or sucursal_id is null or sucursal_id = p_sucursal)), 0),
    'por_dia', coalesce((
        select jsonb_agg(jsonb_build_object('dia', dia, 'contado', contado, 'credito', credito, 'pagos', pagos) order by dia)
        from (
          select dia, sum(contado) contado, sum(credito) credito, sum(pagos) pagos from (
            select ((fecha at time zone v_tz) + make_interval(mins => p_desfase_min))::date as dia,
                   case when tipo_pago <> 'CREDITO' then total else 0 end contado,
                   case when tipo_pago = 'CREDITO' then total else 0 end credito, 0 pagos
            from v
            union all
            select ((fecha at time zone v_tz) + make_interval(mins => p_desfase_min))::date, 0, 0, monto from pg
          ) u group by dia
        ) z), '[]'::jsonb),
    'top_productos', coalesce((
        select jsonb_agg(t order by (t->>'total')::numeric desc) from (
          select jsonb_build_object('producto', max(descripcion), 'cantidad', sum(cant),
                   'total', sum(total),
                   'total_contado', sum(total) filter (where tipo_pago <> 'CREDITO'),
                   'total_credito', sum(total) filter (where tipo_pago = 'CREDITO')) t
          from lineas group by producto_id order by sum(total) desc limit 15) q), '[]'::jsonb),
    'ventas', coalesce((
        select jsonb_agg(jsonb_build_object('id', x.id, 'folio', x.folio, 'fecha', x.fecha, 'tipo_pago', x.tipo_pago,
                 'cliente', c.nombre, 'vendedor', u.nombre, 'items', x.items, 'total', x.total, 'costo', round(x.costo, 2),
                 'saldo_pendiente', x.saldo_pendiente, 'cuotas', x.cuotas) order by x.fecha desc)
        from (select * from v order by fecha desc limit 1000) x
        join public.clientes c on c.id = x.cliente_id
        left join public.usuarios u on u.id = x.usuario_id), '[]'::jsonb),
    'lista_pagos', coalesce((
        select jsonb_agg(jsonb_build_object('folio', p.folio, 'fecha', p.fecha, 'cliente', c.nombre, 'monto', p.monto,
                 'metodo_pago', p.metodo_pago, 'recibido_por', u.nombre, 'ganancia', round(p.ganancia, 2),
                 'aplicado', p.aplicado) order by p.fecha desc)
        from pg p join public.clientes c on c.id = p.cliente_id left join public.usuarios u on u.id = p.usuario_id), '[]'::jsonb)
  ) into v_res;
  return v_res;
end $$;

revoke execute on function public.resumen_periodo(timestamptz, timestamptz, uuid, int) from public, anon;
grant execute on function public.resumen_periodo(timestamptz, timestamptz, uuid, int) to authenticated;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0018_resumen_pagos_rango.sql
-- =====================================================================
-- 0018_resumen_pagos_rango.sql — Rango propio para los pagos en el Resumen
--
-- En "día contable" el sistema anterior tomaba las ventas desde la hora de
-- cierre del día inicial hasta la hora de cierre del día final, pero los
-- pagos por su FECHA (día siguiente al inicial hasta el día final).
-- p_pagos_desde / p_pagos_hasta permiten reproducir eso exactamente.
-- =====================================================================
drop function if exists public.resumen_periodo(timestamptz, timestamptz, uuid, int);

create or replace function public.resumen_periodo(
  p_desde timestamptz, p_hasta timestamptz, p_sucursal uuid default null, p_desfase_min int default 0,
  p_pagos_desde timestamptz default null, p_pagos_hasta timestamptz default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_permiso('reportes.ver');
  v_tz  text := (select zona_horaria from public.negocios where id = v_neg);
  v_res jsonb;
begin
  with v as (
    select x.id, x.folio, x.fecha, x.tipo_pago, x.cliente_id, x.usuario_id, x.saldo_pendiente, x.cuotas, x.recargo,
           coalesce(sum(round((d.cantidad - d.cantidad_devuelta) * d.precio_final, 2)), 0) as total,
           coalesce(sum(public._costo_resumen(x.negocio_id, d.producto_id, d.cantidad - d.cantidad_devuelta)), 0) as costo,
           count(d.id) as items
    from public.ventas x
    left join public.venta_detalle d on d.venta_id = x.id
    where x.negocio_id = v_neg and x.estado = 'COMPLETADA'
      and x.fecha >= p_desde and x.fecha < p_hasta
      and (p_sucursal is null or x.sucursal_id = p_sucursal)
    group by x.id
  ),
  pg as (   -- pagos (abonos) del período con su ganancia proporcional
    select a.id, a.folio, a.fecha, a.monto, a.metodo_pago, a.cliente_id, a.usuario_id,
           coalesce((
             select sum(ap.monto - case when vt.t > 0 then vt.c * (ap.monto / vt.t) else 0 end)
             from public.abono_aplicaciones ap
             cross join lateral (
               select sum(round((d.cantidad - d.cantidad_devuelta) * d.precio_final, 2)) t,
                      sum(public._costo_resumen(a.negocio_id, d.producto_id, d.cantidad - d.cantidad_devuelta)) c
               from public.venta_detalle d where d.venta_id = ap.venta_id) vt
             where ap.abono_id = a.id), 0) as ganancia,
           (select coalesce(jsonb_agg(jsonb_build_object('venta', vv.folio, 'monto', ap.monto,
                     'saldo_venta', vv.saldo_pendiente, 'total_venta', vv.total)), '[]'::jsonb)
            from public.abono_aplicaciones ap join public.ventas vv on vv.id = ap.venta_id
            where ap.abono_id = a.id) as aplicado
    from public.abonos a
    where a.negocio_id = v_neg and a.estado = 'REGISTRADO'
      and a.fecha >= coalesce(p_pagos_desde, p_desde) and a.fecha < coalesce(p_pagos_hasta, p_hasta)
      and (p_sucursal is null or a.sucursal_id is null or a.sucursal_id = p_sucursal)
  ),
  lineas as (
    select d.producto_id, d.descripcion, x.tipo_pago,
           (d.cantidad - d.cantidad_devuelta) as cant, round((d.cantidad - d.cantidad_devuelta) * d.precio_final, 2) as total
    from v x join public.venta_detalle d on d.venta_id = x.id
  )
  select jsonb_build_object(
    'contado', jsonb_build_object(
        'total', coalesce((select sum(total) from v where tipo_pago <> 'CREDITO'), 0),
        'cantidad', (select count(*) from v where tipo_pago <> 'CREDITO'),
        'costo', coalesce((select sum(costo) from v where tipo_pago <> 'CREDITO'), 0),
        'cuotas_total', coalesce((select sum(total) from v where tipo_pago = 'CUOTAS'), 0),
        'recargos', coalesce((select sum(recargo) from v where tipo_pago = 'CUOTAS'), 0)),
    'credito', jsonb_build_object(
        'total', coalesce((select sum(total) from v where tipo_pago = 'CREDITO'), 0),
        'cantidad', (select count(*) from v where tipo_pago = 'CREDITO'),
        'costo', coalesce((select sum(costo) from v where tipo_pago = 'CREDITO'), 0)),
    'pagos', jsonb_build_object(
        'total', coalesce((select sum(monto) from pg), 0),
        'cantidad', (select count(*) from pg),
        'ganancia', coalesce((select sum(ganancia) from pg), 0)),
    -- Igual que el sistema anterior: lo que quedó por cobrar de las ventas a crédito
    -- DEL PERÍODO, restando los pagos recibidos EN EL PERÍODO.
    'saldo_pendiente', (
        select jsonb_build_object('total', coalesce(sum(s.saldo), 0), 'clientes', count(distinct s.cliente_id) filter (where s.saldo > 0))
        from (select x.cliente_id,
                     greatest(0, x.total - coalesce((select sum(ap.monto) from public.abono_aplicaciones ap
                                                     join pg on pg.id = ap.abono_id where ap.venta_id = x.id), 0)) as saldo
              from v x where x.tipo_pago = 'CREDITO') s),
    'saldo_actual', jsonb_build_object(
        'total', coalesce((select sum(saldo) from public.cuentas_credito where negocio_id = v_neg), 0),
        'clientes', (select count(*) from public.cuentas_credito where negocio_id = v_neg and saldo > 0)),
    'lineas', (select count(*) from lineas),
    'gastos', coalesce((select sum(monto) from public.gastos
                        where negocio_id = v_neg and estado = 'REGISTRADO'
                          and fecha >= (p_desde at time zone v_tz)::date
                          and fecha < (p_hasta at time zone v_tz)::date
                          and (p_sucursal is null or sucursal_id is null or sucursal_id = p_sucursal)), 0),
    'por_dia', coalesce((
        select jsonb_agg(jsonb_build_object('dia', dia, 'contado', contado, 'credito', credito, 'pagos', pagos) order by dia)
        from (
          select dia, sum(contado) contado, sum(credito) credito, sum(pagos) pagos from (
            select ((fecha at time zone v_tz) + make_interval(mins => p_desfase_min))::date as dia,
                   case when tipo_pago <> 'CREDITO' then total else 0 end contado,
                   case when tipo_pago = 'CREDITO' then total else 0 end credito, 0 pagos
            from v
            union all
            select ((fecha at time zone v_tz) + make_interval(mins => p_desfase_min))::date, 0, 0, monto from pg
          ) u group by dia
        ) z), '[]'::jsonb),
    'top_productos', coalesce((
        select jsonb_agg(t order by (t->>'total')::numeric desc) from (
          select jsonb_build_object('producto', max(descripcion), 'cantidad', sum(cant),
                   'total', sum(total),
                   'total_contado', sum(total) filter (where tipo_pago <> 'CREDITO'),
                   'total_credito', sum(total) filter (where tipo_pago = 'CREDITO')) t
          from lineas group by producto_id order by sum(total) desc limit 15) q), '[]'::jsonb),
    'ventas', coalesce((
        select jsonb_agg(jsonb_build_object('id', x.id, 'folio', x.folio, 'fecha', x.fecha, 'tipo_pago', x.tipo_pago,
                 'cliente', c.nombre, 'vendedor', u.nombre, 'items', x.items, 'total', x.total, 'costo', round(x.costo, 2),
                 'saldo_pendiente', x.saldo_pendiente, 'cuotas', x.cuotas) order by x.fecha desc)
        from (select * from v order by fecha desc limit 1000) x
        join public.clientes c on c.id = x.cliente_id
        left join public.usuarios u on u.id = x.usuario_id), '[]'::jsonb),
    'lista_pagos', coalesce((
        select jsonb_agg(jsonb_build_object('folio', p.folio, 'fecha', p.fecha, 'cliente', c.nombre, 'monto', p.monto,
                 'metodo_pago', p.metodo_pago, 'recibido_por', u.nombre, 'ganancia', round(p.ganancia, 2),
                 'aplicado', p.aplicado) order by p.fecha desc)
        from pg p join public.clientes c on c.id = p.cliente_id left join public.usuarios u on u.id = p.usuario_id), '[]'::jsonb)
  ) into v_res;
  return v_res;
end $$;

revoke execute on function public.resumen_periodo(timestamptz, timestamptz, uuid, int, timestamptz, timestamptz) from public, anon;
grant execute on function public.resumen_periodo(timestamptz, timestamptz, uuid, int, timestamptz, timestamptz) to authenticated;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0019_respaldo_escritura.sql
-- =====================================================================
--  0019 · "Descargar respaldo" fallaba con
--  "cannot execute INSERT in a read-only transaction".
--  exportar_negocio() estaba marcada como STABLE y Supabase ejecuta esas
--  funciones en solo lectura, pero registra la descarga en la auditoría.
-- =====================================================================
alter function public.exportar_negocio() volatile;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0020_respaldo_controlado.sql
-- =====================================================================
--  0020 · Respaldo controlado por el superadmin
--  - negocios.respaldo_habilitado: solo el superadmin lo cambia (el negocio
--    no puede activárselo a sí mismo, ni siquiera por la API directa).
--  - exportar_negocio() se niega si está desactivado.
--  - Límite contra abuso: máximo 3 respaldos por hora por negocio.
--  Por defecto queda DESACTIVADO en todos los negocios.
-- =====================================================================

alter table public.negocios
  add column if not exists respaldo_habilitado boolean not null default false;

-- El negocio no puede cambiar su código, estado, imagen ni el permiso de respaldo; el superadmin sí.
create or replace function public.tg_negocios_proteger()
returns trigger language plpgsql as $$
begin
  if current_user in ('authenticated', 'anon') and not public.es_superadmin() then
    new.id := old.id;
    new.codigo := old.codigo;
    new.activo := old.activo;
    new.logo_url := old.logo_url;
    new.fondo_url := old.fondo_url;
    new.color_primario := old.color_primario;
    new.eslogan := old.eslogan;
    new.respaldo_habilitado := old.respaldo_habilitado;
  end if;
  return new;
end $$;

create or replace function public.exportar_negocio()
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare
  v_neg  uuid := public.exigir_permiso('config.respaldo');
  v_res  jsonb;
  v_tab  jsonb;
  t      text;
begin
  if not coalesce((select n.respaldo_habilitado from public.negocios n where n.id = v_neg), false) then
    raise exception 'La descarga de respaldos está desactivada para este negocio. Solicítala al administrador de la plataforma.'
      using errcode = '42501';
  end if;
  if (select count(*) from public.auditoria a
       where a.negocio_id = v_neg and a.accion = 'exportar_negocio'
         and a.created_at > now() - interval '1 hour') >= 3 then
    raise exception 'Se alcanzó el límite de 3 respaldos por hora. Intenta más tarde.'
      using errcode = '42501';
  end if;

  v_res := jsonb_build_object(
    'version', 2, 'generado', now(),
    'negocio', (select to_jsonb(n) - 'fel_config' from public.negocios n where n.id = v_neg));
  foreach t in array array[
    'sucursales','roles','rol_permisos','usuarios','usuario_sucursales','secuencias','categorias',
    'productos','historial_precios','clientes','proveedores','planes_cuotas','stock','movimientos',
    'traslados','traslado_detalle','compras','compra_detalle','cuentas_credito','ventas','venta_detalle',
    'abonos','abono_aplicaciones','devoluciones','cotizaciones','cotizacion_detalle',
    'envios','envio_detalle','categorias_gasto','gastos','auditoria']
  loop
    execute format('select coalesce(jsonb_agg(to_jsonb(x)), ''[]''::jsonb) from public.%I x where x.negocio_id = $1', t)
      into v_tab using v_neg;
    v_res := v_res || jsonb_build_object(t, v_tab);
  end loop;
  perform public.auditar(v_neg, 'exportar_negocio', null, null, null);
  return v_res;
end $$;

-- Para el panel del superadmin: cuándo fue el último respaldo de cada negocio
create or replace function public.ultimos_respaldos()
returns table (negocio_id uuid, ultimo timestamptz, total bigint)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.es_superadmin() then
    raise exception 'Solo el administrador de la plataforma' using errcode = '42501';
  end if;
  return query
    select a.negocio_id, max(a.created_at), count(*)
      from public.auditoria a where a.accion = 'exportar_negocio' group by a.negocio_id;
end $$;
revoke all on function public.ultimos_respaldos() from public, anon;
grant execute on function public.ultimos_respaldos() to authenticated;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0021_inactividad.sql
-- =====================================================================
--  0021 · Cierre de sesión por inactividad
--  Minutos sin uso antes de cerrar la sesión (0 = nunca). Lo configura el
--  administrador del negocio en Configuración. Por defecto 30 minutos.
-- =====================================================================
alter table public.negocios
  add column if not exists inactividad_min integer not null default 30;

do $$ begin
  alter table public.negocios add constraint negocios_inactividad_rango check (inactividad_min between 0 and 480);
exception when duplicate_object then null;
end $$;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0022_superadmin_2fa.sql
-- =====================================================================
--  0022 · Verificación en dos pasos para el superadmin
--  Si el superadmin activó la verificación en dos pasos (factor TOTP
--  verificado), la base de datos solo lo reconoce como superadmin cuando su
--  sesión está verificada con el código (nivel aal2). Así, aunque alguien
--  obtenga su contraseña, sin el teléfono no puede administrar la plataforma.
--  Si no tiene factor activado, funciona igual que antes.
--
--  Si pierdes el teléfono: en Supabase → SQL Editor ejecuta
--    delete from auth.mfa_factors
--     where user_id = (select user_id from public.superadmins limit 1);
--  y vuelve a activarla desde el panel de Plataforma.
-- =====================================================================
create or replace function public.es_superadmin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.superadmins where user_id = auth.uid())
     and (coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
          or not exists (select 1 from auth.mfa_factors f
                          where f.user_id = auth.uid() and f.status = 'verified'))
$$;

notify pgrst, 'reload schema';
