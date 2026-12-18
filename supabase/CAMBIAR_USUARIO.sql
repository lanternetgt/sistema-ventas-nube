-- =====================================================================
--  CAMBIAR EL NOMBRE DE USUARIO (el que se escribe para iniciar sesión)
--  Supabase → SQL Editor → llena los 3 datos marcados con <<< → "Run".
--
--  El nombre de usuario vive en dos lugares y este script cambia ambos:
--   · public.usuarios.usuario      (lo que muestra el sistema)
--   · auth.users.email             (usuario@negocio.pos.local, con el que se entra)
--  La contraseña, el rol, las sucursales y el historial no cambian.
--  Si algo no cuadra, se detiene sin cambiar nada.
-- =====================================================================
do $$
declare
  v_negocio  text := 'la-tiendita';   -- <<< código del negocio
  v_actual   text := 'admin';         -- <<< usuario actual
  v_nuevo    text := 'nuevo.usuario'; -- <<< usuario nuevo (minúsculas, letras, números, punto, guion)
  v_neg uuid; v_id uuid; v_correo text;
begin
  v_nuevo := lower(trim(v_nuevo));
  if v_nuevo !~ '^[a-z0-9._-]+$' then
    raise exception 'Usuario nuevo no válido: usa solo minúsculas sin tildes, números, punto, guion o guion bajo';
  end if;

  select id into v_neg from public.negocios where codigo = v_negocio;
  if v_neg is null then raise exception 'No existe el negocio %', v_negocio; end if;

  select id into v_id from public.usuarios where negocio_id = v_neg and usuario = lower(trim(v_actual));
  if v_id is null then raise exception 'No existe el usuario % en %', v_actual, v_negocio; end if;
  if exists (select 1 from public.usuarios where negocio_id = v_neg and usuario = v_nuevo) then
    raise exception 'Ya existe un usuario % en %', v_nuevo, v_negocio;
  end if;

  v_correo := v_nuevo || '@' || v_negocio || '.pos.local';
  if exists (select 1 from auth.users where email = v_correo) then
    raise exception 'Ese correo interno ya está en uso: %', v_correo;
  end if;

  update public.usuarios set usuario = v_nuevo where id = v_id;
  update auth.users
     set email = v_correo,
         raw_user_meta_data = coalesce(raw_user_meta_data, '{}'::jsonb) || jsonb_build_object('usuario', v_nuevo)
   where id = v_id;
  if to_regclass('auth.identities') is not null then
    execute 'update auth.identities set identity_data = identity_data || jsonb_build_object(''email'', $1)
             where user_id = $2 and provider = ''email''' using v_correo, v_id;
  end if;

  insert into public.auditoria (negocio_id, usuario_id, accion, tabla, registro_id, detalle)
  values (v_neg, null, 'cambiar_usuario', 'usuarios', v_id::text,
          jsonb_build_object('antes', lower(trim(v_actual)), 'despues', v_nuevo, 'origen', 'SQL Editor'));

  raise notice 'Listo: % ahora entra como "%" en el negocio %', v_actual, v_nuevo, v_negocio;
end $$;

-- Comprobación: las dos columnas deben coincidir
select u.usuario, a.email, u.activo
from public.usuarios u join auth.users a on a.id = u.id
where u.negocio_id = (select id from public.negocios where codigo = 'la-tiendita')   -- <<< mismo código
order by u.usuario;
