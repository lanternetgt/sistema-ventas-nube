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
