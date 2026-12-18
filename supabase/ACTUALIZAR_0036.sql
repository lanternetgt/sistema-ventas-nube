-- =====================================================================
--  ACTUALIZACIÓN 0036 — Planes y usuarios desde la plataforma
--  Requiere haber ejecutado antes ACTUALIZAR_0035.sql.
--  Supabase → SQL Editor → pega todo → "Run". Se puede ejecutar más de una vez.
--   0036 · Planes con límite de usuarios activos (sin plan = sin límite).
--          En el panel de la plataforma: usuarios de cada negocio, cambiar
--          nombre de usuario, restablecer contraseñas, activar/desactivar.
--          Ningún negocio puede quedarse sin administrador activo.
--  DESPUÉS: vuelve a publicar la Edge Function "usuarios" (ver README):
--          la contraseña de un administrador solo la cambia el superadmin.
-- =====================================================================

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
