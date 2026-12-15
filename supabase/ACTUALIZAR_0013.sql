-- =====================================================================
--  ACTUALIZACIÓN: Envíos con tarjetas de ventas, "entregado en mostrador"
--  e inversión de inventario por lotes (migración 0013)
--  Supabase → SQL Editor → pega todo y "Run". Ejecútalo UNA sola vez,
--  después de ACTUALIZAR_0012.sql.
-- =====================================================================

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
