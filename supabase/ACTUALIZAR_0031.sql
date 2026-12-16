-- =====================================================================
--  ACTUALIZACIÓN 0031 — Cliente reconocido al vender sin permiso de editar
--  Requiere haber ejecutado antes ACTUALIZAR_0030.sql.
--  Supabase → SQL Editor → pega todo → "Run". Se puede ejecutar más de una vez.
--   0031 · Si un cliente se reconoce por NIT o nombre y quien vende no puede
--          editar clientes, se usa tal como está en lugar de rechazar la venta.
-- =====================================================================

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
