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
