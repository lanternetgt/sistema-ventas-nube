-- =====================================================================
--  ACTUALIZACIÓN 0041 — Revisión de seguridad: sesiones, roles y datos ocultos
--  Requiere haber ejecutado antes ACTUALIZAR_0040.sql.
--  Supabase → SQL Editor → pega todo → "Run". Se puede ejecutar más de una vez.
--   0041 · Una sesión cerrada (salir, cambio de contraseña, cuenta desactivada)
--          deja de servir al instante, aunque alguien haya copiado su pase.
--          Quien gestiona usuarios sin ser administrador ya no puede darse más
--          poder ni modificar a un administrador. El usuario de entrada de los
--          demás y los costos solo los ve quien debe. La FEL solo la activa el
--          superadmin. Las consultas grandes cargan mucho más rápido.
--  Después: vuelve a publicar la función "usuarios" (Edge Functions → usuarios
--  → Code → pega supabase/functions/usuarios/index.ts → Deploy updates).
-- =====================================================================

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
