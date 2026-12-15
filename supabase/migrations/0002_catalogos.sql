-- =====================================================================
-- 0002_catalogos.sql — Productos, precios, clientes, proveedores y cuotas
-- =====================================================================

-- ---------------------------------------------------------------------
-- Categorías (opcionales; sirven para filtrar y para cambios masivos)
-- ---------------------------------------------------------------------
create table public.categorias (
  id         uuid primary key default gen_random_uuid(),
  negocio_id uuid not null references public.negocios(id) on delete cascade,
  nombre     text not null,
  activo     boolean not null default true,
  created_at timestamptz not null default now(),
  unique (negocio_id, nombre)
);

-- ---------------------------------------------------------------------
-- Productos. La unidad va en el nombre ("Metro de cable calibre 18").
-- Precio público único en el producto; el historial guarda cada cambio.
-- ---------------------------------------------------------------------
create table public.productos (
  id              uuid primary key default gen_random_uuid(),
  negocio_id      uuid not null references public.negocios(id) on delete cascade,
  codigo          text not null,                 -- P0001 o código propio
  codigo_barras   text,
  nombre          text not null,
  marca           text,
  categoria_id    uuid references public.categorias(id) on delete set null,
  precio_venta    numeric(12,2) not null default 0 check (precio_venta >= 0),
  precio_minimo   numeric(12,2) check (precio_minimo >= 0),  -- null = sin mínimo
  costo_promedio  numeric(12,4) not null default 0,
  ultimo_costo    numeric(12,4) not null default 0,
  stock_minimo    numeric(14,3) not null default 0,          -- alerta de reabastecer
  activo          boolean not null default true,
  notas           text,
  texto_busqueda  text not null default '',
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  unique (negocio_id, codigo)
);
create unique index productos_barras_uq on public.productos (negocio_id, codigo_barras)
  where codigo_barras is not null and codigo_barras <> '';
create index productos_busqueda_trgm on public.productos
  using gin (texto_busqueda extensions.gin_trgm_ops);
create index productos_negocio_upd on public.productos (negocio_id, updated_at);

create table public.historial_precios (
  id              bigserial primary key,
  negocio_id      uuid not null references public.negocios(id) on delete cascade,
  producto_id     uuid not null references public.productos(id) on delete cascade,
  precio_anterior numeric(12,2),
  precio_nuevo    numeric(12,2) not null,
  costo_referencia numeric(12,4),
  motivo          text,
  usuario_id      uuid,
  created_at      timestamptz not null default now()
);
create index on public.historial_precios (producto_id, created_at desc);

-- Código automático, texto de búsqueda e historial de precios
create or replace function public.tg_productos()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' and (new.codigo is null or trim(new.codigo) = '') then
    new.codigo := public.siguiente_folio(new.negocio_id, 'producto', 'P');
  end if;
  new.nombre := trim(regexp_replace(new.nombre, '\s+', ' ', 'g'));
  new.texto_busqueda := public.normalizar(concat_ws(' ', new.codigo, new.nombre, new.marca, new.codigo_barras));
  new.updated_at := now();
  if tg_op = 'UPDATE' and new.precio_venta is distinct from old.precio_venta then
    insert into public.historial_precios
      (negocio_id, producto_id, precio_anterior, precio_nuevo, costo_referencia, motivo, usuario_id)
    values (new.negocio_id, new.id, old.precio_venta, new.precio_venta, new.ultimo_costo,
            coalesce(current_setting('app.motivo_precio', true), 'Edición de producto'), auth.uid());
  end if;
  return new;
end $$;
create trigger productos_biu before insert or update on public.productos
  for each row execute function public.tg_productos();

-- ---------------------------------------------------------------------
-- Clientes
-- ---------------------------------------------------------------------
create table public.clientes (
  id             uuid primary key default gen_random_uuid(),
  negocio_id     uuid not null references public.negocios(id) on delete cascade,
  codigo         text not null,                -- C0001
  nombre         text not null,
  nit            text not null default 'CF',
  telefono       text,
  email          text,
  direccion      text,
  notas          text,
  es_consumidor_final boolean not null default false,  -- cliente genérico "Consumidor final"
  activo         boolean not null default true,
  texto_busqueda text not null default '',
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  unique (negocio_id, codigo)
);
create index clientes_busqueda_trgm on public.clientes
  using gin (texto_busqueda extensions.gin_trgm_ops);
create index clientes_negocio_upd on public.clientes (negocio_id, updated_at);
create unique index clientes_cf_uq on public.clientes (negocio_id) where es_consumidor_final;

create or replace function public.tg_clientes()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' and (new.codigo is null or trim(new.codigo) = '') then
    new.codigo := public.siguiente_folio(new.negocio_id, 'cliente', 'C');
  end if;
  new.nombre := trim(regexp_replace(new.nombre, '\s+', ' ', 'g'));
  new.nit := upper(regexp_replace(coalesce(nullif(trim(new.nit), ''), 'CF'), '[\s-]', '', 'g'));
  new.texto_busqueda := public.normalizar(concat_ws(' ', new.codigo, new.nombre, new.nit,
                                                     new.telefono, new.email));
  new.updated_at := now();
  return new;
end $$;
create trigger clientes_biu before insert or update on public.clientes
  for each row execute function public.tg_clientes();

-- ---------------------------------------------------------------------
-- Proveedores
-- ---------------------------------------------------------------------
create table public.proveedores (
  id             uuid primary key default gen_random_uuid(),
  negocio_id     uuid not null references public.negocios(id) on delete cascade,
  codigo         text not null,
  nombre         text not null,
  nit            text,
  telefono       text,
  contacto       text,
  activo         boolean not null default true,
  texto_busqueda text not null default '',
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  unique (negocio_id, codigo)
);
create index proveedores_busqueda_trgm on public.proveedores
  using gin (texto_busqueda extensions.gin_trgm_ops);

create or replace function public.tg_proveedores()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' and (new.codigo is null or trim(new.codigo) = '') then
    new.codigo := public.siguiente_folio(new.negocio_id, 'proveedor', 'PR');
  end if;
  new.nombre := trim(regexp_replace(new.nombre, '\s+', ' ', 'g'));
  new.texto_busqueda := public.normalizar(concat_ws(' ', new.codigo, new.nombre, new.nit, new.telefono, new.contacto));
  new.updated_at := now();
  return new;
end $$;
create trigger proveedores_biu before insert or update on public.proveedores
  for each row execute function public.tg_proveedores();

-- ---------------------------------------------------------------------
-- Pago en cuotas: recargo porcentual según el número de cuotas.
-- Ej.: 3 cuotas = 5 %, 6 cuotas = 8 %, 12 cuotas = 15 %.
-- ---------------------------------------------------------------------
create table public.planes_cuotas (
  id          uuid primary key default gen_random_uuid(),
  negocio_id  uuid not null references public.negocios(id) on delete cascade,
  cuotas      integer not null check (cuotas between 2 and 48),
  recargo_pct numeric(6,2) not null check (recargo_pct >= 0),
  descripcion text,                       -- ej. "Visacuotas"
  activo      boolean not null default true,
  created_at  timestamptz not null default now(),
  unique (negocio_id, cuotas)
);

-- ---------------------------------------------------------------------
-- Búsqueda flexible: palabras en cualquier orden, sin tildes, por
-- código, nombre, marca o código de barras. Coincidencia exacta de
-- código/barras primero, luego "empieza con", luego similitud.
-- ---------------------------------------------------------------------
create or replace function public.tokens_busqueda(p_q text)
returns text[] language sql immutable as $$
  select coalesce(array_agg(t), '{}')
  from unnest(regexp_split_to_array(public.normalizar(trim(p_q)), '\s+')) t
  where t <> ''
$$;

create or replace function public.buscar_productos(
  p_q text, p_sucursal uuid default null, p_limite int default 15, p_solo_activos boolean default true)
returns table (id uuid, codigo text, codigo_barras text, nombre text, marca text,
               precio_venta numeric, precio_minimo numeric, stock numeric, stock_total numeric)
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_neg uuid := public.exigir_permiso('productos.ver');
  v_tok text[] := public.tokens_busqueda(p_q);
  v_q   text := public.normalizar(trim(p_q));
begin
  return query
  select p.id, p.codigo, p.codigo_barras, p.nombre, p.marca, p.precio_venta, p.precio_minimo,
         coalesce((select s.cantidad from public.stock s
                   where s.producto_id = p.id and s.sucursal_id = p_sucursal), 0),
         coalesce((select sum(s.cantidad) from public.stock s where s.producto_id = p.id), 0)
  from public.productos p
  where p.negocio_id = v_neg
    and (not p_solo_activos or p.activo)
    and (cardinality(v_tok) = 0
         or not exists (select 1 from unnest(v_tok) t where p.texto_busqueda not like '%' || t || '%'))
  order by
    (lower(p.codigo) = v_q or lower(coalesce(p.codigo_barras, '')) = v_q) desc,
    (public.normalizar(p.nombre) like v_q || '%') desc,
    similarity(p.texto_busqueda, v_q) desc,
    p.nombre
  limit greatest(1, least(p_limite, 100));
end $$;

create or replace function public.buscar_clientes(p_q text, p_limite int default 10)
returns table (id uuid, codigo text, nombre text, nit text, telefono text, direccion text,
               es_consumidor_final boolean)
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_neg uuid := public.exigir_permiso('clientes.ver');
  v_tok text[] := public.tokens_busqueda(p_q);
  v_q   text := public.normalizar(trim(p_q));
  v_nit text := upper(regexp_replace(coalesce(p_q, ''), '[\s-]', '', 'g'));
begin
  return query
  select c.id, c.codigo, c.nombre, c.nit, c.telefono, c.direccion, c.es_consumidor_final
  from public.clientes c
  where c.negocio_id = v_neg and c.activo
    and (cardinality(v_tok) = 0
         or not exists (select 1 from unnest(v_tok) t where c.texto_busqueda not like '%' || t || '%'))
  order by
    (c.nit = v_nit and c.nit <> 'CF') desc,
    (lower(c.codigo) = v_q) desc,
    (public.normalizar(c.nombre) like v_q || '%') desc,
    similarity(c.texto_busqueda, v_q) desc,
    c.nombre
  limit greatest(1, least(p_limite, 50));
end $$;

-- Antes de crear un cliente: ¿ya existe uno parecido o con el mismo NIT?
create or replace function public.clientes_similares(p_nombre text, p_nit text default null)
returns table (id uuid, codigo text, nombre text, nit text, telefono text, motivo text)
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_neg uuid := public.exigir_permiso('clientes.ver');
  v_nit text := upper(regexp_replace(coalesce(p_nit, ''), '[\s-]', '', 'g'));
begin
  return query
  select c.id, c.codigo, c.nombre, c.nit, c.telefono,
         case when v_nit not in ('', 'CF') and c.nit = v_nit then 'Mismo NIT' else 'Nombre parecido' end
  from public.clientes c
  where c.negocio_id = v_neg and c.activo and not c.es_consumidor_final
    and ( (v_nit not in ('', 'CF') and c.nit = v_nit)
          or similarity(public.normalizar(c.nombre), public.normalizar(p_nombre)) > 0.55 )
  order by (c.nit = v_nit) desc, similarity(public.normalizar(c.nombre), public.normalizar(p_nombre)) desc
  limit 5;
end $$;

create or replace function public.buscar_proveedores(p_q text, p_limite int default 10)
returns table (id uuid, codigo text, nombre text, nit text, telefono text)
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_neg uuid := public.exigir_permiso('proveedores.ver');
  v_tok text[] := public.tokens_busqueda(p_q);
  v_q   text := public.normalizar(trim(p_q));
begin
  return query
  select p.id, p.codigo, p.nombre, p.nit, p.telefono
  from public.proveedores p
  where p.negocio_id = v_neg and p.activo
    and (cardinality(v_tok) = 0
         or not exists (select 1 from unnest(v_tok) t where p.texto_busqueda not like '%' || t || '%'))
  order by (public.normalizar(p.nombre) like v_q || '%') desc,
           similarity(p.texto_busqueda, v_q) desc, p.nombre
  limit greatest(1, least(p_limite, 50));
end $$;

-- ---------------------------------------------------------------------
-- Cambio masivo de precios (por categoría, marca o todos).
-- p_modo: 'porcentaje' (ej. 10 = +10 %) o 'margen' (precio = costo × (1+%/100)).
-- p_redondeo: múltiplo al que se redondea hacia arriba (0.25, 0.50, 1…).
-- p_aplicar=false solo devuelve la vista previa.
-- ---------------------------------------------------------------------
create or replace function public.cambio_masivo_precios(
  p_modo text, p_valor numeric, p_categoria uuid default null, p_marca text default null,
  p_redondeo numeric default 0, p_aplicar boolean default false, p_motivo text default null)
returns table (producto_id uuid, codigo text, nombre text, precio_actual numeric, precio_nuevo numeric)
language plpgsql security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('productos.precios');
begin
  if p_modo not in ('porcentaje', 'margen') then
    raise exception 'Modo no válido: use porcentaje o margen';
  end if;
  create temporary table if not exists _precios_tmp (
    producto_id uuid, codigo text, nombre text, precio_actual numeric, precio_nuevo numeric
  ) on commit drop;
  delete from _precios_tmp;
  insert into _precios_tmp
  select p.id, p.codigo, p.nombre, p.precio_venta,
         case when coalesce(p_redondeo, 0) > 0
              then ceil(x.base / p_redondeo) * p_redondeo
              else round(x.base, 2) end
  from public.productos p
  cross join lateral (select case p_modo
                               when 'porcentaje' then p.precio_venta * (1 + p_valor / 100)
                               else p.costo_promedio * (1 + p_valor / 100) end as base) x
  where p.negocio_id = v_neg and p.activo
    and (p_categoria is null or p.categoria_id = p_categoria)
    and (p_marca is null or public.normalizar(p.marca) = public.normalizar(p_marca))
    and (p_modo <> 'margen' or p.costo_promedio > 0);

  if p_aplicar then
    perform set_config('app.motivo_precio', coalesce(p_motivo, 'Cambio masivo de precios'), true);
    update public.productos p set precio_venta = t.precio_nuevo
    from _precios_tmp t where t.producto_id = p.id and t.precio_nuevo <> p.precio_venta;
    perform public.auditar(v_neg, 'cambio_masivo_precios', 'productos', null,
      jsonb_build_object('modo', p_modo, 'valor', p_valor, 'categoria', p_categoria,
                         'marca', p_marca, 'productos', (select count(*) from _precios_tmp)));
  end if;
  return query select * from _precios_tmp order by 3;
end $$;
