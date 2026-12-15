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
