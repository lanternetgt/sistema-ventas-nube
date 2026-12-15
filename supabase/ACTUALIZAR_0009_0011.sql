-- =====================================================================
--  ACTUALIZACIÓN: Envíos, Gastos y Resumen (migraciones 0009, 0010 y 0011)
--
--  Para un proyecto que YA tiene instalado hasta el 0008.
--   1. Supabase → SQL Editor → New query
--   2. Pega TODO este archivo y presiona "Run"
--   3. Debe terminar con "Success"
--  Ejecútalo UNA sola vez.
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
