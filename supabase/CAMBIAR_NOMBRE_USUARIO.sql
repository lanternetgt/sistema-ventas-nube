-- =====================================================================
--  CAMBIAR EL NOMBRE DE USUARIO (con el que se inicia sesión)
--  Supabase → SQL Editor → llena las 3 líneas marcadas con <<< → "Run".
--
--  El usuario existe en dos lugares y hay que cambiar ambos:
--   · public.usuarios.usuario  (lo que se ve en la app)
--   · auth.users.email          (con lo que Supabase valida el inicio de sesión:
--                                 usuario@negocio.pos.local)
--  Si solo cambias la tabla, la persona seguiría entrando con el nombre viejo.
--  La contraseña no cambia. Todo se hace junto: si algo falla, no cambia nada.
-- =====================================================================
do $$
declare
  v_negocio text := 'la-tiendita';   -- <<< código del negocio
  v_viejo   text := 'usuario.viejo'; -- <<< usuario actual
  v_nuevo   text := 'usuario.nuevo'; -- <<< usuario nuevo (minúsculas, números, punto, guion)
  v_id uuid; v_neg uuid; v_correo text;
begin
  v_viejo := lower(trim(v_viejo));
  v_nuevo := lower(trim(v_nuevo));
  if v_nuevo !~ '^[a-z0-9._-]{2,40}$' then
    raise exception 'Usuario nuevo no válido: solo minúsculas, números, punto y guion (2 a 40)';
  end if;
  select u.id, u.negocio_id into v_id, v_neg
  from public.usuarios u join public.negocios n on n.id = u.negocio_id
  where n.codigo = v_negocio and u.usuario = v_viejo;
  if v_id is null then
    raise exception 'No existe el usuario "%" en el negocio "%"', v_viejo, v_negocio;
  end if;
  if exists (select 1 from public.usuarios where negocio_id = v_neg and usuario = v_nuevo) then
    raise exception 'Ya existe un usuario "%" en ese negocio', v_nuevo;
  end if;
  v_correo := v_nuevo || '@' || v_negocio || '.pos.local';
  if exists (select 1 from auth.users where lower(email) = v_correo) then
    raise exception 'El correo interno % ya está en uso', v_correo;
  end if;

  update auth.users
     set email = v_correo,
         raw_user_meta_data = coalesce(raw_user_meta_data, '{}'::jsonb) || jsonb_build_object('usuario', v_nuevo),
         updated_at = now()
   where id = v_id;
  update auth.identities
     set identity_data = identity_data || jsonb_build_object('email', v_correo),
         updated_at = now()
   where user_id = v_id and provider = 'email';
  update public.usuarios set usuario = v_nuevo where id = v_id;

  insert into public.auditoria (negocio_id, usuario_id, accion, tabla, registro_id, detalle)
  values (v_neg, null, 'cambiar_nombre_usuario', 'usuarios', v_id::text,
          jsonb_build_object('antes', v_viejo, 'despues', v_nuevo, 'desde', 'SQL Editor'));

  raise notice 'Listo: "%" ahora entra como "%" (misma contraseña)', v_viejo, v_nuevo;
end $$;
