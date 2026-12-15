-- =====================================================================
-- 0008_credito_consultas.sql — Consultas para las pantallas de crédito:
-- Cuentas de Crédito, Registro de Pagos y Estado de Cuenta.
-- Devuelven datos ya resumidos (poco tráfico).
-- =====================================================================

-- Lista de cuentas con saldo, disponible, ventas pendientes y vencidas
create or replace function public.creditos_resumen(p_q text default null, p_estado text default null)
returns table (
  cuenta_id uuid, cliente_id uuid, codigo text, nombre text, nit text, telefono text, direccion text,
  limite numeric, saldo numeric, disponible numeric, dias_credito integer, estado text, notas text,
  apertura timestamptz, ventas_pendientes bigint, ventas_vencidas bigint, monto_vencido numeric,
  proximo_vencimiento date, ultimo_abono timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_permiso('credito.ver');
  v_tok text[] := public.tokens_busqueda(p_q);
begin
  return query
  select cc.id, c.id, c.codigo, c.nombre, c.nit, c.telefono, c.direccion,
         cc.limite, cc.saldo,
         case when cc.limite is null then null else cc.limite - cc.saldo end,
         cc.dias_credito, cc.estado, cc.notas, cc.created_at,
         coalesce(p.pendientes, 0), coalesce(p.vencidas, 0), coalesce(p.monto_vencido, 0),
         p.proximo, (select max(a.fecha) from public.abonos a where a.cuenta_id = cc.id and a.estado = 'REGISTRADO')
  from public.cuentas_credito cc
  join public.clientes c on c.id = cc.cliente_id
  left join lateral (
    select count(*) as pendientes,
           count(*) filter (where v.fecha_vencimiento < current_date) as vencidas,
           coalesce(sum(v.saldo_pendiente) filter (where v.fecha_vencimiento < current_date), 0) as monto_vencido,
           min(v.fecha_vencimiento) as proximo
    from public.ventas v
    where v.cuenta_credito_id = cc.id and v.tipo_pago = 'CREDITO' and v.estado = 'COMPLETADA' and v.saldo_pendiente > 0
  ) p on true
  where cc.negocio_id = v_neg
    and (p_estado is null or cc.estado = p_estado)
    and (cardinality(v_tok) = 0
         or not exists (select 1 from unnest(v_tok) t where c.texto_busqueda not like '%' || t || '%'))
  order by cc.saldo desc, c.nombre;
end $$;

-- Estado de cuenta completo de un cliente: cuenta, ventas al crédito y abonos
create or replace function public.estado_cuenta(p_cliente uuid, p_desde date default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_permiso('credito.ver');
  v_res jsonb;
begin
  select jsonb_build_object(
    'cliente', jsonb_build_object('id', c.id, 'codigo', c.codigo, 'nombre', c.nombre, 'nit', c.nit,
                                  'telefono', c.telefono, 'direccion', c.direccion),
    'cuenta', (select jsonb_build_object('id', cc.id, 'limite', cc.limite, 'saldo', cc.saldo,
                                         'disponible', case when cc.limite is null then null else cc.limite - cc.saldo end,
                                         'dias_credito', cc.dias_credito, 'estado', cc.estado,
                                         'notas', cc.notas, 'apertura', cc.created_at)
               from public.cuentas_credito cc where cc.negocio_id = v_neg and cc.cliente_id = c.id),
    'ventas', coalesce((
       select jsonb_agg(jsonb_build_object(
                'id', v.id, 'folio', v.folio, 'fecha', v.fecha, 'total', v.total,
                'saldo_pendiente', v.saldo_pendiente, 'fecha_vencimiento', v.fecha_vencimiento,
                'estado', v.estado, 'vencida', v.estado = 'COMPLETADA' and v.saldo_pendiente > 0 and v.fecha_vencimiento < current_date,
                'items', (select count(*) from public.venta_detalle d where d.venta_id = v.id),
                'abonado', coalesce((select sum(ap.monto) from public.abono_aplicaciones ap
                                     join public.abonos a on a.id = ap.abono_id
                                     where ap.venta_id = v.id and a.estado = 'REGISTRADO'), 0))
              order by v.fecha)
       from public.ventas v
       where v.negocio_id = v_neg and v.cliente_id = c.id and v.tipo_pago = 'CREDITO'
         and (p_desde is null or v.fecha >= p_desde or v.saldo_pendiente > 0)), '[]'::jsonb),
    'abonos', coalesce((
       select jsonb_agg(jsonb_build_object(
                'id', a.id, 'folio', a.folio, 'fecha', a.fecha, 'monto', a.monto, 'metodo_pago', a.metodo_pago,
                'referencia', a.referencia, 'notas', a.notas, 'estado', a.estado, 'motivo_anulacion', a.motivo_anulacion,
                'recibido_por', (select u.nombre from public.usuarios u where u.id = a.usuario_id),
                'aplicado', (select coalesce(jsonb_agg(jsonb_build_object('venta', v.folio, 'monto', ap.monto)), '[]'::jsonb)
                             from public.abono_aplicaciones ap join public.ventas v on v.id = ap.venta_id
                             where ap.abono_id = a.id))
              order by a.fecha)
       from public.abonos a
       where a.negocio_id = v_neg and a.cliente_id = c.id and (p_desde is null or a.fecha >= p_desde)), '[]'::jsonb)
  )
  into v_res
  from public.clientes c
  where c.id = p_cliente and c.negocio_id = v_neg;

  if v_res is null then raise exception 'Cliente no encontrado'; end if;
  return v_res;
end $$;

-- Últimos abonos del negocio (para la pantalla de pagos)
create or replace function public.abonos_recientes(p_limite int default 10)
returns table (id uuid, folio text, fecha timestamptz, cliente text, cliente_id uuid, monto numeric,
               metodo_pago text, referencia text, estado text, recibido_por text)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('credito.ver');
begin
  return query
  select a.id, a.folio, a.fecha, c.nombre, c.id, a.monto, a.metodo_pago, a.referencia, a.estado, u.nombre
  from public.abonos a
  join public.clientes c on c.id = a.cliente_id
  left join public.usuarios u on u.id = a.usuario_id
  where a.negocio_id = v_neg
  order by a.fecha desc
  limit greatest(1, least(p_limite, 100));
end $$;

revoke execute on function public.creditos_resumen(text, text) from public, anon;
revoke execute on function public.estado_cuenta(uuid, date) from public, anon;
revoke execute on function public.abonos_recientes(int) from public, anon;
grant execute on function public.creditos_resumen(text, text) to authenticated, service_role;
grant execute on function public.estado_cuenta(uuid, date) to authenticated, service_role;
grant execute on function public.abonos_recientes(int) to authenticated, service_role;
