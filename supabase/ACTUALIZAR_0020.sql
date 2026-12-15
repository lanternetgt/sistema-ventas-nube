-- =====================================================================
--  ACTUALIZACIÓN: el respaldo lo activa o desactiva el superadmin (0020)
--  Supabase → SQL Editor → "Run". Una sola vez.
--  OJO: después de ejecutarla, el respaldo queda DESACTIVADO en todos los
--  negocios hasta que lo actives desde el panel de Plataforma.
-- =====================================================================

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
