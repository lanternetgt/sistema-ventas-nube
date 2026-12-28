-- =====================================================================
--  VERIFICAR SEGURIDAD — solo lectura, no cambia nada.
--  Supabase → SQL Editor → pega todo → "Run". Revisa la columna "estado":
--  ✅ bien · ⚠️ revisar · ❌ corregir
-- =====================================================================
create or replace function pg_temp.verificar_seguridad()
returns table (chequeo text, estado text, detalle text) language plpgsql as $$
declare r record; v text; n int; hay_storage boolean;
begin
  -- 1) Todas las tablas del sistema con seguridad por filas (RLS) activa
  select count(*) into n from pg_tables t
   where t.schemaname = 'public' and t.tablename not like '\_%' and not t.rowsecurity;
  return query select 'RLS activa en todas las tablas'::text,
    case when n = 0 then '✅' else '❌' end,
    case when n = 0 then 'Cada negocio solo ve sus datos' else n || ' tabla(s) sin RLS: ' ||
      (select string_agg(tablename, ', ') from pg_tables where schemaname = 'public' and tablename not like '\_%' and not rowsecurity) end;

  -- 2) Funciones con privilegios elevados que fijan search_path (evita suplantación de funciones)
  select count(*) into n from pg_proc p join pg_namespace s on s.oid = p.pronamespace
   where s.nspname = 'public' and p.prosecdef
     and not exists (select 1 from unnest(coalesce(p.proconfig, '{}')) c where c like 'search_path=%');
  return query select 'Funciones SECURITY DEFINER con search_path'::text,
    case when n = 0 then '✅' else '⚠️' end,
    case when n = 0 then 'Todas fijan search_path' else n || ' función(es) sin search_path' end;

  -- 2b) Sin sesión solo se puede consultar el nombre y logo del negocio
  select string_agg(distinct p.proname, ', ') into v from pg_proc p join pg_namespace s on s.oid = p.pronamespace
   where s.nspname = 'public' and has_function_privilege('anon', p.oid, 'execute') and p.proname <> 'negocio_publico';
  return query select 'Sin sesión: solo nombre y logo del negocio'::text,
    case when v is null then '✅' else '❌' end,
    coalesce('Funciones abiertas sin sesión: ' || v || ' — ejecuta ACTUALIZAR_0033.sql', 'Ninguna otra función ni tabla abierta sin sesión');
  select string_agg(distinct table_name, ', ') into v from information_schema.role_table_grants
   where grantee = 'anon' and table_schema = 'public';
  if v is not null then
    return query select 'Tablas sin sesión'::text, '❌'::text, 'Con permisos para anon: ' || v || ' — ejecuta ACTUALIZAR_0033.sql';
  end if;

  -- 2c) Funciones internas y privilegios peligrosos
  select string_agg(distinct p.proname, ', ') into v from pg_proc p join pg_namespace s on s.oid = p.pronamespace
   where s.nspname = 'public' and has_function_privilege('authenticated', p.oid, 'execute')
     and (p.proname like '\_%' or p.proname in ('auditar', 'siguiente_folio') or p.prorettype = 'trigger'::regtype);
  return query select 'Funciones internas cerradas a la app'::text,
    case when v is null then '✅' else '⚠️' end,
    coalesce('Se pueden llamar: ' || v || ' — ejecuta ACTUALIZAR_0033.sql', 'Solo se llaman desde el propio sistema');
  select count(*) into n from information_schema.role_table_grants
   where grantee in ('anon', 'authenticated') and table_schema = 'public' and privilege_type in ('TRUNCATE', 'TRIGGER', 'REFERENCES');
  return query select 'Sin TRUNCATE/TRIGGER/REFERENCES desde la app'::text,
    case when n = 0 then '✅' else '⚠️' end,
    case when n = 0 then 'Nadie puede vaciar tablas' else n || ' permiso(s) de más — ejecuta ACTUALIZAR_0033.sql' end;

  -- 2d) Números válidos (sin NaN ni infinito) en todas las columnas numéricas
  select count(*) into n from information_schema.columns c join information_schema.tables t
      on t.table_schema = c.table_schema and t.table_name = c.table_name
   where c.table_schema = 'public' and c.data_type = 'numeric' and t.table_type = 'BASE TABLE'
     and not exists (select 1 from pg_constraint k where k.conrelid = format('public.%I', c.table_name)::regclass
                     and k.conname = left(c.table_name || '_' || c.column_name, 52) || '_es_numero');
  return query select 'Montos y cantidades siempre numéricos'::text,
    case when n = 0 then '✅' else '❌' end,
    case when n = 0 then 'Se rechaza "NaN" o infinito en todas las tablas' else n || ' columna(s) sin protección — ejecuta ACTUALIZAR_0033.sql' end;
  select count(*) into n from pg_constraint k join pg_namespace s on s.oid = k.connamespace
   where s.nspname = 'public' and k.conname like '%\_es\_numero' and not k.convalidated;
  if n > 0 then
    return query select 'Datos no numéricos existentes'::text, '⚠️'::text,
      n || ' columna(s) tienen valores NaN guardados antes de la protección. Avísame y lo revisamos.';
  end if;

  -- 3) Tabla auxiliar de la migración eliminada
  return query select 'Tabla temporal de migración borrada'::text,
    case when to_regclass('public._migracion') is null then '✅' else '⚠️' end,
    case when to_regclass('public._migracion') is null then 'No quedó la tabla _migracion' else 'Ejecuta: drop table public._migracion;' end;

  -- 4) Respaldo por negocio (lo controla el superadmin)
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'negocios' and column_name = 'respaldo_habilitado') then
    return query select 'Respaldo por negocio'::text, 'ℹ️'::text,
      coalesce((select string_agg(codigo || case when respaldo_habilitado then ' (permitido)' else ' (bloqueado)' end, ', ' order by codigo) from public.negocios), '-');
  end if;

  -- 5) Superadmin con verificación en dos pasos
  if to_regclass('auth.mfa_factors') is not null then
    select count(*) into n from public.superadmins s
     where not exists (select 1 from auth.mfa_factors f where f.user_id = s.user_id and f.status = 'verified');
    return query select 'Superadmin con verificación en dos pasos'::text,
      case when n = 0 then '✅' else '⚠️' end,
      case when n = 0 then 'Activa' else 'Actívala en el panel de Plataforma → Seguridad de tu cuenta' end;
  end if;

  -- 6) Almacenamiento de fotos y logos
  hay_storage := to_regclass('storage.buckets') is not null;
  if hay_storage then
    for r in execute $q$
      select b.id, b.public, b.file_size_limit, b.allowed_mime_types,
             (select count(*) from pg_policies p where p.schemaname = 'storage' and p.tablename = 'objects'
                and p.policyname like b.id || ':%') as politicas
        from storage.buckets b where b.id in ('entregas', 'marcas') order by b.id $q$
    loop
      if r.id = 'entregas' then
        return query select 'Fotos de entrega (privadas)'::text,
          case when not r.public and r.politicas >= 3 then '✅' else '❌' end,
          'público: ' || r.public || ', límite: ' || coalesce((r.file_size_limit / 1024)::text || ' KB', 'sin límite') || ', reglas: ' || r.politicas || ' de 3';
      else
        return query select 'Logos y fondos (públicos, solo el superadmin sube)'::text,
          case when r.politicas >= 3 then '✅' else '⚠️' end, 'reglas: ' || r.politicas;
        return query select 'Logos y fondos: no aceptan SVG (podría llevar código)'::text,
          case when r.allowed_mime_types is not null and not ('image/svg+xml' = any (r.allowed_mime_types)) then '✅' else '❌' end,
          case when r.allowed_mime_types is not null and not ('image/svg+xml' = any (r.allowed_mime_types))
               then 'formatos: ' || array_to_string(r.allowed_mime_types, ', ')
               else 'acepta SVG o cualquier formato — ejecuta ACTUALIZAR_0040.sql' end;
      end if;
    end loop;
    -- La regla de borrado usa owner_id (columna actual de Supabase Storage)
    return query select 'Regla "borrar foto huérfana" compatible'::text,
      case when exists (select 1 from information_schema.columns where table_schema = 'storage' and table_name = 'objects' and column_name = 'owner_id') then '✅' else '❌' end,
      'storage.objects.owner_id';
  end if;

  -- 6b) Logos y fondos ya guardados: https y sin SVG
  select count(*) into n from public.negocios
   where (logo_url is not null and logo_url !~* '^https://') or (fondo_url is not null and fondo_url !~* '^https://')
      or logo_url ~* '\.svg(\?|$)' or fondo_url ~* '\.svg(\?|$)';
  return query select 'Logos y fondos guardados (https, sin SVG)'::text,
    case when n = 0 then '✅' else '⚠️' end,
    case when n = 0 then 'todos bien' else n || ' negocio(s): vuelve a subir su logo/fondo desde la plataforma' end;

  -- 6c) 0041: sesiones, roles y datos ocultos
  if to_regprocedure('public.yo()') is null then
    return query select 'Revisión de seguridad 0041'::text, '❌'::text, 'falta: ejecuta ACTUALIZAR_0041.sql';
  else
    return query select 'Sesión cerrada deja de servir al instante'::text,
      case when public.sesiones_comprobables() then '✅' else '⚠️' end,
      case when public.sesiones_comprobables() then 'la base comprueba que la sesión siga abierta'
           else 'la base no puede leer auth.sessions: un pase copiado serviría hasta vencer (1 hora)' end;
    return query select 'Gestionar usuarios no da más poder'::text,
      case when (select count(*) from pg_trigger where tgname in ('roles_proteger', 'rol_permisos_proteger', 'usuario_sucursales_proteger') and not tgisinternal) = 3
            and pg_get_functiondef('public.tg_usuarios_proteger()'::regprocedure) like '%current_setting(''role''%' then '✅' else '❌' end,
      'roles, permisos y fichas de administradores protegidos';
    return query select 'Usuarios de entrada y costos ocultos'::text,
      case when not has_column_privilege('authenticated', 'public.usuarios', 'usuario', 'select')
            and not has_column_privilege('authenticated', 'public.venta_detalle', 'costo_unitario', 'select')
            and not has_column_privilege('authenticated', 'public.movimientos', 'costo_unitario', 'select')
            and not has_column_privilege('authenticated', 'public.historial_precios', 'costo_referencia', 'select') then '✅' else '❌' end,
      'solo se leen con su permiso';
  end if;

  -- 7) Registro público desactivado (se revisa en el panel, no por SQL)
  return query select 'Registro público de usuarios'::text, 'ℹ️'::text,
    'Revisa en Authentication → Sign In / Providers que "Allow new users to sign up" esté DESACTIVADO';
  return query select 'Cambio de contraseña'::text, 'ℹ️'::text,
    'Revisa en Authentication → Sign In / Providers → Email que "Require current password when changing password" esté ACTIVADO (si alguien copiara un pase, no podría cambiar la contraseña)';
end $$;

select * from pg_temp.verificar_seguridad();
