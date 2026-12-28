-- =====================================================================
--  SISTEMA DE VENTAS EN LA NUBE — INSTALACIÓN COMPLETA DE LA BASE DE DATOS
--
--  Cómo usarlo:
--   1. Supabase → SQL Editor → New query
--   2. Pega TODO este archivo y presiona "Run"
--   3. Debe terminar con "Success. No rows returned"
--
--  Ejecútalo UNA sola vez, en un proyecto vacío. (Es la unión de los
--  archivos de supabase/migrations/ 0001 a 0041, en orden.)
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

-- >>>>>>>>>>>>>>>>>>>> 0004_operaciones.sql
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

-- >>>>>>>>>>>>>>>>>>>> 0005_seguridad_admin.sql
-- =====================================================================
-- 0005_seguridad_admin.sql — RLS, permisos de ejecución, alta de negocios,
-- catálogos para el navegador y respaldo por negocio.
-- =====================================================================

-- ---------------------------------------------------------------------
-- Protecciones en productos y negocios contra cambios directos por API
-- (las funciones del sistema corren como propietario y no se ven afectadas)
-- ---------------------------------------------------------------------
create or replace function public.tg_productos_proteger()
returns trigger language plpgsql as $$
begin
  if current_user in ('authenticated', 'anon') then
    -- El costo solo lo calculan los ingresos
    if tg_op = 'INSERT' then
      new.costo_promedio := 0; new.ultimo_costo := 0;
    else
      new.costo_promedio := old.costo_promedio; new.ultimo_costo := old.ultimo_costo;
      new.negocio_id := old.negocio_id;
      if new.precio_venta is distinct from old.precio_venta
         and not public.tengo_permiso('productos.precios') then
        raise exception 'No tienes permiso para cambiar precios' using errcode = '42501';
      end if;
    end if;
  end if;
  return new;
end $$;
create trigger productos_proteger before insert or update on public.productos
  for each row execute function public.tg_productos_proteger();

create or replace function public.tg_negocios_proteger()
returns trigger language plpgsql as $$
begin
  if current_user in ('authenticated', 'anon') and not public.es_superadmin() then
    new.codigo := old.codigo;      -- el código va en el enlace/ícono: solo lo cambia el superadmin
    new.activo := old.activo;
    new.id := old.id;
  end if;
  return new;
end $$;
create trigger negocios_proteger before update on public.negocios
  for each row execute function public.tg_negocios_proteger();

-- ---------------------------------------------------------------------
-- ROW LEVEL SECURITY
-- ---------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array[
    'negocios','sucursales','permisos_catalogo','roles','rol_permisos','usuarios','usuario_sucursales',
    'superadmins','secuencias','auditoria','categorias','productos','historial_precios','clientes',
    'proveedores','planes_cuotas','stock','movimientos','traslados','traslado_detalle','autorizaciones',
    'compras','compra_detalle','cuentas_credito','ventas','venta_detalle','abonos','abono_aplicaciones',
    'devoluciones','cotizaciones','cotizacion_detalle']
  loop
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;

-- Lectura general dentro del propio negocio
create policy sel on public.negocios   for select to authenticated using (id = public.mi_negocio() or public.es_superadmin());
create policy upd on public.negocios   for update to authenticated
  using ((id = public.mi_negocio() and public.tengo_permiso('config.editar')) or public.es_superadmin())
  with check ((id = public.mi_negocio() and public.tengo_permiso('config.editar')) or public.es_superadmin());

create policy sel on public.permisos_catalogo for select to authenticated using (true);

create policy sel on public.sucursales for select to authenticated using (negocio_id = public.mi_negocio());
create policy ins on public.sucursales for insert to authenticated
  with check (negocio_id = public.mi_negocio() and public.tengo_permiso('config.editar'));
create policy upd on public.sucursales for update to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('config.editar'))
  with check (negocio_id = public.mi_negocio());

create policy sel on public.roles for select to authenticated using (negocio_id = public.mi_negocio());
create policy ins on public.roles for insert to authenticated
  with check (negocio_id = public.mi_negocio() and public.tengo_permiso('usuarios.gestionar'));
create policy upd on public.roles for update to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('usuarios.gestionar'))
  with check (negocio_id = public.mi_negocio());
create policy del on public.roles for delete to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('usuarios.gestionar') and not es_admin);

create policy sel on public.rol_permisos for select to authenticated using (negocio_id = public.mi_negocio());
create policy ins on public.rol_permisos for insert to authenticated
  with check (negocio_id = public.mi_negocio() and public.tengo_permiso('usuarios.gestionar')
              and exists (select 1 from public.roles r where r.id = rol_id and r.negocio_id = public.mi_negocio()));
create policy del on public.rol_permisos for delete to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('usuarios.gestionar'));

create policy sel on public.usuarios for select to authenticated using (negocio_id = public.mi_negocio());
create policy upd on public.usuarios for update to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('usuarios.gestionar'))
  with check (negocio_id = public.mi_negocio()
              and exists (select 1 from public.roles r where r.id = rol_id and r.negocio_id = public.mi_negocio()));
-- (crear usuarios y cambiar contraseñas: Edge Function "usuarios", con la llave de servicio)

create policy sel on public.usuario_sucursales for select to authenticated using (negocio_id = public.mi_negocio());
create policy ins on public.usuario_sucursales for insert to authenticated
  with check (negocio_id = public.mi_negocio() and public.tengo_permiso('usuarios.gestionar'));
create policy del on public.usuario_sucursales for delete to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('usuarios.gestionar'));

create policy sel on public.superadmins for select to authenticated using (user_id = auth.uid());

create policy sel on public.secuencias for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('config.editar'));
create policy sel on public.auditoria for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('config.editar'));

-- Catálogos
create policy sel on public.categorias for select to authenticated using (negocio_id = public.mi_negocio());
create policy ins on public.categorias for insert to authenticated
  with check (negocio_id = public.mi_negocio() and public.tengo_permiso('productos.editar'));
create policy upd on public.categorias for update to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('productos.editar'))
  with check (negocio_id = public.mi_negocio());

-- Productos: lectura directa solo para quien edita o ve costos;
-- los demás usan catalogo_productos(), que no incluye costos.
create policy sel on public.productos for select to authenticated
  using (negocio_id = public.mi_negocio()
         and (public.tengo_permiso('productos.editar') or public.tengo_permiso('inventario.ver_costos')));
create policy ins on public.productos for insert to authenticated
  with check (negocio_id = public.mi_negocio() and public.tengo_permiso('productos.editar'));
create policy upd on public.productos for update to authenticated
  using (negocio_id = public.mi_negocio()
         and (public.tengo_permiso('productos.editar') or public.tengo_permiso('productos.precios')))
  with check (negocio_id = public.mi_negocio());

create policy sel on public.historial_precios for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('productos.ver'));

create policy sel on public.clientes for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('clientes.ver'));
create policy ins on public.clientes for insert to authenticated
  with check (negocio_id = public.mi_negocio() and public.tengo_permiso('clientes.editar') and not es_consumidor_final);
create policy upd on public.clientes for update to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('clientes.editar'))
  with check (negocio_id = public.mi_negocio());

create policy sel on public.proveedores for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('proveedores.ver'));
create policy ins on public.proveedores for insert to authenticated
  with check (negocio_id = public.mi_negocio() and public.tengo_permiso('proveedores.editar'));
create policy upd on public.proveedores for update to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('proveedores.editar'))
  with check (negocio_id = public.mi_negocio());

create policy sel on public.planes_cuotas for select to authenticated using (negocio_id = public.mi_negocio());
create policy ins on public.planes_cuotas for insert to authenticated
  with check (negocio_id = public.mi_negocio() and public.tengo_permiso('config.editar'));
create policy upd on public.planes_cuotas for update to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('config.editar'))
  with check (negocio_id = public.mi_negocio());
create policy del on public.planes_cuotas for delete to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('config.editar'));

-- Operaciones: SOLO lectura directa. Toda escritura pasa por funciones.
create policy sel on public.stock for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('inventario.ver'));
create policy sel on public.movimientos for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('inventario.ver'));
create policy sel on public.traslados for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('inventario.ver'));
create policy sel on public.traslado_detalle for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('inventario.ver'));
create policy sel on public.compras for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('compras.ver'));
create policy sel on public.compra_detalle for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('compras.ver'));
create policy sel on public.ventas for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('ventas.ver'));
create policy sel on public.venta_detalle for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('ventas.ver'));
create policy sel on public.devoluciones for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('ventas.ver'));
create policy sel on public.cuentas_credito for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('credito.ver'));
create policy sel on public.abonos for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('credito.ver'));
create policy sel on public.abono_aplicaciones for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('credito.ver'));
create policy sel on public.cotizaciones for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('cotizaciones.ver'));
create policy sel on public.cotizacion_detalle for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('cotizaciones.ver'));
-- autorizaciones: sin políticas → nadie la lee directamente

-- ---------------------------------------------------------------------
-- Catálogos para el navegador (autocompletado instantáneo).
-- El navegador guarda el catálogo y solo pide lo modificado desde p_desde,
-- así casi no se consume tráfico (egress) de Supabase.
-- ---------------------------------------------------------------------
create or replace function public.catalogo_productos(p_desde timestamptz default null)
returns table (id uuid, codigo text, codigo_barras text, nombre text, marca text, categoria_id uuid,
               precio_venta numeric, precio_minimo numeric, stock_minimo numeric, activo boolean,
               updated_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('productos.ver');
begin
  return query
  select p.id, p.codigo, p.codigo_barras, p.nombre, p.marca, p.categoria_id, p.precio_venta,
         p.precio_minimo, p.stock_minimo, p.activo, p.updated_at
  from public.productos p
  where p.negocio_id = v_neg and (p_desde is null or p.updated_at > p_desde)
  order by p.updated_at;
end $$;

create or replace function public.catalogo_clientes(p_desde timestamptz default null)
returns table (id uuid, codigo text, nombre text, nit text, telefono text, email text, direccion text,
               es_consumidor_final boolean, activo boolean, updated_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('clientes.ver');
begin
  return query
  select c.id, c.codigo, c.nombre, c.nit, c.telefono, c.email, c.direccion, c.es_consumidor_final,
         c.activo, c.updated_at
  from public.clientes c
  where c.negocio_id = v_neg and (p_desde is null or c.updated_at > p_desde)
  order by c.updated_at;
end $$;

-- Existencias de una sucursal (para mostrar stock en el autocompletado)
create or replace function public.stock_sucursal(p_sucursal uuid)
returns table (producto_id uuid, cantidad numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('productos.ver');
begin
  return query
  select s.producto_id, s.cantidad from public.stock s
  where s.negocio_id = v_neg and s.sucursal_id = p_sucursal;
end $$;

-- ---------------------------------------------------------------------
-- Alta de negocio (solo superadmin): crea el negocio, su sucursal
-- principal y los roles por defecto con sus permisos.
-- El usuario administrador se crea después con la Edge Function "usuarios".
-- ---------------------------------------------------------------------
create or replace function public._crear_rol(p_negocio uuid, p_nombre text, p_admin boolean, p_permisos text[])
returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  insert into public.roles (negocio_id, nombre, es_admin) values (p_negocio, p_nombre, p_admin)
  returning id into v;
  insert into public.rol_permisos (rol_id, permiso, negocio_id)
  select v, unnest(p_permisos), p_negocio;
  return v;
end $$;

create or replace function public.crear_negocio(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg uuid;
  v_suc uuid;
  v_admin uuid;
begin
  if not public.es_superadmin() then
    raise exception 'Solo el administrador de la plataforma puede crear negocios' using errcode = '42501';
  end if;
  insert into public.negocios (codigo, nombre, nombre_comercial, nit, direccion, telefono, color_primario, logo_url)
  values (lower(trim(p->>'codigo')), p->>'nombre', p->>'nombre_comercial', p->>'nit', p->>'direccion',
          p->>'telefono', coalesce(p->>'color_primario', '#2563eb'), p->>'logo_url')
  returning id into v_neg;

  insert into public.sucursales (negocio_id, nombre, direccion, es_principal)
  values (v_neg, coalesce(p->>'sucursal', 'Principal'), p->>'direccion', true)
  returning id into v_suc;

  v_admin := public._crear_rol(v_neg, 'Administrador', true, '{}');
  perform public._crear_rol(v_neg, 'Gerente', false, array(
    select clave from public.permisos_catalogo
    where clave not in ('usuarios.gestionar', 'config.editar', 'config.respaldo')));
  perform public._crear_rol(v_neg, 'Vendedor', false, array[
    'ventas.ver','ventas.crear','cotizaciones.ver','cotizaciones.crear','cotizaciones.convertir',
    'productos.ver','clientes.ver','clientes.editar','inventario.ver','credito.ver','envios.ver','envios.gestionar']);
  perform public._crear_rol(v_neg, 'Cajero', false, array[
    'ventas.ver','ventas.crear','productos.ver','clientes.ver','clientes.editar','inventario.ver',
    'credito.ver','credito.abonar','cotizaciones.ver','cotizaciones.convertir']);
  perform public._crear_rol(v_neg, 'Bodega', false, array[
    'compras.ver','compras.crear','inventario.ver','inventario.ajustar','inventario.trasladar',
    'productos.ver','productos.editar','proveedores.ver','proveedores.editar']);
  perform public._crear_rol(v_neg, 'Repartidor', false, array['envios.ver','envios.entregar']);

  perform public._consumidor_final(v_neg);
  return jsonb_build_object('negocio_id', v_neg, 'sucursal_id', v_suc, 'rol_admin_id', v_admin);
end $$;

-- ---------------------------------------------------------------------
-- Respaldo de UN negocio: devuelve únicamente sus datos.
-- (El administrador lo descarga desde Configuración; también lo usa el
--  respaldo programado.) No incluye contraseñas.
-- ---------------------------------------------------------------------
create or replace function public.exportar_negocio()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_neg  uuid := public.exigir_permiso('config.respaldo');
  v_res  jsonb;
  v_tab  jsonb;
  t      text;
begin
  v_res := jsonb_build_object(
    'version', 1, 'generado', now(),
    'negocio', (select to_jsonb(n) - 'fel_config' from public.negocios n where n.id = v_neg));
  foreach t in array array[
    'sucursales','roles','rol_permisos','usuarios','usuario_sucursales','secuencias','categorias',
    'productos','historial_precios','clientes','proveedores','planes_cuotas','stock','movimientos',
    'traslados','traslado_detalle','compras','compra_detalle','cuentas_credito','ventas','venta_detalle',
    'abonos','abono_aplicaciones','devoluciones','cotizaciones','cotizacion_detalle','auditoria']
  loop
    execute format('select coalesce(jsonb_agg(to_jsonb(x)), ''[]''::jsonb) from public.%I x where x.negocio_id = $1', t)
      into v_tab using v_neg;
    v_res := v_res || jsonb_build_object(t, v_tab);
  end loop;
  perform public.auditar(v_neg, 'exportar_negocio', null, null, null);
  return v_res;
end $$;

-- ---------------------------------------------------------------------
-- Permisos de ejecución: las funciones internas (con "_") y las de
-- infraestructura no se pueden llamar desde la API.
-- ---------------------------------------------------------------------
revoke execute on all functions in schema public from public, anon;
grant  execute on all functions in schema public to authenticated;

revoke execute on function public._mover_stock(uuid,uuid,uuid,numeric,text,text,uuid,text,numeric,text,boolean) from authenticated;
revoke execute on function public._permiso_o_autorizacion(text,uuid,text) from authenticated;
revoke execute on function public._consumidor_final(uuid) from authenticated;
revoke execute on function public._resolver_cliente(uuid,jsonb) from authenticated;
revoke execute on function public._crear_rol(uuid,text,boolean,text[]) from authenticated;
revoke execute on function public.siguiente_folio(uuid,text,text,int) from authenticated;
revoke execute on function public.auditar(uuid,text,text,text,jsonb) from authenticated;

-- La pantalla de inicio de sesión (sin sesión) solo puede ver nombre/logo del negocio
grant execute on function public.negocio_publico(text) to anon;
grant execute on function public.normalizar(text) to anon;

-- Las tablas no se exponen al rol anónimo
revoke all on all tables in schema public from anon;

-- ---------------------------------------------------------------------
-- Solo un administrador puede dar el rol de Administrador (evita que alguien
-- con permiso de gestionar usuarios se suba a sí mismo los privilegios).
-- ---------------------------------------------------------------------
create or replace function public.tg_usuarios_proteger()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if current_user in ('authenticated', 'anon') then
    new.id := old.id;
    new.negocio_id := old.negocio_id;
    new.usuario := old.usuario;
    if new.rol_id is distinct from old.rol_id
       and (select es_admin from public.roles where id = new.rol_id)
       and not exists (select 1 from public.usuarios u join public.roles r on r.id = u.rol_id
                       where u.id = auth.uid() and r.es_admin) then
      raise exception 'Solo un administrador puede asignar el rol de Administrador' using errcode = '42501';
    end if;
    if old.id = auth.uid() and (new.activo is distinct from old.activo or new.rol_id is distinct from old.rol_id) then
      raise exception 'No puedes cambiar tu propio rol ni desactivarte' using errcode = '42501';
    end if;
  end if;
  return new;
end $$;
create trigger usuarios_proteger before update on public.usuarios
  for each row execute function public.tg_usuarios_proteger();
revoke execute on function public.tg_usuarios_proteger() from authenticated;

-- >>>>>>>>>>>>>>>>>>>> 0006_marca.sql
-- =====================================================================
-- 0006_marca.sql — Imagen de cada negocio (fondo, logo, color, eslogan).
-- Solo el superadmin de la plataforma la cambia, desde su panel.
-- Las imágenes se guardan en Supabase Storage, depósito público "marcas".
-- =====================================================================

alter table public.negocios
  add column if not exists fondo_url text,
  add column if not exists eslogan   text;

-- El negocio no puede cambiar su código, estado ni su imagen; el superadmin sí.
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
  end if;
  return new;
end $$;

-- Pantalla de inicio de sesión: ahora también entrega fondo y eslogan
drop function if exists public.negocio_publico(text);
create function public.negocio_publico(p_codigo text)
returns table (codigo text, nombre text, logo_url text, color_primario text, fondo_url text, eslogan text)
language sql stable security definer set search_path = public as $$
  select n.codigo, coalesce(n.nombre_comercial, n.nombre), n.logo_url, n.color_primario, n.fondo_url, n.eslogan
  from public.negocios n
  where n.codigo = lower(trim(p_codigo)) and n.activo
$$;
revoke execute on function public.negocio_publico(text) from public;
grant execute on function public.negocio_publico(text) to anon, authenticated;

-- Depósito de imágenes (solo existe en Supabase; en pruebas locales se omite)
do $$
begin
  if exists (select 1 from information_schema.schemata where schema_name = 'storage') then
    insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    values ('marcas', 'marcas', true, 2097152, array['image/jpeg','image/png','image/webp','image/svg+xml'])
    on conflict (id) do nothing;

    drop policy if exists "marcas: superadmin sube" on storage.objects;
    drop policy if exists "marcas: superadmin cambia" on storage.objects;
    drop policy if exists "marcas: superadmin borra" on storage.objects;
    create policy "marcas: superadmin sube" on storage.objects for insert to authenticated
      with check (bucket_id = 'marcas' and public.es_superadmin());
    create policy "marcas: superadmin cambia" on storage.objects for update to authenticated
      using (bucket_id = 'marcas' and public.es_superadmin());
    create policy "marcas: superadmin borra" on storage.objects for delete to authenticated
      using (bucket_id = 'marcas' and public.es_superadmin());
  end if;
end $$;

-- >>>>>>>>>>>>>>>>>>>> 0007_permisos_tablas.sql
-- =====================================================================
-- 0007_permisos_tablas.sql — Acceso a las tablas para la API de Supabase.
--
-- Los proyectos nuevos de Supabase ya no dan permisos automáticos sobre
-- las tablas creadas con SQL. Aquí se dan explícitamente:
--   - authenticated (usuarios con sesión): leer/escribir, SIEMPRE filtrado
--     por las reglas RLS (cada negocio solo ve lo suyo; ventas, stock, etc.
--     solo se escriben mediante las funciones del sistema).
--   - service_role (Edge Function "usuarios"): acceso completo.
--   - anon (sin sesión): NINGUNA tabla; solo la función negocio_publico().
-- =====================================================================

grant usage on schema public to anon, authenticated, service_role;

grant select, insert, update, delete on all tables in schema public to authenticated;
grant usage, select on all sequences in schema public to authenticated;

grant all on all tables in schema public to service_role;
grant all on all sequences in schema public to service_role;
grant execute on all functions in schema public to service_role;

revoke all on all tables in schema public from anon;

-- Tablas que se agreguen en el futuro
alter default privileges in schema public grant select, insert, update, delete on tables to authenticated;
alter default privileges in schema public grant usage, select on sequences to authenticated;
alter default privileges in schema public grant all on tables to service_role;
alter default privileges in schema public grant all on sequences to service_role;

-- >>>>>>>>>>>>>>>>>>>> 0008_credito_consultas.sql
-- =====================================================================
-- 0008_credito_consultas.sql — Consultas para las pantallas de crédito:
-- Cuentas de Crédito, Registro de Pagos y Estado de Cuenta.
-- Devuelven datos ya resumidos (poco tráfico).
-- =====================================================================

-- Lista de cuentas con saldo, disponible, ventas pendientes y vencidas
create or replace function public.creditos_resumen(p_q text default null, p_estado text default null)
returns table (
  cuenta_id uuid, cliente_id uuid, codigo text, nombre text, nit text, telefono text, direccion text,
  limite numeric, saldo numeric, disponible numeric, dias_credito integer, estado text, notas text,
  apertura timestamptz, ventas_pendientes bigint, ventas_vencidas bigint, monto_vencido numeric,
  proximo_vencimiento date, ultimo_abono timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_permiso('credito.ver');
  v_tok text[] := public.tokens_busqueda(p_q);
begin
  return query
  select cc.id, c.id, c.codigo, c.nombre, c.nit, c.telefono, c.direccion,
         cc.limite, cc.saldo,
         case when cc.limite is null then null else cc.limite - cc.saldo end,
         cc.dias_credito, cc.estado, cc.notas, cc.created_at,
         coalesce(p.pendientes, 0), coalesce(p.vencidas, 0), coalesce(p.monto_vencido, 0),
         p.proximo, (select max(a.fecha) from public.abonos a where a.cuenta_id = cc.id and a.estado = 'REGISTRADO')
  from public.cuentas_credito cc
  join public.clientes c on c.id = cc.cliente_id
  left join lateral (
    select count(*) as pendientes,
           count(*) filter (where v.fecha_vencimiento < current_date) as vencidas,
           coalesce(sum(v.saldo_pendiente) filter (where v.fecha_vencimiento < current_date), 0) as monto_vencido,
           min(v.fecha_vencimiento) as proximo
    from public.ventas v
    where v.cuenta_credito_id = cc.id and v.tipo_pago = 'CREDITO' and v.estado = 'COMPLETADA' and v.saldo_pendiente > 0
  ) p on true
  where cc.negocio_id = v_neg
    and (p_estado is null or cc.estado = p_estado)
    and (cardinality(v_tok) = 0
         or not exists (select 1 from unnest(v_tok) t where c.texto_busqueda not like '%' || t || '%'))
  order by cc.saldo desc, c.nombre;
end $$;

-- Estado de cuenta completo de un cliente: cuenta, ventas al crédito y abonos
create or replace function public.estado_cuenta(p_cliente uuid, p_desde date default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_permiso('credito.ver');
  v_res jsonb;
begin
  select jsonb_build_object(
    'cliente', jsonb_build_object('id', c.id, 'codigo', c.codigo, 'nombre', c.nombre, 'nit', c.nit,
                                  'telefono', c.telefono, 'direccion', c.direccion),
    'cuenta', (select jsonb_build_object('id', cc.id, 'limite', cc.limite, 'saldo', cc.saldo,
                                         'disponible', case when cc.limite is null then null else cc.limite - cc.saldo end,
                                         'dias_credito', cc.dias_credito, 'estado', cc.estado,
                                         'notas', cc.notas, 'apertura', cc.created_at)
               from public.cuentas_credito cc where cc.negocio_id = v_neg and cc.cliente_id = c.id),
    'ventas', coalesce((
       select jsonb_agg(jsonb_build_object(
                'id', v.id, 'folio', v.folio, 'fecha', v.fecha, 'total', v.total,
                'saldo_pendiente', v.saldo_pendiente, 'fecha_vencimiento', v.fecha_vencimiento,
                'estado', v.estado, 'vencida', v.estado = 'COMPLETADA' and v.saldo_pendiente > 0 and v.fecha_vencimiento < current_date,
                'items', (select count(*) from public.venta_detalle d where d.venta_id = v.id),
                'abonado', coalesce((select sum(ap.monto) from public.abono_aplicaciones ap
                                     join public.abonos a on a.id = ap.abono_id
                                     where ap.venta_id = v.id and a.estado = 'REGISTRADO'), 0))
              order by v.fecha)
       from public.ventas v
       where v.negocio_id = v_neg and v.cliente_id = c.id and v.tipo_pago = 'CREDITO'
         and (p_desde is null or v.fecha >= p_desde or v.saldo_pendiente > 0)), '[]'::jsonb),
    'abonos', coalesce((
       select jsonb_agg(jsonb_build_object(
                'id', a.id, 'folio', a.folio, 'fecha', a.fecha, 'monto', a.monto, 'metodo_pago', a.metodo_pago,
                'referencia', a.referencia, 'notas', a.notas, 'estado', a.estado, 'motivo_anulacion', a.motivo_anulacion,
                'recibido_por', (select u.nombre from public.usuarios u where u.id = a.usuario_id),
                'aplicado', (select coalesce(jsonb_agg(jsonb_build_object('venta', v.folio, 'monto', ap.monto)), '[]'::jsonb)
                             from public.abono_aplicaciones ap join public.ventas v on v.id = ap.venta_id
                             where ap.abono_id = a.id))
              order by a.fecha)
       from public.abonos a
       where a.negocio_id = v_neg and a.cliente_id = c.id and (p_desde is null or a.fecha >= p_desde)), '[]'::jsonb)
  )
  into v_res
  from public.clientes c
  where c.id = p_cliente and c.negocio_id = v_neg;

  if v_res is null then raise exception 'Cliente no encontrado'; end if;
  return v_res;
end $$;

-- Últimos abonos del negocio (para la pantalla de pagos)
create or replace function public.abonos_recientes(p_limite int default 10)
returns table (id uuid, folio text, fecha timestamptz, cliente text, cliente_id uuid, monto numeric,
               metodo_pago text, referencia text, estado text, recibido_por text)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('credito.ver');
begin
  return query
  select a.id, a.folio, a.fecha, c.nombre, c.id, a.monto, a.metodo_pago, a.referencia, a.estado, u.nombre
  from public.abonos a
  join public.clientes c on c.id = a.cliente_id
  left join public.usuarios u on u.id = a.usuario_id
  where a.negocio_id = v_neg
  order by a.fecha desc
  limit greatest(1, least(p_limite, 100));
end $$;

revoke execute on function public.creditos_resumen(text, text) from public, anon;
revoke execute on function public.estado_cuenta(uuid, date) from public, anon;
revoke execute on function public.abonos_recientes(int) from public, anon;
grant execute on function public.creditos_resumen(text, text) to authenticated, service_role;
grant execute on function public.estado_cuenta(uuid, date) to authenticated, service_role;
grant execute on function public.abonos_recientes(int) to authenticated, service_role;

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

-- >>>>>>>>>>>>>>>>>>>> 0023_corte_caja.sql
-- =====================================================================
--  0023 · Corte de caja
--  Al cerrar el turno o el día: efectivo que DEBERÍA haber en caja contra el
--  efectivo CONTADO, con la diferencia y quién hizo el corte. Por sucursal.
--
--  Efectivo esperado = fondo inicial
--                    + ventas al contado en efectivo
--                    + abonos de crédito en efectivo
--                    − gastos pagados en efectivo
--                    − devoluciones de ventas al contado
--                    − ventas en efectivo de periodos anteriores anuladas en este periodo
--                    − abonos en efectivo de periodos anteriores anulados en este periodo
--  El periodo va desde el corte anterior de la sucursal (o el inicio del día si
--  es el primero) hasta el momento del corte. Tarjeta, transferencia y cuotas
--  se muestran aparte, solo como información.
-- =====================================================================

insert into public.permisos_catalogo (clave, modulo, descripcion, orden)
values ('caja.corte', 'Caja', 'Hacer y ver cortes de caja', 95)
on conflict (clave) do nothing;

create table if not exists public.cortes_caja (
  id                 uuid primary key default gen_random_uuid(),
  negocio_id         uuid not null references public.negocios(id) on delete cascade,
  sucursal_id        uuid not null references public.sucursales(id),
  folio              text not null,
  desde              timestamptz not null,
  hasta              timestamptz not null,
  fondo_inicial      numeric(14,2) not null default 0,
  ventas_efectivo    numeric(14,2) not null default 0,
  abonos_efectivo    numeric(14,2) not null default 0,
  gastos_efectivo    numeric(14,2) not null default 0,
  devoluciones       numeric(14,2) not null default 0,
  anulaciones        numeric(14,2) not null default 0,
  esperado           numeric(14,2) not null,
  contado            numeric(14,2) not null,
  diferencia         numeric(14,2) not null,
  queda_en_caja      numeric(14,2) not null default 0,   -- fondo para el siguiente turno
  otros_metodos      jsonb not null default '{}'::jsonb, -- tarjeta, transferencia, cuotas (informativo)
  conteo             jsonb,                              -- billetes y monedas contados (opcional)
  notas              text,
  usuario_id         uuid references public.usuarios(id),
  created_at         timestamptz not null default now(),
  unique (negocio_id, folio)
);
create index if not exists cortes_caja_suc on public.cortes_caja (negocio_id, sucursal_id, hasta desc);

alter table public.cortes_caja enable row level security;
drop policy if exists sel on public.cortes_caja;
create policy sel on public.cortes_caja for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('caja.corte'));
grant select on public.cortes_caja to authenticated;   -- se crean solo con registrar_corte()

-- Cálculo del corte en un momento dado (lo usan la vista previa y el registro)
create or replace function public._calcular_corte(p_neg uuid, p_suc uuid, p_hasta timestamptz)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_ult    public.cortes_caja;
  v_desde  timestamptz;
  v_tz     text := coalesce((select zona_horaria from public.negocios where id = p_neg), 'America/Guatemala');
  v_ventas numeric; v_nv int; v_abonos numeric; v_na int; v_gastos numeric; v_ng int;
  v_dev numeric; v_nd int; v_anv numeric; v_ana numeric; v_otros jsonb;
begin
  select * into v_ult from public.cortes_caja
   where negocio_id = p_neg and sucursal_id = p_suc order by hasta desc limit 1;
  -- Primer corte: desde el inicio del día (hora del negocio)
  v_desde := coalesce(v_ult.hasta, date_trunc('day', p_hasta at time zone v_tz) at time zone v_tz);

  select coalesce(sum(total), 0), count(*) into v_ventas, v_nv from public.ventas
   where negocio_id = p_neg and sucursal_id = p_suc and tipo_pago = 'CONTADO'
     and coalesce(upper(metodo_pago), 'EFECTIVO') = 'EFECTIVO'
     and fecha > v_desde and fecha <= p_hasta
     and (estado = 'COMPLETADA' or anulada_en > p_hasta);

  select coalesce(sum(monto), 0), count(*) into v_abonos, v_na from public.abonos
   where negocio_id = p_neg and sucursal_id = p_suc and upper(metodo_pago) = 'EFECTIVO'
     and fecha > v_desde and fecha <= p_hasta
     and (estado = 'REGISTRADO' or anulado_en > p_hasta);

  select coalesce(sum(monto), 0), count(*) into v_gastos, v_ng from public.gastos
   where negocio_id = p_neg and (sucursal_id = p_suc or sucursal_id is null)
     and upper(metodo_pago) = 'EFECTIVO' and estado = 'REGISTRADO'
     and created_at > v_desde and created_at <= p_hasta;

  select coalesce(sum(d.monto), 0), count(*) into v_dev, v_nd
    from public.devoluciones d join public.ventas v on v.id = d.venta_id
   where d.negocio_id = p_neg and v.sucursal_id = p_suc and v.tipo_pago = 'CONTADO'
     and coalesce(upper(v.metodo_pago), 'EFECTIVO') = 'EFECTIVO'
     and d.created_at > v_desde and d.created_at <= p_hasta;

  -- Dinero que ya se había contado en un corte anterior y se devolvió al anular
  select coalesce(sum(total), 0) into v_anv from public.ventas
   where negocio_id = p_neg and sucursal_id = p_suc and tipo_pago = 'CONTADO'
     and coalesce(upper(metodo_pago), 'EFECTIVO') = 'EFECTIVO'
     and estado = 'ANULADA' and fecha <= v_desde and anulada_en > v_desde and anulada_en <= p_hasta;
  select coalesce(sum(monto), 0) into v_ana from public.abonos
   where negocio_id = p_neg and sucursal_id = p_suc and upper(metodo_pago) = 'EFECTIVO'
     and estado = 'ANULADO' and fecha <= v_desde and anulado_en > v_desde and anulado_en <= p_hasta;

  -- Otras formas de pago (solo informativo)
  select coalesce(jsonb_object_agg(metodo, total), '{}'::jsonb) into v_otros from (
    select case when tipo_pago = 'CUOTAS' then 'CUOTAS' else upper(metodo_pago) end as metodo, sum(total) as total
      from public.ventas
     where negocio_id = p_neg and sucursal_id = p_suc and tipo_pago in ('CONTADO', 'CUOTAS') and estado = 'COMPLETADA'
       and (tipo_pago = 'CUOTAS' or coalesce(upper(metodo_pago), 'EFECTIVO') <> 'EFECTIVO')
       and fecha > v_desde and fecha <= p_hasta
     group by 1
    union all
    select 'ABONOS ' || upper(metodo_pago), sum(monto) from public.abonos
     where negocio_id = p_neg and sucursal_id = p_suc and upper(metodo_pago) <> 'EFECTIVO' and estado = 'REGISTRADO'
       and fecha > v_desde and fecha <= p_hasta
     group by 1) x;

  return jsonb_build_object(
    'desde', v_desde, 'hasta', p_hasta, 'es_primero', v_ult.id is null,
    'fondo_sugerido', coalesce(v_ult.queda_en_caja, 0),
    'ventas_efectivo', v_ventas, 'n_ventas', v_nv,
    'abonos_efectivo', v_abonos, 'n_abonos', v_na,
    'gastos_efectivo', v_gastos, 'n_gastos', v_ng,
    'devoluciones', v_dev, 'n_devoluciones', v_nd,
    'anulaciones', v_anv + v_ana,
    'otros_metodos', v_otros);
end $$;
revoke all on function public._calcular_corte(uuid, uuid, timestamptz) from public, anon, authenticated;

-- Vista previa del corte (no guarda nada)
create or replace function public.corte_preview(p_sucursal uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('caja.corte');
begin
  if not public.puedo_sucursal(p_sucursal) then
    raise exception 'No tienes acceso a esta sucursal' using errcode = '42501';
  end if;
  return public._calcular_corte(v_neg, p_sucursal, now());
end $$;

-- Registrar el corte: el esperado se vuelve a calcular en el servidor
create or replace function public.registrar_corte(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg    uuid := public.exigir_permiso('caja.corte');
  v_suc    uuid := (p->>'sucursal_id')::uuid;
  v_c      jsonb;
  v_fondo  numeric := round(coalesce((p->>'fondo_inicial')::numeric, 0), 2);
  v_cont   numeric := round((p->>'contado')::numeric, 2);
  v_queda  numeric := round(coalesce((p->>'queda_en_caja')::numeric, 0), 2);
  v_esp    numeric;
  r        public.cortes_caja;
begin
  if not public.puedo_sucursal(v_suc) then
    raise exception 'No tienes acceso a esta sucursal' using errcode = '42501';
  end if;
  if v_cont is null or v_cont < 0 then raise exception 'Escribe el efectivo contado'; end if;
  if v_fondo < 0 or v_queda < 0 then raise exception 'Los montos no pueden ser negativos'; end if;
  if v_queda > v_cont then raise exception 'Lo que queda en caja no puede ser mayor que lo contado'; end if;

  -- Un corte a la vez por sucursal
  perform pg_advisory_xact_lock(hashtext('corte_caja:' || v_suc::text));
  v_c := public._calcular_corte(v_neg, v_suc, now());
  v_esp := v_fondo + (v_c->>'ventas_efectivo')::numeric + (v_c->>'abonos_efectivo')::numeric
         - (v_c->>'gastos_efectivo')::numeric - (v_c->>'devoluciones')::numeric - (v_c->>'anulaciones')::numeric;

  insert into public.cortes_caja (negocio_id, sucursal_id, folio, desde, hasta, fondo_inicial, ventas_efectivo, abonos_efectivo,
    gastos_efectivo, devoluciones, anulaciones, esperado, contado, diferencia, queda_en_caja, otros_metodos, conteo, notas, usuario_id)
  values (v_neg, v_suc, public.siguiente_folio(v_neg, 'corte', 'CC'), (v_c->>'desde')::timestamptz, (v_c->>'hasta')::timestamptz,
    v_fondo, (v_c->>'ventas_efectivo')::numeric, (v_c->>'abonos_efectivo')::numeric, (v_c->>'gastos_efectivo')::numeric,
    (v_c->>'devoluciones')::numeric, (v_c->>'anulaciones')::numeric, v_esp, v_cont, v_cont - v_esp, v_queda,
    v_c->'otros_metodos', p->'conteo', nullif(trim(p->>'notas'), ''), auth.uid())
  returning * into r;

  perform public.auditar(v_neg, 'corte_caja', 'cortes_caja', r.id::text,
    jsonb_build_object('folio', r.folio, 'esperado', r.esperado, 'contado', r.contado, 'diferencia', r.diferencia));
  return to_jsonb(r) || jsonb_build_object('usuario', (select nombre from public.usuarios where id = auth.uid()),
                                           'sucursal', (select nombre from public.sucursales where id = v_suc));
end $$;

-- Historial de cortes
create or replace function public.lista_cortes(p_sucursal uuid default null, p_limite int default 100)
returns table (id uuid, folio text, sucursal text, desde timestamptz, hasta timestamptz, fondo_inicial numeric,
               ventas_efectivo numeric, abonos_efectivo numeric, gastos_efectivo numeric, devoluciones numeric, anulaciones numeric,
               esperado numeric, contado numeric, diferencia numeric, queda_en_caja numeric, otros_metodos jsonb, notas text, usuario text)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('caja.corte');
begin
  return query
    select c.id, c.folio, s.nombre, c.desde, c.hasta, c.fondo_inicial, c.ventas_efectivo, c.abonos_efectivo, c.gastos_efectivo,
           c.devoluciones, c.anulaciones, c.esperado, c.contado, c.diferencia, c.queda_en_caja, c.otros_metodos, c.notas, u.nombre
      from public.cortes_caja c
      join public.sucursales s on s.id = c.sucursal_id
      left join public.usuarios u on u.id = c.usuario_id
     where c.negocio_id = v_neg and (p_sucursal is null or c.sucursal_id = p_sucursal)
       and public.puedo_sucursal(c.sucursal_id)
     order by c.hasta desc
     limit greatest(1, least(p_limite, 500));
end $$;

revoke all on function public.corte_preview(uuid), public.registrar_corte(jsonb), public.lista_cortes(uuid, int) from public, anon;
grant execute on function public.corte_preview(uuid), public.registrar_corte(jsonb), public.lista_cortes(uuid, int) to authenticated;

-- El respaldo del negocio incluye los cortes de caja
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
    'envios','envio_detalle','categorias_gasto','gastos','cortes_caja','auditoria']
  loop
    execute format('select coalesce(jsonb_agg(to_jsonb(x)), ''[]''::jsonb) from public.%I x where x.negocio_id = $1', t)
      into v_tab using v_neg;
    v_res := v_res || jsonb_build_object(t, v_tab);
  end loop;
  perform public.auditar(v_neg, 'exportar_negocio', null, null, null);
  return v_res;
end $$;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0024_ventas_sin_conexion.sql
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

-- >>>>>>>>>>>>>>>>>>>> 0028_estadisticas.sql
-- =====================================================================
--  0028 · Estadísticas por cliente y por producto (resumen_ventas.html)
--  Devuelve cada línea vendida del período (ventas completadas, sin lo
--  devuelto) con su inversión calculada con PEPS/FIFO GLOBAL, igual que el
--  sistema anterior: los lotes de ingreso de cada producto se ordenan del
--  más antiguo al más nuevo y las ventas del período los van consumiendo en
--  orden de fecha. Las unidades sin lote con costo no suman inversión.
--  El navegador agrupa por cliente o por producto; los costos se calculan
--  aquí para no tener que descargar todos los ingresos.
-- =====================================================================
create or replace function public.estadisticas_ventas(
  p_desde timestamptz, p_hasta timestamptz, p_sucursal uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_permiso('reportes.ver');
  v_res jsonb;
begin
  if p_hasta <= p_desde then raise exception 'La fecha inicio no puede ser mayor que la fecha fin'; end if;
  with lin as (
    select d.id, x.id as venta, x.folio, x.fecha, x.tipo_pago, x.cliente_id, d.producto_id,
           (d.cantidad - d.cantidad_devuelta) as cant, d.precio_final,
           round((d.cantidad - d.cantidad_devuelta) * d.precio_final, 2) as total
    from public.ventas x
    join public.venta_detalle d on d.venta_id = x.id
    where x.negocio_id = v_neg and x.estado = 'COMPLETADA'
      and x.fecha >= p_desde and x.fecha < p_hasta
      and (p_sucursal is null or x.sucursal_id = p_sucursal)
      and d.cantidad - d.cantidad_devuelta > 0
  ),
  acum as (   -- tramo de unidades que consume cada línea: (fin - cant, fin]
    select l.*, sum(l.cant) over (partition by l.producto_id order by l.fecha, l.folio, l.id
                                  rows unbounded preceding) as fin
    from lin l
  ),
  lotes as (  -- tramo de unidades de cada lote: (l_fin - cantidad, l_fin]
    select d.producto_id, d.cantidad, d.costo_unitario,
           sum(d.cantidad) over (partition by d.producto_id order by c.fecha, d.linea
                                 rows unbounded preceding) as l_fin
    from public.compra_detalle d
    join public.compras c on c.id = d.compra_id
    where c.negocio_id = v_neg and c.estado = 'REGISTRADA' and d.cantidad > 0 and d.costo_unitario > 0
      and d.producto_id in (select producto_id from lin)
  ),
  inv as (
    select a.id,
           coalesce(sum(greatest(0, least(a.fin, l.l_fin) - greatest(a.fin - a.cant, l.l_fin - l.cantidad))
                        * l.costo_unitario), 0) as inversion
    from acum a left join lotes l on l.producto_id = a.producto_id
    group by a.id
  )
  select jsonb_build_object(
    'lineas', coalesce((
      select jsonb_agg(jsonb_build_object(
               'v', a.venta, 'f', a.folio, 't', a.fecha, 'tp', a.tipo_pago, 'c', a.cliente_id, 'p', a.producto_id,
               'q', a.cant, 'pu', a.precio_final, 'tot', a.total, 'inv', round(i.inversion, 4))
             order by a.fecha desc)
      from acum a join inv i on i.id = a.id), '[]'::jsonb),
    'clientes', coalesce((
      select jsonb_object_agg(c.id, jsonb_build_object('n', c.nombre, 'cod', c.codigo, 'tel', c.telefono,
               'nit', c.nit, 'email', c.email, 'cf', c.es_consumidor_final))
      from public.clientes c where c.id in (select cliente_id from lin)), '{}'::jsonb),
    'productos', coalesce((
      select jsonb_object_agg(p.id, jsonb_build_object('n', p.nombre, 'cod', p.codigo, 'm', p.marca))
      from public.productos p where p.id in (select producto_id from lin)), '{}'::jsonb)
  ) into v_res;
  return v_res;
end $$;
revoke execute on function public.estadisticas_ventas(timestamptz, timestamptz, uuid) from public, anon;
grant execute on function public.estadisticas_ventas(timestamptz, timestamptz, uuid) to authenticated;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0029_cotizacion_precios_libres.sql
-- =====================================================================
--  0029 · Precios libres en cotizaciones (como el sistema anterior)
--  Al crear o editar una cotización se puede cambiar el precio de cada
--  producto sin permiso especial ni autorización. Si es en cuotas, el
--  recargo del plan se suma al precio de cada producto (igual que antes).
--  guardar_cotizacion queda igual que en 0004, sin la revisión de permiso.
-- =====================================================================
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
    if v_precio < 0 then raise exception 'Precio no válido para "%"', pr.nombre; end if;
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

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0030_permisos_por_pantalla.sql
-- =====================================================================
--  0030 · Permisos por pantalla: cada pantalla trae lo que necesita
--  Antes, cada permiso protegía un tipo de dato y no una pantalla: quien
--  podía "Registrar ventas" pero no tenía "Ver productos" ni "Ver clientes"
--  entraba a Ventas sin catálogo ni stock. Ahora las consultas de apoyo
--  aceptan cualquiera de los permisos de las pantallas que las usan.
--  Los costos siguen protegidos (catalogo_productos no los incluye).
--   · Productos y existencias (sin costos): Ver productos, Crear/editar
--     productos, Registrar ventas, Crear cotizaciones, Ver/registrar
--     ingresos, Ver inventario, Crear envíos.
--   · Clientes: Ver/editar clientes, Registrar ventas, Crear cotizaciones,
--     Ver cuentas de crédito, Registrar abonos, Abrir cuentas de crédito.
--   · Pagos Crédito: Registrar abonos ya no exige además "Ver cuentas".
--   · Cuenta de crédito del cliente al vender: también "Vender al crédito".
--   · Proveedores y nombres de productos en Ingresos: también con los
--     permisos de Ingresos.
-- =====================================================================

-- ¿Tiene al menos uno de estos permisos? (el administrador los tiene todos)
create or replace function public.puede_alguno(p_permisos text[])
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1
    from public.usuarios u
    join public.roles r on r.id = u.rol_id
    where u.id = auth.uid() and u.activo
      and ( r.es_admin
            or exists (select 1 from public.rol_permisos rp
                       where rp.rol_id = r.id and rp.permiso = any (p_permisos)) )
  )
$$;

create or replace function public.exigir_alguno(p_permisos text[])
returns uuid language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.mi_negocio();
begin
  if v_neg is null then
    raise exception 'Sesión no válida o usuario inactivo' using errcode = '42501';
  end if;
  if not public.puede_alguno(p_permisos) then
    raise exception 'No tienes permiso para esta acción (%)', p_permisos[1] using errcode = '42501';
  end if;
  return v_neg;
end $$;

-- catalogo_productos: antes exigía solo productos.ver
create or replace function public.catalogo_productos(p_desde timestamptz default null)
returns table (id uuid, codigo text, codigo_barras text, nombre text, marca text, categoria_id uuid,
               precio_venta numeric, precio_minimo numeric, stock_minimo numeric, activo boolean,
               updated_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_alguno(array['productos.ver','productos.editar','ventas.crear','cotizaciones.crear','compras.ver','compras.crear','inventario.ver','envios.gestionar']);
begin
  return query
  select p.id, p.codigo, p.codigo_barras, p.nombre, p.marca, p.categoria_id, p.precio_venta,
         p.precio_minimo, p.stock_minimo, p.activo, p.updated_at
  from public.productos p
  where p.negocio_id = v_neg and (p_desde is null or p.updated_at > p_desde)
  order by p.updated_at;
end $$;

-- stock_sucursal: antes exigía solo productos.ver
create or replace function public.stock_sucursal(p_sucursal uuid)
returns table (producto_id uuid, cantidad numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_alguno(array['productos.ver','productos.editar','ventas.crear','cotizaciones.crear','compras.ver','compras.crear','inventario.ver','envios.gestionar']);
begin
  return query
  select s.producto_id, s.cantidad from public.stock s
  where s.negocio_id = v_neg and s.sucursal_id = p_sucursal;
end $$;

-- buscar_productos: antes exigía solo productos.ver
create or replace function public.buscar_productos(
  p_q text, p_sucursal uuid default null, p_limite int default 15, p_solo_activos boolean default true)
returns table (id uuid, codigo text, codigo_barras text, nombre text, marca text,
               precio_venta numeric, precio_minimo numeric, stock numeric, stock_total numeric)
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_neg uuid := public.exigir_alguno(array['productos.ver','productos.editar','ventas.crear','cotizaciones.crear','compras.ver','compras.crear','inventario.ver','envios.gestionar']);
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

-- catalogo_clientes: antes exigía solo clientes.ver
create or replace function public.catalogo_clientes(p_desde timestamptz default null)
returns table (id uuid, codigo text, nombre text, nit text, telefono text, email text, direccion text,
               es_consumidor_final boolean, activo boolean, updated_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_alguno(array['clientes.ver','clientes.editar','ventas.crear','cotizaciones.crear','credito.ver','credito.abonar','credito.gestionar']);
begin
  return query
  select c.id, c.codigo, c.nombre, c.nit, c.telefono, c.email, c.direccion, c.es_consumidor_final,
         c.activo, c.updated_at
  from public.clientes c
  where c.negocio_id = v_neg and (p_desde is null or c.updated_at > p_desde)
  order by c.updated_at;
end $$;

-- clientes_similares: antes exigía solo clientes.ver
create or replace function public.clientes_similares(p_nombre text, p_nit text default null)
returns table (id uuid, codigo text, nombre text, nit text, telefono text, motivo text)
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_neg uuid := public.exigir_alguno(array['clientes.ver','clientes.editar','ventas.crear','cotizaciones.crear','credito.ver','credito.abonar','credito.gestionar']);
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

-- abonos_recientes: antes exigía solo credito.ver
create or replace function public.abonos_recientes(p_limite int default 10)
returns table (id uuid, folio text, fecha timestamptz, cliente text, cliente_id uuid, monto numeric,
               metodo_pago text, referencia text, estado text, recibido_por text)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_alguno(array['credito.ver','credito.abonar']);
begin
  return query
  select a.id, a.folio, a.fecha, c.nombre, c.id, a.monto, a.metodo_pago, a.referencia, a.estado, u.nombre
  from public.abonos a
  join public.clientes c on c.id = a.cliente_id
  left join public.usuarios u on u.id = a.usuario_id
  where a.negocio_id = v_neg
  order by a.fecha desc
  limit greatest(1, least(p_limite, 100));
end $$;

-- creditos_resumen: antes exigía solo credito.ver
create or replace function public.creditos_resumen(p_q text default null, p_estado text default null)
returns table (
  cuenta_id uuid, cliente_id uuid, codigo text, nombre text, nit text, telefono text, direccion text,
  limite numeric, saldo numeric, disponible numeric, dias_credito integer, estado text, notas text,
  apertura timestamptz, ventas_pendientes bigint, ventas_vencidas bigint, monto_vencido numeric,
  proximo_vencimiento date, ultimo_abono timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_alguno(array['credito.ver','credito.abonar']);
  v_tok text[] := public.tokens_busqueda(p_q);
begin
  return query
  select cc.id, c.id, c.codigo, c.nombre, c.nit, c.telefono, c.direccion,
         cc.limite, cc.saldo,
         case when cc.limite is null then null else cc.limite - cc.saldo end,
         cc.dias_credito, cc.estado, cc.notas, cc.created_at,
         coalesce(p.pendientes, 0), coalesce(p.vencidas, 0), coalesce(p.monto_vencido, 0),
         p.proximo, (select max(a.fecha) from public.abonos a where a.cuenta_id = cc.id and a.estado = 'REGISTRADO')
  from public.cuentas_credito cc
  join public.clientes c on c.id = cc.cliente_id
  left join lateral (
    select count(*) as pendientes,
           count(*) filter (where v.fecha_vencimiento < current_date) as vencidas,
           coalesce(sum(v.saldo_pendiente) filter (where v.fecha_vencimiento < current_date), 0) as monto_vencido,
           min(v.fecha_vencimiento) as proximo
    from public.ventas v
    where v.cuenta_credito_id = cc.id and v.tipo_pago = 'CREDITO' and v.estado = 'COMPLETADA' and v.saldo_pendiente > 0
  ) p on true
  where cc.negocio_id = v_neg
    and (p_estado is null or cc.estado = p_estado)
    and (cardinality(v_tok) = 0
         or not exists (select 1 from unnest(v_tok) t where c.texto_busqueda not like '%' || t || '%'))
  order by cc.saldo desc, c.nombre;
end $$;

-- estado_cuenta: antes exigía solo credito.ver (Pagos Crédito lo usa para elegir ventas)
create or replace function public.estado_cuenta(p_cliente uuid, p_desde date default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_alguno(array['credito.ver','credito.abonar']);
  v_res jsonb;
begin
  select jsonb_build_object(
    'cliente', jsonb_build_object('id', c.id, 'codigo', c.codigo, 'nombre', c.nombre, 'nit', c.nit,
                                  'telefono', c.telefono, 'direccion', c.direccion),
    'cuenta', (select jsonb_build_object('id', cc.id, 'limite', cc.limite, 'saldo', cc.saldo,
                                         'disponible', case when cc.limite is null then null else cc.limite - cc.saldo end,
                                         'dias_credito', cc.dias_credito, 'estado', cc.estado,
                                         'notas', cc.notas, 'apertura', cc.created_at)
               from public.cuentas_credito cc where cc.negocio_id = v_neg and cc.cliente_id = c.id),
    'ventas', coalesce((
       select jsonb_agg(jsonb_build_object(
                'id', v.id, 'folio', v.folio, 'fecha', v.fecha, 'total', v.total,
                'saldo_pendiente', v.saldo_pendiente, 'fecha_vencimiento', v.fecha_vencimiento,
                'estado', v.estado, 'vencida', v.estado = 'COMPLETADA' and v.saldo_pendiente > 0 and v.fecha_vencimiento < current_date,
                'items', (select count(*) from public.venta_detalle d where d.venta_id = v.id),
                'abonado', coalesce((select sum(ap.monto) from public.abono_aplicaciones ap
                                     join public.abonos a on a.id = ap.abono_id
                                     where ap.venta_id = v.id and a.estado = 'REGISTRADO'), 0))
              order by v.fecha)
       from public.ventas v
       where v.negocio_id = v_neg and v.cliente_id = c.id and v.tipo_pago = 'CREDITO'
         and (p_desde is null or v.fecha >= p_desde or v.saldo_pendiente > 0)), '[]'::jsonb),
    'abonos', coalesce((
       select jsonb_agg(jsonb_build_object(
                'id', a.id, 'folio', a.folio, 'fecha', a.fecha, 'monto', a.monto, 'metodo_pago', a.metodo_pago,
                'referencia', a.referencia, 'notas', a.notas, 'estado', a.estado, 'motivo_anulacion', a.motivo_anulacion,
                'recibido_por', (select u.nombre from public.usuarios u where u.id = a.usuario_id),
                'aplicado', (select coalesce(jsonb_agg(jsonb_build_object('venta', v.folio, 'monto', ap.monto)), '[]'::jsonb)
                             from public.abono_aplicaciones ap join public.ventas v on v.id = ap.venta_id
                             where ap.abono_id = a.id))
              order by a.fecha)
       from public.abonos a
       where a.negocio_id = v_neg and a.cliente_id = c.id and (p_desde is null or a.fecha >= p_desde)), '[]'::jsonb)
  )
  into v_res
  from public.clientes c
  where c.id = p_cliente and c.negocio_id = v_neg;

  if v_res is null then raise exception 'Cliente no encontrado'; end if;
  return v_res;
end $$;

create or replace function public.catalogo_conteo()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.mi_negocio();
begin
  if v_neg is null then raise exception 'Sesión no válida' using errcode = '42501'; end if;
  return jsonb_build_object(
    'productos', case when public.puede_alguno(array['productos.ver','productos.editar','ventas.crear','cotizaciones.crear','compras.ver','compras.crear','inventario.ver','envios.gestionar'])
                      then (select count(*) from public.productos where negocio_id = v_neg) end,
    'clientes',  case when public.puede_alguno(array['clientes.ver','clientes.editar','ventas.crear','cotizaciones.crear','credito.ver','credito.abonar','credito.gestionar'])
                      then (select count(*) from public.clientes where negocio_id = v_neg) end);
end $$;

-- Lectura directa de tablas
drop policy if exists sel on public.productos;
create policy sel on public.productos for select to authenticated
  using (negocio_id = public.mi_negocio()
         and public.puede_alguno(array['productos.editar','inventario.ver_costos','compras.ver','compras.crear']));

drop policy if exists sel on public.clientes;
create policy sel on public.clientes for select to authenticated
  using (negocio_id = public.mi_negocio()
         and public.puede_alguno(array['clientes.ver','clientes.editar','ventas.crear','cotizaciones.crear','credito.ver','credito.abonar','credito.gestionar']));

drop policy if exists sel on public.proveedores;
create policy sel on public.proveedores for select to authenticated
  using (negocio_id = public.mi_negocio()
         and public.puede_alguno(array['proveedores.ver','proveedores.editar','compras.ver','compras.crear']));

drop policy if exists sel on public.cuentas_credito;
create policy sel on public.cuentas_credito for select to authenticated
  using (negocio_id = public.mi_negocio()
         and public.puede_alguno(array['credito.ver','credito.vender','credito.abonar','credito.gestionar']));

drop policy if exists sel on public.abonos;
create policy sel on public.abonos for select to authenticated
  using (negocio_id = public.mi_negocio() and public.puede_alguno(array['credito.ver','credito.abonar']));

drop policy if exists sel on public.abono_aplicaciones;
create policy sel on public.abono_aplicaciones for select to authenticated
  using (negocio_id = public.mi_negocio() and public.puede_alguno(array['credito.ver','credito.abonar']));

update public.permisos_catalogo set descripcion = 'Consultar productos y existencias (sin costos)' where clave = 'productos.ver';

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0031_cliente_sin_permiso_editar.sql
-- =====================================================================
--  0031 · Cliente reconocido al vender sin permiso de editar clientes
--  Crear un cliente nuevo al vender no requiere permiso extra. Modificar
--  los datos de un cliente que ya existe sí requiere "Crear y editar
--  clientes". Si el cliente no se eligió de la lista sino que se reconoció
--  por su NIT o su nombre, y quien vende no puede editar clientes, ahora se
--  usa tal como está en lugar de rechazar la venta.
--  _resolver_cliente queda igual que en 0025, con ese cambio.
-- =====================================================================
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
    -- Reconocido por NIT o nombre (no elegido de la lista): sus datos se actualizan
    -- solo si quien vende puede editar clientes; si no, se usa tal como está.
    if public.tengo_permiso('clientes.editar') then
      perform public._actualizar_cliente_desde_venta(p_negocio, v, p->'cliente');
    end if;
    return v;
  end if;

  -- 3) Cliente nuevo (registrar la venta o cotización basta para crearlo)
  insert into public.clientes (negocio_id, codigo, nombre, nit, telefono, direccion, email)
  values (p_negocio, '', v_nom, v_nit, nullif(trim(p->'cliente'->>'telefono'), ''),
          nullif(trim(p->'cliente'->>'direccion'), ''), nullif(trim(p->'cliente'->>'email'), ''))
  returning id into v;
  return v;
end $$;
revoke execute on function public._resolver_cliente(uuid, jsonb) from public, anon, authenticated;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0032_pantallas_independientes.sql
-- =====================================================================
--  0032 · Cada pestaña funciona sola
--  Convertir una cotización en venta (también al crédito, si el cliente
--  tiene cuenta) solo requiere "Convertir cotización en venta"; ya no exige
--  además los permisos de la pestaña Ventas. El límite de crédito se sigue
--  respetando (exceder requiere permiso o autorización de un encargado).
--  registrar_venta queda igual que en 0026, con esos dos cambios.
-- =====================================================================
create or replace function public.registrar_venta(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  -- Al convertir una cotización basta con poder convertirla (la pestaña Cotizaciones funciona sola)
  v_neg       uuid := public.exigir_alguno(case when coalesce(current_setting('app.precios_cotizacion', true), '') = 'on'
                                                 then array['ventas.crear', 'cotizaciones.convertir']
                                                 else array['ventas.crear'] end);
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
    if not v_de_cotizacion then
      perform public.exigir_permiso('credito.vender');
    end if;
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

-- >>>>>>>>>>>>>>>>>>>> 0033_endurecer_seguridad.sql
-- =====================================================================
--  0033 · Endurecimiento de seguridad (resultado de las pruebas de seguridad)
--  1. Ningún número guardado puede ser "NaN" ni infinito. Antes, una llamada
--     directa a la API con cantidad "NaN" registraba una venta con total NaN
--     y dejaba el stock en NaN. Ahora cualquier tabla lo rechaza.
--  2. El ajuste de inventario no acepta una existencia contada negativa.
--  3. Privilegios mínimos:
--     · sin sesión (anon) solo se puede consultar el nombre y logo del negocio;
--     · las funciones internas y de disparadores no se pueden llamar desde la app;
--     · nadie desde la app puede TRUNCATE / TRIGGER / REFERENCES en las tablas;
--     · lo mismo queda como regla por defecto para todo lo que se cree después,
--       aunque el proyecto tenga activado "exponer automáticamente" en Supabase.
-- =====================================================================

-- 1. Números válidos en todas las columnas numéricas -----------------------
do $$
declare c record; nombre text; condicion text;
begin
  for c in
    select col.table_name as t, col.column_name as col
    from information_schema.columns col
    join information_schema.tables tb on tb.table_schema = col.table_schema and tb.table_name = col.table_name
    where col.table_schema = 'public' and col.data_type = 'numeric' and tb.table_type = 'BASE TABLE'
  loop
    nombre := left(c.t || '_' || c.col, 52) || '_es_numero';
    if exists (select 1 from pg_constraint where conname = nombre and conrelid = format('public.%I', c.t)::regclass) then
      continue;
    end if;
    condicion := format('%1$I is null or (%1$I <> ''NaN''::numeric and %1$I <> ''Infinity''::numeric and %1$I <> ''-Infinity''::numeric)', c.col);
    execute format('alter table public.%I add constraint %I check (%s) not valid', c.t, nombre, condicion);
    begin
      execute format('alter table public.%I validate constraint %I', c.t, nombre);
    exception when check_violation then
      raise warning 'La tabla % tiene valores no numéricos en %: se rechazan los nuevos, revisa los existentes', c.t, c.col;
    end;
  end loop;
end $$;

-- 2. Ajuste de inventario ---------------------------------------------------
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
  -- La existencia contada es un conteo físico: no puede ser negativa ni un valor no numérico
  if p_cantidad_contada is null or p_cantidad_contada < 0 or p_cantidad_contada = 'NaN'::numeric then
    raise exception 'Cantidad contada no válida';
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

-- 3. Privilegios mínimos ----------------------------------------------------
do $$
declare f record;
begin
  -- Conservar explícitamente lo que hoy puede llamar un usuario con sesión
  for f in select pr.oid::regprocedure as fn from pg_proc pr join pg_namespace n on n.oid = pr.pronamespace
           where n.nspname = 'public' and has_function_privilege('authenticated', pr.oid, 'execute')
             and pr.prorettype <> 'trigger'::regtype
             and pr.proname not like '\_%' and pr.proname not in ('auditar', 'siguiente_folio') loop
    execute format('grant execute on function %s to authenticated', f.fn);
  end loop;
  -- Funciones internas y de disparadores: nunca desde la app
  for f in select pr.oid::regprocedure as fn from pg_proc pr join pg_namespace n on n.oid = pr.pronamespace
           where n.nspname = 'public'
             and (pr.prorettype = 'trigger'::regtype or pr.proname like '\_%' or pr.proname in ('auditar', 'siguiente_folio')) loop
    execute format('revoke execute on function %s from authenticated', f.fn);
  end loop;
end $$;
revoke execute on all functions in schema public from public, anon;
grant execute on function public.negocio_publico(text) to anon;

revoke all on all tables in schema public from anon;
revoke all on all sequences in schema public from anon;
revoke truncate, references, trigger on all tables in schema public from authenticated;

-- Lo mismo para todo lo que se cree en adelante
alter default privileges in schema public revoke execute on functions from public, anon;
alter default privileges in schema public grant execute on functions to authenticated;
alter default privileges in schema public revoke all on tables from anon;
alter default privileges in schema public revoke all on sequences from anon;
alter default privileges in schema public revoke truncate, references, trigger on tables from authenticated;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0034_detalle_venta_costo_resumen.sql
-- =====================================================================
--  0034 · Detalle de venta del Resumen con el mismo costo que la fila
--  La inversión de cada venta en el Resumen usa PEPS desde el primer lote
--  (igual que el sistema anterior), pero el detalle mostraba el costo
--  promedio del momento de la venta, así que las líneas no sumaban la
--  inversión de la fila. Ahora el detalle devuelve también "costo_resumen"
--  por línea, calculado igual que la fila.
-- =====================================================================
drop function if exists public.detalle_venta_reporte(uuid);
create function public.detalle_venta_reporte(p_venta uuid)
returns table (descripcion text, cantidad numeric, cantidad_devuelta numeric, precio_final numeric,
               costo_unitario numeric, costo_resumen numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('reportes.ver');
begin
  return query
  select d.descripcion, d.cantidad, d.cantidad_devuelta, d.precio_final, d.costo_unitario,
         public._costo_resumen(v.negocio_id, d.producto_id, d.cantidad - d.cantidad_devuelta)
  from public.venta_detalle d join public.ventas v on v.id = d.venta_id
  where d.venta_id = p_venta and v.negocio_id = v_neg
  order by d.descripcion;
end $$;
revoke execute on function public.detalle_venta_reporte(uuid) from public, anon;
grant execute on function public.detalle_venta_reporte(uuid) to authenticated;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0035_editar_ingreso.sql
-- =====================================================================
--  0035 · Corregir un ingreso (dentro de un plazo y sin afectar registros)
--  * Plazo configurable por negocio: negocios.edicion_ingreso_min
--    (por defecto 60 minutos desde que se registró; 0 = no se permite).
--  * Permiso nuevo "compras.editar" (Corregir ingresos), dado a los roles
--    que ya podían anular ingresos.
--  * Una línea queda BLOQUEADA (no se edita ni se quita) si su producto:
--      - tuvo cualquier movimiento después del ingreso (venta, traslado,
--        ajuste, otro ingreso…), o
--      - sus unidades ya cuentan en el costo de ventas (PEPS del Resumen).
--    Lo que no afecta registros (proveedor, factura, notas, agregar
--    productos) se puede corregir dentro del plazo.
--  * Todo se aplica en una sola transacción; los cambios de cantidad quedan
--    en el kardex como "Corrección de ingreso" y todo en la auditoría.
-- =====================================================================

alter table public.negocios add column if not exists edicion_ingreso_min int not null default 60;
do $$ begin
  alter table public.negocios add constraint negocios_edicion_ingreso_min_rango check (edicion_ingreso_min between 0 and 1440);
exception when duplicate_object then null; end $$;

insert into public.permisos_catalogo (clave, modulo, descripcion, orden)
values ('compras.editar', 'Ingresos', 'Corregir ingresos (dentro del tiempo permitido)', 32)
on conflict (clave) do nothing;
insert into public.rol_permisos (rol_id, negocio_id, permiso)
select rp.rol_id, rp.negocio_id, 'compras.editar' from public.rol_permisos rp where rp.permiso = 'compras.anular'
on conflict do nothing;

-- Nuevo tipo de movimiento en el kardex
alter table public.movimientos drop constraint if exists movimientos_tipo_check;
alter table public.movimientos add constraint movimientos_tipo_check check (tipo = any (array[
  'INICIAL', 'COMPRA', 'ANULA_COMPRA', 'CORRIGE_COMPRA', 'VENTA', 'ANULA_VENTA', 'DEVOLUCION',
  'AJUSTE', 'TRASLADO_SALIDA', 'TRASLADO_ENTRADA']));

-- ¿Por qué no se puede tocar esta línea? (null = se puede)
create or replace function public._bloqueo_linea_compra(p_detalle uuid)
returns text language plpgsql stable security definer set search_path = public as $$
declare
  d   record;
  v_mov record;
  v_previo numeric;
  v_vendido numeric;
begin
  select cd.*, c.negocio_id as neg, c.created_at as creado, c.fecha as fecha_compra
    into d
  from public.compra_detalle cd join public.compras c on c.id = cd.compra_id
  where cd.id = p_detalle;
  if not found then return 'Línea no encontrada'; end if;

  -- 1) Movimientos del producto después del ingreso (que no sean de este mismo ingreso)
  select m.tipo, m.folio into v_mov from public.movimientos m
  where m.negocio_id = d.neg and m.producto_id = d.producto_id
    and m.created_at >= d.creado and m.documento_id is distinct from d.compra_id
  order by m.created_at limit 1;
  if found then
    return case v_mov.tipo
      when 'VENTA' then 'Ya tiene ventas posteriores (' || coalesce(v_mov.folio, 'venta') || ')'
      when 'TRASLADO_SALIDA' then 'Ya se trasladó a otra sucursal (' || coalesce(v_mov.folio, '') || ')'
      when 'TRASLADO_ENTRADA' then 'Tiene un traslado posterior (' || coalesce(v_mov.folio, '') || ')'
      when 'AJUSTE' then 'Tiene un ajuste de inventario posterior (' || coalesce(v_mov.folio, '') || ')'
      when 'COMPRA' then 'Tiene un ingreso posterior (' || coalesce(v_mov.folio, '') || ')'
      else 'Tiene movimientos posteriores (' || coalesce(v_mov.folio, v_mov.tipo) || ')' end;
  end if;

  -- 2) Sus unidades ya cuentan en el costo de ventas (PEPS desde el primer lote)
  select coalesce(sum(x.cantidad), 0) into v_previo
  from public.compra_detalle x join public.compras c on c.id = x.compra_id
  where c.negocio_id = d.neg and x.producto_id = d.producto_id and c.estado = 'REGISTRADA'
    and x.cantidad > 0 and x.costo_unitario > 0
    and (c.fecha, x.linea) < (d.fecha_compra, d.linea);
  select coalesce(sum(vd.cantidad - vd.cantidad_devuelta), 0) into v_vendido
  from public.venta_detalle vd join public.ventas v on v.id = vd.venta_id
  where v.negocio_id = d.neg and vd.producto_id = d.producto_id and v.estado = 'COMPLETADA';
  if v_vendido > v_previo then
    return 'Sus unidades ya cuentan en el costo de ventas realizadas';
  end if;
  return null;
end $$;
revoke execute on function public._bloqueo_linea_compra(uuid) from public, anon, authenticated;

-- Estado de edición de un ingreso (para la pantalla)
create or replace function public.estado_edicion_compra(p_compra uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_alguno(array['compras.ver', 'compras.editar']);
  c     public.compras;
  v_min int;
  v_vence timestamptz;
  v_motivo text;
begin
  select * into c from public.compras where id = p_compra and negocio_id = v_neg;
  if not found then raise exception 'Ingreso no encontrado'; end if;
  select edicion_ingreso_min into v_min from public.negocios where id = v_neg;
  v_vence := c.created_at + make_interval(mins => v_min);
  v_motivo := case
    when not public.tengo_permiso('compras.editar') then 'No tienes permiso para corregir ingresos'
    when c.estado <> 'REGISTRADA' then 'El ingreso está anulado'
    when v_min = 0 then 'La corrección de ingresos está desactivada en Configuración'
    when now() > v_vence then 'Ya pasó el tiempo para corregirlo (' || v_min || ' min)'
    when not public.puedo_sucursal(c.sucursal_id) then 'No tienes acceso a esa sucursal'
  end;
  return jsonb_build_object(
    'editable', v_motivo is null, 'motivo', v_motivo, 'vence', v_vence, 'minutos', v_min,
    'lineas', coalesce((select jsonb_object_agg(d.id, public._bloqueo_linea_compra(d.id))
                        from public.compra_detalle d where d.compra_id = c.id), '{}'::jsonb));
end $$;
revoke execute on function public.estado_edicion_compra(uuid) from public, anon;
grant execute on function public.estado_edicion_compra(uuid) to authenticated;

-- Corregir un ingreso. p = {
--   id, motivo,
--   proveedor_id | proveedor_nombre | sin_proveedor, numero_documento, notas,   (opcionales)
--   lineas:  [{id, cantidad, costo, precio_venta}],   cambios a líneas existentes
--   quitar:  [id, …],                                 líneas a quitar
--   agregar: [{producto_id | producto{nombre,marca,…}, cantidad, costo, precio_venta}] }
create or replace function public.editar_compra(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg   uuid := public.exigir_permiso('compras.editar');
  c       public.compras;
  v_min   int;
  v_motivo text := trim(coalesce(p->>'motivo', ''));
  v_puede_precio boolean := public.tengo_permiso('productos.precios');
  e       jsonb;
  d       public.compra_detalle;
  pr      record;
  v_bloq  text;
  v_cant  numeric;
  v_costo numeric;
  v_pv    numeric;
  v_delta numeric;
  v_stock numeric;
  v_base  numeric;
  v_prov  uuid;
  v_prod  uuid;
  v_total numeric;
  v_cambios jsonb := '[]'::jsonb;
  v_antes jsonb;
begin
  if v_motivo = '' then raise exception 'Indica el motivo de la corrección'; end if;
  select * into c from public.compras where id = (p->>'id')::uuid and negocio_id = v_neg for update;
  if not found then raise exception 'Ingreso no encontrado'; end if;
  if c.estado <> 'REGISTRADA' then raise exception 'El ingreso % está anulado', c.folio; end if;
  if not public.puedo_sucursal(c.sucursal_id) then
    raise exception 'No tienes acceso a esa sucursal' using errcode = '42501';
  end if;
  select edicion_ingreso_min into v_min from public.negocios where id = v_neg;
  if v_min = 0 then raise exception 'La corrección de ingresos está desactivada en Configuración'; end if;
  if now() > c.created_at + make_interval(mins => v_min) then
    raise exception 'Ya pasó el tiempo para corregir el ingreso % (% minutos). Si hay un error, anúlalo o haz un ajuste.', c.folio, v_min;
  end if;
  v_antes := jsonb_build_object('total', c.total, 'proveedor_id', c.proveedor_id,
                                'numero_documento', c.numero_documento, 'notas', c.notas);

  -- Encabezado ---------------------------------------------------------
  if p ? 'proveedor_id' or p ? 'proveedor_nombre' or coalesce((p->>'sin_proveedor')::boolean, false) then
    v_prov := nullif(p->>'proveedor_id', '')::uuid;
    if v_prov is not null then
      if not exists (select 1 from public.proveedores where id = v_prov and negocio_id = v_neg) then
        raise exception 'Proveedor no encontrado';
      end if;
    elsif coalesce(trim(p->>'proveedor_nombre'), '') <> '' then
      select id into v_prov from public.proveedores
      where negocio_id = v_neg and public.normalizar(nombre) = public.normalizar(p->>'proveedor_nombre') limit 1;
      if v_prov is null then
        insert into public.proveedores (negocio_id, codigo, nombre) values (v_neg, '', trim(p->>'proveedor_nombre'))
        returning id into v_prov;
      end if;
    end if;
    update public.compras set proveedor_id = v_prov where id = c.id;
  end if;
  if p ? 'numero_documento' then
    update public.compras set numero_documento = nullif(trim(p->>'numero_documento'), '') where id = c.id;
  end if;
  if p ? 'notas' then
    update public.compras set notas = nullif(trim(p->>'notas'), '') where id = c.id;
  end if;

  -- Quitar líneas --------------------------------------------------------
  for e in select * from jsonb_array_elements(coalesce(p->'quitar', '[]'::jsonb)) loop
    select * into d from public.compra_detalle where id = (e #>> '{}')::uuid and compra_id = c.id;
    if not found then raise exception 'Línea no encontrada en el ingreso'; end if;
    select nombre into pr from public.productos where id = d.producto_id;
    v_bloq := public._bloqueo_linea_compra(d.id);
    if v_bloq is not null then raise exception '"%" no se puede quitar: %', pr.nombre, v_bloq; end if;
    perform public._mover_stock(v_neg, c.sucursal_id, d.producto_id, -d.cantidad, 'CORRIGE_COMPRA',
                                'compra', c.id, c.folio, d.costo_unitario, v_motivo);
    -- Deshacer su efecto en el costo promedio
    select coalesce(sum(cantidad), 0) into v_stock from public.stock where producto_id = d.producto_id;
    if v_stock > 0 then
      update public.productos
         set costo_promedio = greatest(0, round(((v_stock + d.cantidad) * costo_promedio - d.cantidad * d.costo_unitario) / v_stock, 4))
       where id = d.producto_id;
    end if;
    if d.precio_venta_nuevo is not null then   -- devolver el precio que cambió este ingreso
      perform set_config('app.motivo_precio', 'Corrección de ingreso ' || c.folio, true);
      update public.productos set precio_venta = d.precio_venta_anterior
       where id = d.producto_id and precio_venta = d.precio_venta_nuevo;
    end if;
    delete from public.compra_detalle where id = d.id;
    v_cambios := v_cambios || jsonb_build_object('accion', 'quitar', 'producto', pr.nombre,
                   'cantidad', d.cantidad, 'costo', d.costo_unitario);
  end loop;

  -- Cambiar líneas -------------------------------------------------------
  for e in select * from jsonb_array_elements(coalesce(p->'lineas', '[]'::jsonb)) loop
    select * into d from public.compra_detalle where id = (e->>'id')::uuid and compra_id = c.id for update;
    if not found then raise exception 'Línea no encontrada en el ingreso'; end if;
    select * into pr from public.productos where id = d.producto_id for update;
    v_cant  := coalesce((e->>'cantidad')::numeric, d.cantidad);
    v_costo := coalesce((e->>'costo')::numeric, d.costo_unitario);
    v_pv    := nullif(e->>'precio_venta', '')::numeric;
    if v_cant is null or v_cant <= 0 then raise exception 'Cantidad no válida para "%"', pr.nombre; end if;
    if v_costo < 0 then raise exception 'Costo no válido para "%"', pr.nombre; end if;
    if v_pv is not null and v_pv < 0 then raise exception 'Precio no válido para "%"', pr.nombre; end if;

    if v_cant <> d.cantidad or v_costo <> d.costo_unitario then
      v_bloq := public._bloqueo_linea_compra(d.id);
      if v_bloq is not null then raise exception '"%" no se puede modificar: %', pr.nombre, v_bloq; end if;
      v_delta := v_cant - d.cantidad;
      if v_delta <> 0 then
        perform public._mover_stock(v_neg, c.sucursal_id, d.producto_id, v_delta, 'CORRIGE_COMPRA',
                                    'compra', c.id, c.folio, v_costo, v_motivo);
      end if;
      -- Costo promedio: se quita la línea vieja y se pone la nueva (sin movimientos posteriores, es exacto)
      select coalesce(sum(cantidad), 0) into v_stock from public.stock where producto_id = d.producto_id;
      v_base := v_stock - v_cant;   -- unidades que había sin esta línea
      update public.productos set
        costo_promedio = case
          when v_stock <= 0 then v_costo
          when v_base <= 0 then v_costo
          else greatest(0, round(((v_stock - v_delta) * pr.costo_promedio - d.cantidad * d.costo_unitario + v_cant * v_costo) / v_stock, 4)) end,
        ultimo_costo = v_costo
      where id = d.producto_id;
      -- El movimiento original del ingreso refleja el costo corregido
      update public.movimientos set costo_unitario = v_costo
       where documento_id = c.id and producto_id = d.producto_id and tipo in ('COMPRA', 'CORRIGE_COMPRA');
      update public.compra_detalle set cantidad = v_cant, costo_unitario = v_costo, subtotal = round(v_cant * v_costo, 2)
       where id = d.id;
      v_cambios := v_cambios || jsonb_build_object('accion', 'cambiar', 'producto', pr.nombre,
                     'cantidad', jsonb_build_array(d.cantidad, v_cant), 'costo', jsonb_build_array(d.costo_unitario, v_costo));
    end if;

    if v_pv is not null and v_pv <> pr.precio_venta then
      if not v_puede_precio then
        raise exception 'No tienes permiso para cambiar el precio de "%"', pr.nombre using errcode = '42501';
      end if;
      perform set_config('app.motivo_precio', 'Corrección de ingreso ' || c.folio, true);
      update public.productos set precio_venta = v_pv where id = d.producto_id;
      update public.compra_detalle set precio_venta_nuevo = v_pv where id = d.id;
      v_cambios := v_cambios || jsonb_build_object('accion', 'precio', 'producto', pr.nombre,
                     'precio', jsonb_build_array(pr.precio_venta, v_pv));
    end if;
  end loop;

  -- Agregar líneas (igual que al registrar el ingreso) ----------------------
  for e in select * from jsonb_array_elements(coalesce(p->'agregar', '[]'::jsonb)) loop
    v_cant  := (e->>'cantidad')::numeric;
    v_costo := coalesce((e->>'costo')::numeric, 0);
    v_pv    := nullif(e->>'precio_venta', '')::numeric;
    if v_cant is null or v_cant <= 0 then raise exception 'Cantidad no válida'; end if;
    if v_costo < 0 then raise exception 'Costo no válido'; end if;
    v_prod := nullif(e->>'producto_id', '')::uuid;
    if v_prod is null then
      if coalesce(trim(e->'producto'->>'nombre'), '') = '' then
        raise exception 'Falta el producto en una línea nueva';
      end if;
      insert into public.productos (negocio_id, codigo, nombre, marca, codigo_barras, precio_venta)
      values (v_neg, coalesce(e->'producto'->>'codigo', ''), e->'producto'->>'nombre',
              nullif(e->'producto'->>'marca', ''), nullif(e->'producto'->>'codigo_barras', ''), coalesce(v_pv, 0))
      returning id into v_prod;
    end if;
    select * into pr from public.productos where id = v_prod and negocio_id = v_neg for update;
    if not found then raise exception 'Producto no encontrado'; end if;
    select coalesce(sum(cantidad), 0) into v_stock from public.stock where producto_id = v_prod;
    update public.productos set
      costo_promedio = case when v_stock > 0 then round((v_stock * costo_promedio + v_cant * v_costo) / (v_stock + v_cant), 4) else v_costo end,
      ultimo_costo = v_costo
    where id = v_prod;
    if v_pv is not null and v_pv <> pr.precio_venta then
      if not v_puede_precio then
        raise exception 'No tienes permiso para cambiar el precio de "%"', pr.nombre using errcode = '42501';
      end if;
      perform set_config('app.motivo_precio', 'Corrección de ingreso ' || c.folio, true);
      update public.productos set precio_venta = v_pv where id = v_prod;
    end if;
    insert into public.compra_detalle (compra_id, negocio_id, producto_id, cantidad, costo_unitario,
                                       subtotal, precio_venta_anterior, precio_venta_nuevo)
    values (c.id, v_neg, v_prod, v_cant, v_costo, round(v_cant * v_costo, 2), pr.precio_venta,
            case when v_pv is not null and v_pv <> pr.precio_venta then v_pv end);
    perform public._mover_stock(v_neg, c.sucursal_id, v_prod, v_cant, 'CORRIGE_COMPRA', 'compra', c.id, c.folio, v_costo, v_motivo);
    v_cambios := v_cambios || jsonb_build_object('accion', 'agregar', 'producto', pr.nombre, 'cantidad', v_cant, 'costo', v_costo);
  end loop;

  if not exists (select 1 from public.compra_detalle where compra_id = c.id) then
    raise exception 'El ingreso quedaría sin productos. Si todo estaba mal, anúlalo.';
  end if;
  select coalesce(sum(subtotal), 0) into v_total from public.compra_detalle where compra_id = c.id;
  update public.compras set total = v_total where id = c.id;

  perform public.auditar(v_neg, 'editar_compra', 'compras', c.id::text,
    jsonb_build_object('folio', c.folio, 'motivo', v_motivo, 'antes', v_antes,
                       'despues', (select jsonb_build_object('total', x.total, 'proveedor_id', x.proveedor_id,
                                     'numero_documento', x.numero_documento, 'notas', x.notas)
                                   from public.compras x where x.id = c.id),
                       'cambios', v_cambios));
  return jsonb_build_object('folio', c.folio, 'total', v_total, 'cambios', jsonb_array_length(v_cambios));
end $$;
revoke execute on function public.editar_compra(jsonb) from public, anon;
grant execute on function public.editar_compra(jsonb) to authenticated;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0036_planes_usuarios.sql
-- =====================================================================
-- 0036 · Planes con límite de usuarios activos y gestión de usuarios
--        desde el panel de la plataforma (superadmin)
--  · Tabla planes (nombre + máximo de usuarios activos), negocios.plan_id.
--    Sin plan = sin límite. Solo el superadmin ve y asigna planes.
--  · El límite se revisa en la base al crear o activar un usuario, venga
--    de la pantalla, de la Edge Function o de cualquier otro lado.
--  · Nunca puede quedar un negocio sin al menos un administrador activo.
--  · Funciones del superadmin: listar usuarios de un negocio, cambiar el
--    nombre de usuario (también el correo interno de inicio de sesión).
--  · mi_plan(): uso del plan para la pantalla Usuarios del negocio.
-- =====================================================================

create table if not exists public.planes (
  id           uuid primary key default gen_random_uuid(),
  nombre       text not null unique,
  max_usuarios int  not null check (max_usuarios between 1 and 10000),
  notas        text,
  activo       boolean not null default true,
  created_at   timestamptz not null default now()
);
alter table public.planes enable row level security;
drop policy if exists sa on public.planes;
create policy sa on public.planes for all to authenticated
  using (public.es_superadmin()) with check (public.es_superadmin());
revoke all on public.planes from public, anon;
grant select, insert, update, delete on public.planes to authenticated;

alter table public.negocios add column if not exists plan_id uuid references public.planes(id) on delete set null;

-- Un administrador del negocio (config.editar) puede editar su negocio, pero
-- no lo que decide la plataforma (igual que la 0020) ni, desde ahora, el plan.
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
    new.plan_id := old.plan_id;     -- 0036: el plan solo lo asigna el superadmin
  end if;
  return new;
end $$;

-- ---------------------------------------------------------------------
-- Límite del plan y último administrador
-- ---------------------------------------------------------------------
create or replace function public.tg_usuarios_limites()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_max int; v_plan text; v_activos int;
  era_admin_activo boolean; sigue_admin_activo boolean;
begin
  -- 1) Límite de usuarios activos del plan (solo al crear activo o al reactivar)
  if new.activo and (tg_op = 'INSERT' or not old.activo) then
    select p.max_usuarios, p.nombre into v_max, v_plan
    from public.negocios n join public.planes p on p.id = n.plan_id
    where n.id = new.negocio_id
    for update of n;                       -- evita que dos altas simultáneas pasen el límite
    if v_max is not null then
      select count(*) into v_activos from public.usuarios
      where negocio_id = new.negocio_id and activo and id <> new.id;
      if v_activos >= v_max then
        raise exception 'El plan % permite % usuarios activos y ya hay %. Desactiva uno o pide un plan mayor.', v_plan, v_max, v_activos
          using errcode = 'P0001';
      end if;
    end if;
  end if;

  -- 2) No dejar el negocio sin administradores activos
  if tg_op = 'UPDATE' then
    era_admin_activo := old.activo and exists (select 1 from public.roles where id = old.rol_id and es_admin);
    sigue_admin_activo := new.activo and exists (select 1 from public.roles where id = new.rol_id and es_admin);
    if era_admin_activo and not sigue_admin_activo then
      perform 1 from public.negocios where id = old.negocio_id for update;
      if not exists (select 1 from public.usuarios u join public.roles r on r.id = u.rol_id
                     where u.negocio_id = old.negocio_id and u.activo and r.es_admin and u.id <> old.id) then
        raise exception 'Es el único administrador activo del negocio: crea o activa otro administrador antes'
          using errcode = 'P0001';
      end if;
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.tg_usuarios_limites() from public, anon, authenticated;
drop trigger if exists usuarios_limites on public.usuarios;
create trigger usuarios_limites before insert or update of activo, rol_id on public.usuarios
  for each row execute function public.tg_usuarios_limites();

-- ---------------------------------------------------------------------
-- Uso del plan, para la pantalla Usuarios del propio negocio
-- ---------------------------------------------------------------------
create or replace function public.mi_plan()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'plan', p.nombre,
    'max_usuarios', p.max_usuarios,
    'activos', (select count(*) from public.usuarios u where u.negocio_id = n.id and u.activo))
  from public.negocios n left join public.planes p on p.id = n.plan_id
  where n.id = public.mi_negocio()
$$;
revoke execute on function public.mi_plan() from public, anon;
grant execute on function public.mi_plan() to authenticated;

-- ---------------------------------------------------------------------
-- Superadmin: usuarios de un negocio (con último acceso)
-- ---------------------------------------------------------------------
create or replace function public.sa_usuarios(p_negocio uuid)
returns table (id uuid, usuario text, nombre text, rol text, es_admin boolean, activo boolean,
               ultimo_acceso timestamptz, creado timestamptz)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.es_superadmin() then
    raise exception 'Solo el superadministrador' using errcode = '42501';
  end if;
  return query
  select u.id, u.usuario, u.nombre, r.nombre, coalesce(r.es_admin, false), u.activo,
         a.last_sign_in_at, u.created_at
  from public.usuarios u
  left join public.roles r on r.id = u.rol_id
  left join auth.users a on a.id = u.id
  where u.negocio_id = p_negocio
  order by coalesce(r.es_admin, false) desc, u.activo desc, u.usuario;
end $$;
revoke execute on function public.sa_usuarios(uuid) from public, anon;
grant execute on function public.sa_usuarios(uuid) to authenticated;

-- Resumen por negocio para la tabla del panel (activos / total)
create or replace function public.sa_conteo_usuarios()
returns table (negocio_id uuid, activos bigint, total bigint)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.es_superadmin() then
    raise exception 'Solo el superadministrador' using errcode = '42501';
  end if;
  return query
  select u.negocio_id, count(*) filter (where u.activo), count(*)
  from public.usuarios u group by u.negocio_id;
end $$;
revoke execute on function public.sa_conteo_usuarios() from public, anon;
grant execute on function public.sa_conteo_usuarios() to authenticated;

-- ---------------------------------------------------------------------
-- Superadmin: cambiar el nombre de usuario (también el correo interno
-- usuario@negocio.pos.local con el que Supabase valida el inicio de sesión)
-- ---------------------------------------------------------------------
create or replace function public.sa_cambiar_usuario(p_usuario uuid, p_nuevo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_nuevo text := lower(trim(coalesce(p_nuevo, '')));
  v_viejo text; v_neg uuid; v_codigo text; v_correo text;
begin
  if not public.es_superadmin() then
    raise exception 'Solo el superadministrador' using errcode = '42501';
  end if;
  if v_nuevo !~ '^[a-z0-9._-]{2,40}$' then
    raise exception 'Usuario no válido: solo minúsculas, números, punto y guion (2 a 40)';
  end if;
  select u.usuario, u.negocio_id, n.codigo into v_viejo, v_neg, v_codigo
  from public.usuarios u join public.negocios n on n.id = u.negocio_id
  where u.id = p_usuario
  for update of u;
  if v_viejo is null then raise exception 'Usuario no encontrado'; end if;
  if v_viejo = v_nuevo then
    return jsonb_build_object('usuario', v_nuevo, 'cambiado', false);
  end if;
  if exists (select 1 from public.usuarios where negocio_id = v_neg and usuario = v_nuevo) then
    raise exception 'Ya existe el usuario "%" en este negocio', v_nuevo;
  end if;
  v_correo := v_nuevo || '@' || v_codigo || '.pos.local';
  if exists (select 1 from auth.users where lower(email) = v_correo and id <> p_usuario) then
    raise exception 'Ya existe el usuario "%" en este negocio', v_nuevo;
  end if;

  update auth.users
     set email = v_correo,
         raw_user_meta_data = coalesce(raw_user_meta_data, '{}'::jsonb) || jsonb_build_object('usuario', v_nuevo),
         updated_at = now()
   where id = p_usuario;
  update auth.identities
     set identity_data = identity_data || jsonb_build_object('email', v_correo),
         updated_at = now()
   where user_id = p_usuario and provider = 'email';
  update public.usuarios set usuario = v_nuevo where id = p_usuario;

  insert into public.auditoria (negocio_id, usuario_id, accion, tabla, registro_id, detalle)
  values (v_neg, auth.uid(), 'cambiar_nombre_usuario', 'usuarios', p_usuario::text,
          jsonb_build_object('antes', v_viejo, 'despues', v_nuevo, 'desde', 'plataforma'));
  return jsonb_build_object('usuario', v_nuevo, 'antes', v_viejo, 'cambiado', true);
end $$;
revoke execute on function public.sa_cambiar_usuario(uuid, text) from public, anon;
grant execute on function public.sa_cambiar_usuario(uuid, text) to authenticated;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0037_planes_sucursales.sql
-- =====================================================================
-- 0037 · Límite de sucursales activas por plan
--  · planes.max_sucursales (vacío = sin límite de sucursales).
--  · Se revisa en la base al crear o reactivar una sucursal.
--  · Desactivar una sucursal libera su lugar; nada se desactiva solo si
--    se baja el límite.
--  · mi_plan() y sa_conteo_usuarios() incluyen las sucursales.
-- =====================================================================

alter table public.planes add column if not exists max_sucursales int;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'planes_max_sucursales_rango') then
    alter table public.planes add constraint planes_max_sucursales_rango
      check (max_sucursales is null or max_sucursales between 1 and 1000);
  end if;
end $$;

create or replace function public.tg_sucursales_limite()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_max int; v_plan text; v_activas int;
begin
  if new.activo and (tg_op = 'INSERT' or not old.activo) then
    select p.max_sucursales, p.nombre into v_max, v_plan
    from public.negocios n join public.planes p on p.id = n.plan_id
    where n.id = new.negocio_id
    for update of n;                       -- evita que dos altas simultáneas pasen el límite
    if v_max is not null then
      select count(*) into v_activas from public.sucursales
      where negocio_id = new.negocio_id and activo and id <> new.id;
      if v_activas >= v_max then
        raise exception 'El plan % permite % sucursales activas y ya hay %. Desactiva una o pide un plan mayor.', v_plan, v_max, v_activas
          using errcode = 'P0001';
      end if;
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.tg_sucursales_limite() from public, anon, authenticated;
drop trigger if exists sucursales_limite on public.sucursales;
create trigger sucursales_limite before insert or update of activo on public.sucursales
  for each row execute function public.tg_sucursales_limite();

create or replace function public.mi_plan()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'plan', p.nombre,
    'max_usuarios', p.max_usuarios,
    'activos', (select count(*) from public.usuarios u where u.negocio_id = n.id and u.activo),
    'max_sucursales', p.max_sucursales,
    'sucursales_activas', (select count(*) from public.sucursales x where x.negocio_id = n.id and x.activo))
  from public.negocios n left join public.planes p on p.id = n.plan_id
  where n.id = public.mi_negocio()
$$;
revoke execute on function public.mi_plan() from public, anon;
grant execute on function public.mi_plan() to authenticated;

drop function if exists public.sa_conteo_usuarios();
create function public.sa_conteo_usuarios()
returns table (negocio_id uuid, activos bigint, total bigint, sucursales_activas bigint)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.es_superadmin() then
    raise exception 'Solo el superadministrador' using errcode = '42501';
  end if;
  return query
  select n.id,
         (select count(*) from public.usuarios u where u.negocio_id = n.id and u.activo),
         (select count(*) from public.usuarios u where u.negocio_id = n.id),
         (select count(*) from public.sucursales x where x.negocio_id = n.id and x.activo)
  from public.negocios n;
end $$;
revoke execute on function public.sa_conteo_usuarios() from public, anon;
grant execute on function public.sa_conteo_usuarios() to authenticated;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0038_sucursales_gestion.sql
-- =====================================================================
-- 0038 · Gestión de sucursales
--  · La sesión trae la dirección y el teléfono de cada sucursal (para la
--    pantalla, recibos, cotizaciones, envíos y abonos de ambos tamaños).
--  · La sucursal principal nunca se inactiva.
--  · eliminar_sucursal(): solo si NUNCA se usó (sin ventas, ingresos,
--    movimientos, traslados, cotizaciones, abonos, envíos, gastos, cortes
--    ni existencias, y sin usuarios que la tengan como su sucursal).
--    La puede usar el administrador del negocio (config.editar) o el
--    superadmin. Si tiene historial, el mensaje dice qué tiene.
--  · Superadmin: ver las sucursales de un negocio y activarlas/inactivarlas.
-- =====================================================================

-- ---------------------------------------------------------------------
-- Sesión: sucursales con sus datos
--  · sucursales: las que el usuario puede usar (activas), para el selector
--  · sucursales_negocio: todas las del negocio con sus datos de contacto,
--    para reimprimir documentos de cualquier sucursal (aunque esté inactiva)
-- ---------------------------------------------------------------------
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
                                     'es_principal', s.es_principal, 'direccion', s.direccion,
                                     'telefono', s.telefono) order by s.es_principal desc, s.nombre), '[]')
                   from public.sucursales s
                   where s.negocio_id = n.id and s.activo and public.puedo_sucursal(s.id)),
    'sucursales_negocio', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'nombre', s.nombre,
                                     'es_principal', s.es_principal, 'direccion', s.direccion,
                                     'telefono', s.telefono, 'activo', s.activo)
                                     order by s.es_principal desc, s.nombre), '[]')
                   from public.sucursales s where s.negocio_id = n.id)
  )
  from public.usuarios u
  join public.roles r on r.id = u.rol_id
  join public.negocios n on n.id = u.negocio_id
  where u.id = auth.uid() and u.activo and n.activo
$$;

-- ---------------------------------------------------------------------
-- La principal no se inactiva ni deja de ser principal
-- ---------------------------------------------------------------------
create or replace function public.tg_sucursales_principal()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if old.es_principal and (not new.activo or not new.es_principal) then
    raise exception 'La sucursal principal no se puede inactivar' using errcode = 'P0001';
  end if;
  if new.es_principal and not old.es_principal then
    raise exception 'No se puede cambiar la sucursal principal' using errcode = 'P0001';
  end if;
  new.negocio_id := old.negocio_id;
  return new;
end $$;
revoke execute on function public.tg_sucursales_principal() from public, anon, authenticated;
drop trigger if exists sucursales_principal on public.sucursales;
create trigger sucursales_principal before update on public.sucursales
  for each row execute function public.tg_sucursales_principal();

-- ---------------------------------------------------------------------
-- Uso de una sucursal: qué registros la mencionan (interna)
-- ---------------------------------------------------------------------
create or replace function public._uso_sucursal(p_sucursal uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'ventas',        nullif((select count(*) from public.ventas where sucursal_id = p_sucursal), 0),
    'ingresos',      nullif((select count(*) from public.compras where sucursal_id = p_sucursal), 0),
    'movimientos',   nullif((select count(*) from public.movimientos where sucursal_id = p_sucursal), 0),
    'traslados',     nullif((select count(*) from public.traslados where origen_id = p_sucursal or destino_id = p_sucursal), 0),
    'cotizaciones',  nullif((select count(*) from public.cotizaciones where sucursal_id = p_sucursal), 0),
    'abonos',        nullif((select count(*) from public.abonos where sucursal_id = p_sucursal), 0),
    'envios',        nullif((select count(*) from public.envios where sucursal_id = p_sucursal), 0),
    'gastos',        nullif((select count(*) from public.gastos where sucursal_id = p_sucursal), 0),
    'cortes',        nullif((select count(*) from public.cortes_caja where sucursal_id = p_sucursal), 0),
    'existencias',   nullif((select count(*) from public.stock where sucursal_id = p_sucursal and cantidad <> 0), 0),
    'usuarios',      nullif((select count(*) from public.usuarios where sucursal_id = p_sucursal), 0)
  ))
$$;
revoke execute on function public._uso_sucursal(uuid) from public, anon, authenticated;

create or replace function public._texto_uso_sucursal(p_uso jsonb)
returns text language sql immutable set search_path = public as $$
  select string_agg(format('%s %s', p_uso->>k.clave, k.texto), ', ' order by k.n)
  from unnest(
    array['ventas', 'ingresos', 'cotizaciones', 'abonos', 'envios', 'traslados', 'movimientos', 'existencias', 'gastos', 'cortes', 'usuarios'],
    array['venta(s)', 'ingreso(s)', 'cotización(es)', 'abono(s)', 'envío(s)', 'traslado(s)', 'movimiento(s) de inventario',
          'producto(s) con existencia', 'gasto(s)', 'corte(s) de caja', 'usuario(s) que la tienen como su sucursal']
  ) with ordinality as k(clave, texto, n)
  where p_uso ? k.clave
$$;
revoke execute on function public._texto_uso_sucursal(jsonb) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- Eliminar una sucursal que nunca se usó
-- ---------------------------------------------------------------------
create or replace function public.eliminar_sucursal(p_sucursal uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s public.sucursales%rowtype; v_uso jsonb; v_texto text; v_super boolean := public.es_superadmin();
begin
  select * into s from public.sucursales where id = p_sucursal for update;
  if s.id is null then raise exception 'Sucursal no encontrada'; end if;
  if not v_super then
    if s.negocio_id is distinct from public.mi_negocio() then
      raise exception 'Sucursal no encontrada';
    end if;
    perform public.exigir_permiso('config.editar');
  end if;
  if s.es_principal then
    raise exception 'La sucursal principal no se puede eliminar';
  end if;
  perform 1 from public.negocios where id = s.negocio_id for update;   -- nadie registra en ella mientras tanto
  v_uso := public._uso_sucursal(p_sucursal);
  if v_uso <> '{}'::jsonb then
    v_texto := public._texto_uso_sucursal(v_uso);
    raise exception 'No se puede eliminar "%": tiene %. Solo se puede inactivar.', s.nombre, v_texto
      using errcode = 'P0001';
  end if;
  delete from public.sucursales where id = p_sucursal;   -- usuario_sucursales y stock en cero se van con ella
  insert into public.auditoria (negocio_id, usuario_id, accion, tabla, registro_id, detalle)
  values (s.negocio_id, auth.uid(), 'eliminar_sucursal', 'sucursales', s.id::text,
          jsonb_build_object('nombre', s.nombre, 'direccion', s.direccion, 'telefono', s.telefono,
                             'desde', case when v_super then 'plataforma' else 'negocio' end));
  return jsonb_build_object('eliminada', true, 'nombre', s.nombre);
end $$;
revoke execute on function public.eliminar_sucursal(uuid) from public, anon;
grant execute on function public.eliminar_sucursal(uuid) to authenticated;

-- Para la pantalla Configuración: qué sucursales se podrían eliminar
create or replace function public.uso_sucursales()
returns table (sucursal_id uuid, eliminable boolean, uso text)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('config.editar');
begin
  return query
  select x.id, (not x.es_principal and public._uso_sucursal(x.id) = '{}'::jsonb),
         case when x.es_principal then 'Es la sucursal principal'
              else public._texto_uso_sucursal(public._uso_sucursal(x.id)) end
  from public.sucursales x where x.negocio_id = v_neg;
end $$;
revoke execute on function public.uso_sucursales() from public, anon;
grant execute on function public.uso_sucursales() to authenticated;

-- ---------------------------------------------------------------------
-- Superadmin: sucursales de un negocio y activar/inactivar
-- ---------------------------------------------------------------------
create or replace function public.sa_sucursales(p_negocio uuid)
returns table (id uuid, nombre text, direccion text, telefono text, es_principal boolean,
               activo boolean, eliminable boolean, uso text, creada timestamptz)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.es_superadmin() then
    raise exception 'Solo el superadministrador' using errcode = '42501';
  end if;
  return query
  select x.id, x.nombre, x.direccion, x.telefono, x.es_principal, x.activo,
         (not x.es_principal and public._uso_sucursal(x.id) = '{}'::jsonb),
         case when x.es_principal then 'Es la sucursal principal'
              else public._texto_uso_sucursal(public._uso_sucursal(x.id)) end,
         x.created_at
  from public.sucursales x
  where x.negocio_id = p_negocio
  order by x.es_principal desc, x.activo desc, x.nombre;
end $$;
revoke execute on function public.sa_sucursales(uuid) from public, anon;
grant execute on function public.sa_sucursales(uuid) to authenticated;

create or replace function public.sa_activar_sucursal(p_sucursal uuid, p_activo boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s public.sucursales%rowtype;
begin
  if not public.es_superadmin() then
    raise exception 'Solo el superadministrador' using errcode = '42501';
  end if;
  select * into s from public.sucursales where id = p_sucursal;
  if s.id is null then raise exception 'Sucursal no encontrada'; end if;
  update public.sucursales set activo = p_activo where id = p_sucursal;   -- límite del plan y principal: disparadores
  insert into public.auditoria (negocio_id, usuario_id, accion, tabla, registro_id, detalle)
  values (s.negocio_id, auth.uid(), case when p_activo then 'activar_sucursal' else 'inactivar_sucursal' end,
          'sucursales', s.id::text, jsonb_build_object('nombre', s.nombre, 'desde', 'plataforma'));
  return jsonb_build_object('activo', p_activo, 'nombre', s.nombre);
end $$;
revoke execute on function public.sa_activar_sucursal(uuid, boolean) from public, anon;
grant execute on function public.sa_activar_sucursal(uuid, boolean) to authenticated;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0039_sucursal_nombre_comercial.sql
-- =====================================================================
-- 0039 · Nombre comercial por sucursal
--  · sucursales.nombre_comercial (opcional): si se llena, la sucursal se
--    presenta con ese nombre en el banner y en sus documentos (como si
--    fuera otro negocio). Vacío: se usa el nombre del negocio.
--  · La sesión lo incluye; sa_sucursales también.
-- =====================================================================

alter table public.sucursales add column if not exists nombre_comercial text;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'sucursales_nombre_comercial_largo') then
    alter table public.sucursales add constraint sucursales_nombre_comercial_largo
      check (nombre_comercial is null or length(nombre_comercial) <= 80);
  end if;
end $$;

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
                                     'es_principal', s.es_principal, 'direccion', s.direccion,
                                     'telefono', s.telefono, 'nombre_comercial', s.nombre_comercial) order by s.es_principal desc, s.nombre), '[]')
                   from public.sucursales s
                   where s.negocio_id = n.id and s.activo and public.puedo_sucursal(s.id)),
    'sucursales_negocio', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'nombre', s.nombre,
                                     'es_principal', s.es_principal, 'direccion', s.direccion,
                                     'telefono', s.telefono, 'nombre_comercial', s.nombre_comercial, 'activo', s.activo)
                                     order by s.es_principal desc, s.nombre), '[]')
                   from public.sucursales s where s.negocio_id = n.id)
  )
  from public.usuarios u
  join public.roles r on r.id = u.rol_id
  join public.negocios n on n.id = u.negocio_id
  where u.id = auth.uid() and u.activo and n.activo
$$;

drop function if exists public.sa_sucursales(uuid);
create function public.sa_sucursales(p_negocio uuid)
returns table (id uuid, nombre text, direccion text, telefono text, es_principal boolean,
               activo boolean, eliminable boolean, uso text, creada timestamptz, nombre_comercial text)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.es_superadmin() then
    raise exception 'Solo el superadministrador' using errcode = '42501';
  end if;
  return query
  select x.id, x.nombre, x.direccion, x.telefono, x.es_principal, x.activo,
         (not x.es_principal and public._uso_sucursal(x.id) = '{}'::jsonb),
         case when x.es_principal then 'Es la sucursal principal'
              else public._texto_uso_sucursal(public._uso_sucursal(x.id)) end,
         x.created_at, x.nombre_comercial
  from public.sucursales x
  where x.negocio_id = p_negocio
  order by x.es_principal desc, x.activo desc, x.nombre;
end $$;
revoke execute on function public.sa_sucursales(uuid) from public, anon;
grant execute on function public.sa_sucursales(uuid) to authenticated;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0040_imagenes_seguras.sql
-- =====================================================================
-- 0040 · Imágenes de marca seguras
--  · El depósito público "marcas" (logos y fondos) ya no acepta SVG:
--    un SVG es texto y puede llevar código. La pantalla ahora convierte
--    todo logo a PNG antes de subirlo; esto lo hace cumplir el servidor.
--  · logo_url y fondo_url solo pueden ser direcciones https (nada de
--    javascript:, data: u otros esquemas).
--  · Aviso si algún negocio todavía tiene un logo o fondo en SVG.
-- =====================================================================

do $$
begin
  if exists (select 1 from information_schema.schemata where schema_name = 'storage') then
    update storage.buckets
       set allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp'],
           file_size_limit = 2097152
     where id = 'marcas';
  end if;
end $$;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'negocios_imagenes_https') then
    alter table public.negocios add constraint negocios_imagenes_https
      check ((logo_url is null or logo_url ~* '^https://[^\s"''<>]+$')
         and (fondo_url is null or fondo_url ~* '^https://[^\s"''<>]+$')) not valid;
  end if;
  begin
    alter table public.negocios validate constraint negocios_imagenes_https;
  exception when check_violation then
    raise notice 'Hay negocios con una dirección de logo o fondo que no es https: corrígela desde la plataforma (Marca).';
  end;
end $$;

do $$
declare r record;
begin
  for r in select codigo from public.negocios
           where logo_url ~* '\.svg(\?|$)' or fondo_url ~* '\.svg(\?|$)'
  loop
    raise notice 'El negocio "%" tiene un logo o fondo en SVG: vuelve a subirlo desde la plataforma (Marca) y se convertirá a PNG.', r.codigo;
  end loop;
end $$;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0041_sesiones_y_roles.sql
-- 0041 · Revisión de seguridad (la misma que se hizo en el gestor nube)
--
-- 1. Una sesión cerrada deja de servir en ese momento. El pase que da Supabase al entrar vale hasta una hora,
--    aunque antes se cierre la sesión, se cambie la clave o se bloquee la cuenta: si alguien lo hubiera copiado,
--    seguía sirviendo. Ahora la base revisa que la sesión siga abierta.
-- 2. Quien gestiona usuarios sin ser administrador ya no puede darse más poder: no vuelve administrador ningún rol,
--    no cambia el suyo, no reparte permisos que él mismo no tiene y no modifica a un administrador.
--    También se corrige la protección de la ficha de usuario, que no se estaba aplicando (comparaba el usuario de
--    la función en vez del de quien llama): ahora nadie cambia el usuario de entrada ni se asigna el rol de administrador.
-- 3. Lo que cada quien no necesita ver: el usuario de entrada de los demás solo lo ve quien gestiona usuarios,
--    y los costos de ventas, movimientos e historial de precios solo quien tiene «Ver costos y márgenes».
-- 4. La factura electrónica (FEL) solo la activa el superadministrador.
--
-- No borra ni cambia datos. Se puede ejecutar más de una vez.

-- ---------------------------------------------------------------- 1. sesión viva
create or replace function public.yo() returns uuid language plpgsql stable security definer set search_path = '' as $$
declare u uuid := auth.uid(); s text;
begin
  if u is null then return null; end if;
  s := coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'session_id',
                nullif(current_setting('request.jwt.claim.session_id', true), ''));
  begin
    -- Si la base no pudiera leer las sesiones (sin la tabla, sin permiso o con reglas por fila), sigue como antes
    if s is null or exists (select 1 from auth.sessions where id = s::uuid) or row_security_active('auth.sessions') then
      return u;
    end if;
  exception when undefined_table or insufficient_privilege or invalid_text_representation then return u;
  end;
  -- En una petición de la página se avisa con un error que ella reconoce (HTTP 401) para volver a la entrada
  if coalesce(current_setting('request.method', true), '') <> '' then
    raise exception 'Tu sesión se cerró. Entra de nuevo.' using errcode = 'PT401';
  end if;
  return null;
end $$;
revoke all on function public.yo() from public, anon;
grant execute on function public.yo() to authenticated;

-- Para VERIFICAR_SEGURIDAD: si la base puede comprobar las sesiones
create or replace function public.sesiones_comprobables() returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  perform 1 from auth.sessions limit 1;
  return not row_security_active('auth.sessions');
exception when undefined_table or insufficient_privilege then return false;
end $$;
revoke all on function public.sesiones_comprobables() from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.mi_negocio()
 RETURNS uuid
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select negocio_id from public.usuarios
  where id = public.yo() and activo
$function$;
CREATE OR REPLACE FUNCTION public.tengo_permiso(p_permiso text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1
    from public.usuarios u
    join public.roles r on r.id = u.rol_id
    where u.id = public.yo() and u.activo
      and ( r.es_admin
            or exists (select 1 from public.rol_permisos rp
                       where rp.rol_id = r.id and rp.permiso = p_permiso) )
  )
$function$;
CREATE OR REPLACE FUNCTION public.puede_alguno(p_permisos text[])
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1
    from public.usuarios u
    join public.roles r on r.id = u.rol_id
    where u.id = public.yo() and u.activo
      and ( r.es_admin
            or exists (select 1 from public.rol_permisos rp
                       where rp.rol_id = r.id and rp.permiso = any (p_permisos)) )
  )
$function$;
CREATE OR REPLACE FUNCTION public.puedo_sucursal(p_sucursal uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1 from public.usuarios u
    join public.roles r on r.id = u.rol_id
    join public.sucursales s on s.id = p_sucursal and s.negocio_id = u.negocio_id and s.activo
    where u.id = public.yo() and u.activo
      and ( r.es_admin or u.todas_sucursales or u.sucursal_id = p_sucursal
            or exists (select 1 from public.usuario_sucursales us
                       where us.usuario_id = u.id and us.sucursal_id = p_sucursal) )
  )
$function$;
CREATE OR REPLACE FUNCTION public.es_superadmin()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from public.superadmins where user_id = public.yo())
     and (coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
          or not exists (select 1 from auth.mfa_factors f
                          where f.user_id = public.yo() and f.status = 'verified'))
$function$;
CREATE OR REPLACE FUNCTION public.mi_sesion()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
                                     'es_principal', s.es_principal, 'direccion', s.direccion,
                                     'telefono', s.telefono, 'nombre_comercial', s.nombre_comercial) order by s.es_principal desc, s.nombre), '[]')
                   from public.sucursales s
                   where s.negocio_id = n.id and s.activo and public.puedo_sucursal(s.id)),
    'sucursales_negocio', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'nombre', s.nombre,
                                     'es_principal', s.es_principal, 'direccion', s.direccion,
                                     'telefono', s.telefono, 'nombre_comercial', s.nombre_comercial, 'activo', s.activo)
                                     order by s.es_principal desc, s.nombre), '[]')
                   from public.sucursales s where s.negocio_id = n.id)
  )
  from public.usuarios u
  join public.roles r on r.id = u.rol_id
  join public.negocios n on n.id = u.negocio_id
  where u.id = public.yo() and u.activo and n.activo
$function$;

-- ¿Quien hace el cambio es administrador de su negocio (o el superadministrador)?
create or replace function public._llamador_es_admin() returns boolean language sql stable security definer set search_path = '' as $$
  select public.es_superadmin()
      or exists (select 1 from public.usuarios u join public.roles r on r.id = u.rol_id
                 where u.id = public.yo() and u.activo and r.es_admin)
$$;
revoke all on function public._llamador_es_admin() from public, anon, authenticated;

-- ---------------------------------------------------------------- 2. no darse más poder
-- La ficha del usuario. Antes comparaba current_user, que dentro de esta función es su dueño y no quien llama:
-- por eso no se aplicaba. Ahora mira el rol de la petición.
CREATE OR REPLACE FUNCTION public.tg_usuarios_proteger()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if coalesce(current_setting('role', true), '') in ('authenticated', 'anon') and not public.es_superadmin() then
    new.id := old.id;
    new.negocio_id := old.negocio_id;
    new.usuario := old.usuario;
    if new.rol_id is distinct from old.rol_id
       and (select es_admin from public.roles where id = new.rol_id)
       and not exists (select 1 from public.usuarios u join public.roles r on r.id = u.rol_id
                       where u.id = auth.uid() and r.es_admin) then
      raise exception 'Solo un administrador puede asignar el rol de Administrador' using errcode = '42501';
    end if;
    -- 0041: a un administrador solo lo cambia otro administrador (nombre, rol, sucursal o estado)
    if not public._llamador_es_admin()
       and exists (select 1 from public.roles where id = old.rol_id and es_admin)
       and (row(new.nombre, new.rol_id, new.sucursal_id, new.todas_sucursales, new.activo)
            is distinct from row(old.nombre, old.rol_id, old.sucursal_id, old.todas_sucursales, old.activo)) then
      raise exception 'Solo un administrador puede modificar a otro administrador' using errcode = '42501';
    end if;
    if old.id = auth.uid() and (new.activo is distinct from old.activo or new.rol_id is distinct from old.rol_id) then
      raise exception 'No puedes cambiar tu propio rol ni desactivarte' using errcode = '42501';
    end if;
  end if;
  return new;
end $function$;

-- Roles: el de administrador, y el tuyo propio, solo los cambia un administrador
create or replace function public.tg_roles_proteger() returns trigger language plpgsql security definer set search_path = '' as $$
declare v_mio uuid;
begin
  if coalesce(current_setting('role', true), '') not in ('authenticated', 'anon') or public._llamador_es_admin() then
    return coalesce(new, old);
  end if;
  select rol_id into v_mio from public.usuarios where id = public.yo();
  if tg_op in ('UPDATE', 'DELETE') and (old.es_admin or old.id = v_mio) then
    raise exception 'Solo un administrador puede cambiar el rol de Administrador o el rol que tú tienes' using errcode = '42501';
  end if;
  if tg_op in ('INSERT', 'UPDATE') and new.es_admin then
    raise exception 'Solo un administrador puede crear roles de administrador' using errcode = '42501';
  end if;
  return coalesce(new, old);
end $$;
drop trigger if exists roles_proteger on public.roles;
create trigger roles_proteger before insert or update or delete on public.roles
  for each row execute function public.tg_roles_proteger();

-- Permisos de un rol: nadie se cambia los suyos ni reparte permisos que no tiene (salvo un administrador)
create or replace function public.tg_rol_permisos_proteger() returns trigger language plpgsql security definer set search_path = '' as $$
declare v_mio uuid; f public.rol_permisos := coalesce(new, old);
begin
  if coalesce(current_setting('role', true), '') not in ('authenticated', 'anon') or public._llamador_es_admin() then
    return coalesce(new, old);
  end if;
  select rol_id into v_mio from public.usuarios where id = public.yo();
  if f.rol_id = v_mio then
    raise exception 'No puedes cambiar los permisos de tu propio rol: pídeselo a un administrador' using errcode = '42501';
  end if;
  if exists (select 1 from public.roles where id = f.rol_id and es_admin) then
    raise exception 'Solo un administrador puede cambiar el rol de Administrador' using errcode = '42501';
  end if;
  if tg_op = 'INSERT' and not public.tengo_permiso(new.permiso) then
    raise exception 'Solo puedes dar permisos que tú también tienes (%)', new.permiso using errcode = '42501';
  end if;
  return coalesce(new, old);
end $$;
drop trigger if exists rol_permisos_proteger on public.rol_permisos;
create trigger rol_permisos_proteger before insert or update or delete on public.rol_permisos
  for each row execute function public.tg_rol_permisos_proteger();

-- Sucursales asignadas a un administrador: solo las cambia un administrador
create or replace function public.tg_usuario_sucursales_proteger() returns trigger language plpgsql security definer set search_path = '' as $$
declare f public.usuario_sucursales := coalesce(new, old);
begin
  if coalesce(current_setting('role', true), '') in ('authenticated', 'anon') and not public._llamador_es_admin()
     and exists (select 1 from public.usuarios u join public.roles r on r.id = u.rol_id where u.id = f.usuario_id and r.es_admin) then
    raise exception 'Solo un administrador puede modificar a otro administrador' using errcode = '42501';
  end if;
  return coalesce(new, old);
end $$;
revoke all on function public.tg_roles_proteger(), public.tg_rol_permisos_proteger(), public.tg_usuario_sucursales_proteger() from public, anon, authenticated;
drop trigger if exists usuario_sucursales_proteger on public.usuario_sucursales;
create trigger usuario_sucursales_proteger before insert or update or delete on public.usuario_sucursales
  for each row execute function public.tg_usuario_sucursales_proteger();

-- ---------------------------------------------------------------- 3. lo que no hace falta ver
-- El usuario de entrada de los demás: solo para quien gestiona usuarios (con él se intenta adivinar la clave)
revoke select on public.usuarios from authenticated;
grant select (id, negocio_id, nombre, rol_id, sucursal_id, todas_sucursales, activo, created_at, updated_at) on public.usuarios to authenticated;
create or replace function public.lista_usuarios() returns table (id uuid, usuario text) language sql stable security definer set search_path = '' as $$
  select u.id, u.usuario from public.usuarios u
  where u.negocio_id = public.mi_negocio() and (u.id = public.yo() or public.tengo_permiso('usuarios.gestionar'))
$$;
revoke all on function public.lista_usuarios() from public, anon;
grant execute on function public.lista_usuarios() to authenticated;

-- Costos: las pantallas los piden a funciones que revisan «Ver costos y márgenes»; leyendo la tabla ya no salen
revoke select on public.venta_detalle from authenticated;
grant select (id, venta_id, negocio_id, producto_id, descripcion, cantidad, cantidad_devuelta, precio_lista, precio_unitario, precio_final, subtotal) on public.venta_detalle to authenticated;
revoke select on public.movimientos from authenticated;
grant select (id, negocio_id, sucursal_id, producto_id, tipo, cantidad, saldo, documento_tipo, documento_id, folio, motivo, usuario_id, created_at) on public.movimientos to authenticated;
revoke select on public.historial_precios from authenticated;
grant select (id, negocio_id, producto_id, precio_anterior, precio_nuevo, motivo, usuario_id, created_at) on public.historial_precios to authenticated;

-- ---------------------------------------------------------------- 5. más rápido
-- Las reglas de acceso calculaban «tu negocio» y «tus permisos» fila por fila. Entre paréntesis con select, la base lo
-- calcula una sola vez por consulta: mismo resultado, y las listas largas cargan varias veces más rápido.
do $$
declare p record; u text; w text;
  envolver constant text := '(?<!SELECT |select )((public\.)?(mi_negocio|es_superadmin)\(\)|(public\.)?(tengo_permiso|puede_alguno)\((''[^'']*''::text|ARRAY\[[^\]]*\])\))';
begin
  for p in select * from pg_policies where schemaname = 'public' loop
    u := regexp_replace(p.qual, envolver, '(select \1)', 'g');
    w := regexp_replace(p.with_check, envolver, '(select \1)', 'g');
    if u is distinct from p.qual then execute format('alter policy %I on public.%I using (%s)', p.policyname, p.tablename, u); end if;
    if w is distinct from p.with_check then execute format('alter policy %I on public.%I with check (%s)', p.policyname, p.tablename, w); end if;
  end loop;
end $$;

-- ---------------------------------------------------------------- 4. FEL
CREATE OR REPLACE FUNCTION public.tg_negocios_proteger()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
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
    new.plan_id := old.plan_id;     -- 0036: el plan solo lo asigna el superadmin
    new.fel_habilitado := old.fel_habilitado;  -- 0041: la factura electrónica la activa el superadmin
    new.fel_config := old.fel_config;
  end if;
  return new;
end $function$;

notify pgrst, 'reload schema';

