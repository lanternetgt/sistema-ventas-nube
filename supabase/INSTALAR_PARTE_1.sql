-- =====================================================================
--  INSTALACIÓN NUEVA — PARTE 1 de 5
--  Solo para un proyecto de Supabase VACÍO. Ejecuta las partes en orden
--  (1, 2, ...) en SQL Editor → "Run". No ejecutes después los ACTUALIZAR_00xx:
--  estas partes ya los incluyen (migraciones 0001 a 0033).
--  Contiene: 0001_base.sql, 0002_catalogos.sql, 0003_inventario.sql
-- =====================================================================

-- >>>>>>>>>>>>>>>>>>>> 0001_base.sql
-- =====================================================================
-- 0001_base.sql — Núcleo multi-negocio
-- Negocios, sucursales, usuarios, roles, permisos, folios y auditoría.
-- Cada tabla de datos lleva negocio_id y Row Level Security (RLS):
-- un usuario solo ve y modifica las filas de SU negocio.
-- =====================================================================

-- En Supabase las extensiones van en el esquema "extensions".
create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;
create extension if not exists unaccent with schema extensions;
create extension if not exists pg_trgm  with schema extensions;

-- ---------------------------------------------------------------------
-- Utilidades
-- ---------------------------------------------------------------------

-- unaccent() no es IMMUTABLE; esta versión sí, para índices y búsquedas.
create or replace function public.normalizar(t text)
returns text language sql immutable parallel safe as $$
  select lower(extensions.unaccent('extensions.unaccent'::regdictionary, coalesce(t, '')))
$$;

create or replace function public.tg_updated_at()
returns trigger language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end $$;

-- ---------------------------------------------------------------------
-- Negocios y sucursales
-- ---------------------------------------------------------------------

create table public.negocios (
  id                      uuid primary key default gen_random_uuid(),
  codigo                  text not null unique
                          check (codigo ~ '^[a-z0-9][a-z0-9-]{1,30}$'),
  nombre                  text not null,
  nombre_comercial        text,
  nit                     text,
  direccion               text,
  telefono                text,
  logo_url                text,
  color_primario          text not null default '#2563eb',
  zona_horaria            text not null default 'America/Guatemala',
  moneda                  text not null default 'Q',
  permite_stock_negativo  boolean not null default false,
  credito_limite_default  numeric(12,2) not null default 0,
  credito_dias_default    integer not null default 30,
  modulos                 jsonb not null default
    '{"credito":true,"cuotas":true,"envios":true,"cotizaciones":true,"gastos":true}'::jsonb,
  recibo                  jsonb not null default '{}'::jsonb,  -- textos de pie, formato, etc.
  fel_habilitado          boolean not null default false,       -- reservado para FEL (SAT)
  fel_config              jsonb,
  activo                  boolean not null default true,
  created_at              timestamptz not null default now(),
  updated_at              timestamptz not null default now()
);
create trigger negocios_updated before update on public.negocios
  for each row execute function public.tg_updated_at();

create table public.sucursales (
  id           uuid primary key default gen_random_uuid(),
  negocio_id   uuid not null references public.negocios(id) on delete cascade,
  nombre       text not null,
  direccion    text,
  telefono     text,
  es_principal boolean not null default false,
  activo       boolean not null default true,
  created_at   timestamptz not null default now(),
  unique (negocio_id, nombre)
);
create index on public.sucursales (negocio_id);

-- ---------------------------------------------------------------------
-- Roles y permisos (configurables por cada negocio)
-- ---------------------------------------------------------------------

create table public.permisos_catalogo (
  clave       text primary key,
  modulo      text not null,
  descripcion text not null,
  orden       integer not null default 0
);

create table public.roles (
  id          uuid primary key default gen_random_uuid(),
  negocio_id  uuid not null references public.negocios(id) on delete cascade,
  nombre      text not null,
  descripcion text,
  es_admin    boolean not null default false,  -- tiene todos los permisos
  created_at  timestamptz not null default now(),
  unique (negocio_id, nombre)
);
create index on public.roles (negocio_id);

create table public.rol_permisos (
  rol_id     uuid not null references public.roles(id) on delete cascade,
  permiso    text not null references public.permisos_catalogo(clave) on delete cascade,
  negocio_id uuid not null references public.negocios(id) on delete cascade,
  primary key (rol_id, permiso)
);
create index on public.rol_permisos (negocio_id);

-- ---------------------------------------------------------------------
-- Usuarios: cada usuario pertenece a UN negocio.
-- id = auth.users.id (Supabase Auth). El correo de Auth es interno
-- (usuario@codigo.pos.local); la persona solo escribe usuario y contraseña.
-- ---------------------------------------------------------------------

create table public.usuarios (
  id           uuid primary key,               -- = auth.users.id
  negocio_id   uuid not null references public.negocios(id) on delete cascade,
  usuario      text not null check (usuario ~ '^[a-z0-9._-]{2,40}$'),
  nombre       text not null,
  rol_id       uuid not null references public.roles(id),
  sucursal_id  uuid references public.sucursales(id),   -- sucursal por defecto
  todas_sucursales boolean not null default false,       -- puede operar en todas
  activo       boolean not null default true,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  unique (negocio_id, usuario)
);
create index on public.usuarios (negocio_id);
create trigger usuarios_updated before update on public.usuarios
  for each row execute function public.tg_updated_at();

create table public.usuario_sucursales (
  usuario_id  uuid not null references public.usuarios(id) on delete cascade,
  sucursal_id uuid not null references public.sucursales(id) on delete cascade,
  negocio_id  uuid not null references public.negocios(id) on delete cascade,
  primary key (usuario_id, sucursal_id)
);

-- Dueño de la plataforma (tú). No pertenece a ningún negocio.
create table public.superadmins (
  user_id    uuid primary key,
  nombre     text,
  created_at timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- Folios por negocio (V0001, I0001, COT0001...) sin choques
-- ---------------------------------------------------------------------

create table public.secuencias (
  negocio_id uuid not null references public.negocios(id) on delete cascade,
  clave      text not null,
  valor      bigint not null default 0,   -- último número usado
  primary key (negocio_id, clave)
);

-- Incrementa y devuelve el siguiente folio. El UPDATE bloquea la fila
-- hasta que termina la transacción, así dos ventas simultáneas nunca
-- obtienen el mismo número.
create or replace function public.siguiente_folio(
  p_negocio uuid, p_clave text, p_prefijo text, p_digitos int default 4)
returns text language plpgsql as $$
declare v bigint;
begin
  insert into public.secuencias (negocio_id, clave, valor)
  values (p_negocio, p_clave, 1)
  on conflict (negocio_id, clave)
  do update set valor = public.secuencias.valor + 1
  returning valor into v;
  return p_prefijo || lpad(v::text, p_digitos, '0');
end $$;

-- ---------------------------------------------------------------------
-- Auditoría (quién hizo qué)
-- ---------------------------------------------------------------------

create table public.auditoria (
  id          bigserial primary key,
  negocio_id  uuid not null references public.negocios(id) on delete cascade,
  usuario_id  uuid,
  accion      text not null,
  tabla       text,
  registro_id text,
  detalle     jsonb,
  created_at  timestamptz not null default now()
);
create index on public.auditoria (negocio_id, created_at desc);

-- ---------------------------------------------------------------------
-- Funciones de seguridad (usadas por RLS y por las funciones de negocio)
-- SECURITY DEFINER para poder leer usuarios/roles sin recursión de RLS.
-- ---------------------------------------------------------------------

create or replace function public.mi_negocio()
returns uuid language sql stable security definer set search_path = public as $$
  select negocio_id from public.usuarios
  where id = auth.uid() and activo
$$;

create or replace function public.es_superadmin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.superadmins where user_id = auth.uid())
$$;

create or replace function public.tengo_permiso(p_permiso text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1
    from public.usuarios u
    join public.roles r on r.id = u.rol_id
    where u.id = auth.uid() and u.activo
      and ( r.es_admin
            or exists (select 1 from public.rol_permisos rp
                       where rp.rol_id = r.id and rp.permiso = p_permiso) )
  )
$$;

create or replace function public.puedo_sucursal(p_sucursal uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.usuarios u
    join public.roles r on r.id = u.rol_id
    join public.sucursales s on s.id = p_sucursal and s.negocio_id = u.negocio_id and s.activo
    where u.id = auth.uid() and u.activo
      and ( r.es_admin or u.todas_sucursales or u.sucursal_id = p_sucursal
            or exists (select 1 from public.usuario_sucursales us
                       where us.usuario_id = u.id and us.sucursal_id = p_sucursal) )
  )
$$;

-- Lanza error si falta el permiso. Uso interno en funciones.
create or replace function public.exigir_permiso(p_permiso text)
returns uuid language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.mi_negocio();
begin
  if v_neg is null then
    raise exception 'Sesión no válida o usuario inactivo' using errcode = '42501';
  end if;
  if not public.tengo_permiso(p_permiso) then
    raise exception 'No tienes permiso para esta acción (%)', p_permiso using errcode = '42501';
  end if;
  return v_neg;
end $$;

create or replace function public.auditar(
  p_negocio uuid, p_accion text, p_tabla text, p_registro text, p_detalle jsonb default null)
returns void language sql security definer set search_path = public as $$
  insert into public.auditoria (negocio_id, usuario_id, accion, tabla, registro_id, detalle)
  values (p_negocio, auth.uid(), p_accion, p_tabla, p_registro, p_detalle)
$$;

-- ---------------------------------------------------------------------
-- Datos públicos para la pantalla de inicio de sesión.
-- El enlace/ícono de cada negocio lleva su código; con esto la pantalla
-- muestra nombre, logo y color sin que la persona escriba el código.
-- ---------------------------------------------------------------------

create or replace function public.negocio_publico(p_codigo text)
returns table (codigo text, nombre text, logo_url text, color_primario text)
language sql stable security definer set search_path = public as $$
  select n.codigo, coalesce(n.nombre_comercial, n.nombre), n.logo_url, n.color_primario
  from public.negocios n
  where n.codigo = lower(trim(p_codigo)) and n.activo
$$;

-- Sesión actual: datos del usuario, su negocio y sus permisos efectivos.
create or replace function public.mi_sesion()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'usuario', jsonb_build_object('id', u.id, 'usuario', u.usuario, 'nombre', u.nombre,
                                  'rol', r.nombre, 'es_admin', r.es_admin,
                                  'sucursal_id', u.sucursal_id,
                                  'todas_sucursales', u.todas_sucursales or r.es_admin),
    'negocio', to_jsonb(n) - 'fel_config',
    'permisos', case when r.es_admin
                     then (select coalesce(jsonb_agg(clave), '[]') from public.permisos_catalogo)
                     else (select coalesce(jsonb_agg(permiso), '[]') from public.rol_permisos
                           where rol_id = r.id) end,
    'sucursales', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'nombre', s.nombre,
                                     'es_principal', s.es_principal) order by s.es_principal desc, s.nombre), '[]')
                   from public.sucursales s
                   where s.negocio_id = n.id and s.activo and public.puedo_sucursal(s.id))
  )
  from public.usuarios u
  join public.roles r on r.id = u.rol_id
  join public.negocios n on n.id = u.negocio_id
  where u.id = auth.uid() and u.activo and n.activo
$$;

-- ---------------------------------------------------------------------
-- Catálogo de permisos (global)
-- ---------------------------------------------------------------------

insert into public.permisos_catalogo (clave, modulo, descripcion, orden) values
 ('ventas.ver',               'Ventas',       'Ver ventas',                                   10),
 ('ventas.crear',             'Ventas',       'Registrar ventas',                             11),
 ('ventas.modificar_precio',  'Ventas',       'Cambiar el precio al vender',                  12),
 ('ventas.precio_bajo_minimo','Ventas',       'Vender bajo el precio mínimo o a Q0',          13),
 ('ventas.anular',            'Ventas',       'Anular ventas y hacer devoluciones',           14),
 ('cotizaciones.ver',         'Cotizaciones', 'Ver cotizaciones',                             20),
 ('cotizaciones.crear',       'Cotizaciones', 'Crear y editar cotizaciones',                  21),
 ('cotizaciones.convertir',   'Cotizaciones', 'Convertir cotización en venta',                22),
 ('cotizaciones.anular',      'Cotizaciones', 'Anular cotizaciones',                          23),
 ('compras.ver',              'Ingresos',     'Ver ingresos de mercadería',                   30),
 ('compras.crear',            'Ingresos',     'Registrar ingresos de mercadería',             31),
 ('compras.anular',           'Ingresos',     'Anular ingresos',                              32),
 ('inventario.ver',           'Inventario',   'Ver inventario y kardex',                      40),
 ('inventario.ver_costos',    'Inventario',   'Ver costos y márgenes',                        41),
 ('inventario.ajustar',       'Inventario',   'Ajustar existencias (conteo, merma)',          42),
 ('inventario.trasladar',     'Inventario',   'Trasladar entre sucursales',                   43),
 ('productos.ver',            'Productos',    'Ver productos',                                50),
 ('productos.editar',         'Productos',    'Crear y editar productos',                     51),
 ('productos.precios',        'Productos',    'Cambiar precios (individual y masivo)',        52),
 ('clientes.ver',             'Clientes',     'Ver clientes',                                 60),
 ('clientes.editar',          'Clientes',     'Crear y editar clientes',                      61),
 ('proveedores.ver',          'Proveedores',  'Ver proveedores',                              65),
 ('proveedores.editar',       'Proveedores',  'Crear y editar proveedores',                   66),
 ('credito.ver',              'Crédito',      'Ver cuentas de crédito y estados de cuenta',   70),
 ('credito.vender',           'Crédito',      'Vender al crédito',                            71),
 ('credito.gestionar',        'Crédito',      'Abrir cuentas y cambiar límites',              72),
 ('credito.abonar',           'Crédito',      'Registrar abonos',                             73),
 ('credito.anular_abono',     'Crédito',      'Anular abonos',                                74),
 ('envios.ver',               'Envíos',       'Ver envíos',                                   80),
 ('envios.gestionar',         'Envíos',       'Crear y cancelar envíos',                      81),
 ('envios.entregar',          'Envíos',       'Marcar entregas y subir fotos',                82),
 ('gastos.ver',               'Gastos',       'Ver gastos',                                   90),
 ('gastos.editar',            'Gastos',       'Registrar y anular gastos',                    91),
 ('reportes.ver',             'Reportes',     'Ver resumen y reportes',                      100),
 ('autorizar',                'Administración','Autorizar acciones de otros (como gerente)', 110),
 ('usuarios.gestionar',       'Administración','Gestionar usuarios y roles',                 111),
 ('config.editar',            'Administración','Configurar negocio, sucursales y cuotas',    112),
 ('config.respaldo',          'Administración','Descargar respaldo del negocio',             113);

-- >>>>>>>>>>>>>>>>>>>> 0002_catalogos.sql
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

-- >>>>>>>>>>>>>>>>>>>> 0003_inventario.sql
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

