-- =====================================================================
--  ACTUALIZACIÓN 0030 — Permisos por pantalla
--  Requiere haber ejecutado antes ACTUALIZAR_0029.sql.
--  Supabase → SQL Editor → pega todo → "Run". Se puede ejecutar más de una vez.
--   0030 · Cada pantalla trae los datos que necesita: por ejemplo, "Registrar
--          ventas" ya permite buscar productos, ver el stock y elegir clientes
--          sin tener que dar además "Ver productos" ni "Ver clientes".
-- =====================================================================

-- >>>>>>>>>>>>>>>>>>>> 0030_permisos_por_pantalla.sql
-- =====================================================================
--  0030 · Permisos por pantalla: cada pantalla trae lo que necesita
--  Antes, cada permiso protegía un tipo de dato y no una pantalla: quien
--  podía "Registrar ventas" pero no tenía "Ver productos" ni "Ver clientes"
--  entraba a Ventas sin catálogo ni stock. Ahora las consultas de apoyo
--  aceptan cualquiera de los permisos de las pantallas que las usan.
--  Los costos siguen protegidos (catalogo_productos no los incluye).
--   · Productos y existencias (sin costos): Ver productos, Crear/editar
--     productos, Registrar ventas, Crear cotizaciones, Ver/registrar
--     ingresos, Ver inventario, Crear envíos.
--   · Clientes: Ver/editar clientes, Registrar ventas, Crear cotizaciones,
--     Ver cuentas de crédito, Registrar abonos, Abrir cuentas de crédito.
--   · Pagos Crédito: Registrar abonos ya no exige además "Ver cuentas".
--   · Cuenta de crédito del cliente al vender: también "Vender al crédito".
--   · Proveedores y nombres de productos en Ingresos: también con los
--     permisos de Ingresos.
-- =====================================================================

-- ¿Tiene al menos uno de estos permisos? (el administrador los tiene todos)
create or replace function public.puede_alguno(p_permisos text[])
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1
    from public.usuarios u
    join public.roles r on r.id = u.rol_id
    where u.id = auth.uid() and u.activo
      and ( r.es_admin
            or exists (select 1 from public.rol_permisos rp
                       where rp.rol_id = r.id and rp.permiso = any (p_permisos)) )
  )
$$;

create or replace function public.exigir_alguno(p_permisos text[])
returns uuid language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.mi_negocio();
begin
  if v_neg is null then
    raise exception 'Sesión no válida o usuario inactivo' using errcode = '42501';
  end if;
  if not public.puede_alguno(p_permisos) then
    raise exception 'No tienes permiso para esta acción (%)', p_permisos[1] using errcode = '42501';
  end if;
  return v_neg;
end $$;

-- catalogo_productos: antes exigía solo productos.ver
create or replace function public.catalogo_productos(p_desde timestamptz default null)
returns table (id uuid, codigo text, codigo_barras text, nombre text, marca text, categoria_id uuid,
               precio_venta numeric, precio_minimo numeric, stock_minimo numeric, activo boolean,
               updated_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_alguno(array['productos.ver','productos.editar','ventas.crear','cotizaciones.crear','compras.ver','compras.crear','inventario.ver','envios.gestionar']);
begin
  return query
  select p.id, p.codigo, p.codigo_barras, p.nombre, p.marca, p.categoria_id, p.precio_venta,
         p.precio_minimo, p.stock_minimo, p.activo, p.updated_at
  from public.productos p
  where p.negocio_id = v_neg and (p_desde is null or p.updated_at > p_desde)
  order by p.updated_at;
end $$;

-- stock_sucursal: antes exigía solo productos.ver
create or replace function public.stock_sucursal(p_sucursal uuid)
returns table (producto_id uuid, cantidad numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_alguno(array['productos.ver','productos.editar','ventas.crear','cotizaciones.crear','compras.ver','compras.crear','inventario.ver','envios.gestionar']);
begin
  return query
  select s.producto_id, s.cantidad from public.stock s
  where s.negocio_id = v_neg and s.sucursal_id = p_sucursal;
end $$;

-- buscar_productos: antes exigía solo productos.ver
create or replace function public.buscar_productos(
  p_q text, p_sucursal uuid default null, p_limite int default 15, p_solo_activos boolean default true)
returns table (id uuid, codigo text, codigo_barras text, nombre text, marca text,
               precio_venta numeric, precio_minimo numeric, stock numeric, stock_total numeric)
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_neg uuid := public.exigir_alguno(array['productos.ver','productos.editar','ventas.crear','cotizaciones.crear','compras.ver','compras.crear','inventario.ver','envios.gestionar']);
  v_tok text[] := public.tokens_busqueda(p_q);
  v_q   text := public.normalizar(trim(p_q));
begin
  return query
  select p.id, p.codigo, p.codigo_barras, p.nombre, p.marca, p.precio_venta, p.precio_minimo,
         coalesce((select s.cantidad from public.stock s
                   where s.producto_id = p.id and s.sucursal_id = p_sucursal), 0),
         coalesce((select sum(s.cantidad) from public.stock s where s.producto_id = p.id), 0)
  from public.productos p
  where p.negocio_id = v_neg
    and (not p_solo_activos or p.activo)
    and (cardinality(v_tok) = 0
         or not exists (select 1 from unnest(v_tok) t where p.texto_busqueda not like '%' || t || '%'))
  order by
    (lower(p.codigo) = v_q or lower(coalesce(p.codigo_barras, '')) = v_q) desc,
    (public.normalizar(p.nombre) like v_q || '%') desc,
    similarity(p.texto_busqueda, v_q) desc,
    p.nombre
  limit greatest(1, least(p_limite, 100));
end $$;

-- catalogo_clientes: antes exigía solo clientes.ver
create or replace function public.catalogo_clientes(p_desde timestamptz default null)
returns table (id uuid, codigo text, nombre text, nit text, telefono text, email text, direccion text,
               es_consumidor_final boolean, activo boolean, updated_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_alguno(array['clientes.ver','clientes.editar','ventas.crear','cotizaciones.crear','credito.ver','credito.abonar','credito.gestionar']);
begin
  return query
  select c.id, c.codigo, c.nombre, c.nit, c.telefono, c.email, c.direccion, c.es_consumidor_final,
         c.activo, c.updated_at
  from public.clientes c
  where c.negocio_id = v_neg and (p_desde is null or c.updated_at > p_desde)
  order by c.updated_at;
end $$;

-- clientes_similares: antes exigía solo clientes.ver
create or replace function public.clientes_similares(p_nombre text, p_nit text default null)
returns table (id uuid, codigo text, nombre text, nit text, telefono text, motivo text)
language plpgsql stable security definer set search_path = public, extensions as $$
declare
  v_neg uuid := public.exigir_alguno(array['clientes.ver','clientes.editar','ventas.crear','cotizaciones.crear','credito.ver','credito.abonar','credito.gestionar']);
  v_nit text := upper(regexp_replace(coalesce(p_nit, ''), '[\s-]', '', 'g'));
begin
  return query
  select c.id, c.codigo, c.nombre, c.nit, c.telefono,
         case when v_nit not in ('', 'CF') and c.nit = v_nit then 'Mismo NIT' else 'Nombre parecido' end
  from public.clientes c
  where c.negocio_id = v_neg and c.activo and not c.es_consumidor_final
    and ( (v_nit not in ('', 'CF') and c.nit = v_nit)
          or similarity(public.normalizar(c.nombre), public.normalizar(p_nombre)) > 0.55 )
  order by (c.nit = v_nit) desc, similarity(public.normalizar(c.nombre), public.normalizar(p_nombre)) desc
  limit 5;
end $$;

-- abonos_recientes: antes exigía solo credito.ver
create or replace function public.abonos_recientes(p_limite int default 10)
returns table (id uuid, folio text, fecha timestamptz, cliente text, cliente_id uuid, monto numeric,
               metodo_pago text, referencia text, estado text, recibido_por text)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_alguno(array['credito.ver','credito.abonar']);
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

-- creditos_resumen: antes exigía solo credito.ver
create or replace function public.creditos_resumen(p_q text default null, p_estado text default null)
returns table (
  cuenta_id uuid, cliente_id uuid, codigo text, nombre text, nit text, telefono text, direccion text,
  limite numeric, saldo numeric, disponible numeric, dias_credito integer, estado text, notas text,
  apertura timestamptz, ventas_pendientes bigint, ventas_vencidas bigint, monto_vencido numeric,
  proximo_vencimiento date, ultimo_abono timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_alguno(array['credito.ver','credito.abonar']);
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

-- estado_cuenta: antes exigía solo credito.ver (Pagos Crédito lo usa para elegir ventas)
create or replace function public.estado_cuenta(p_cliente uuid, p_desde date default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_alguno(array['credito.ver','credito.abonar']);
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

create or replace function public.catalogo_conteo()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.mi_negocio();
begin
  if v_neg is null then raise exception 'Sesión no válida' using errcode = '42501'; end if;
  return jsonb_build_object(
    'productos', case when public.puede_alguno(array['productos.ver','productos.editar','ventas.crear','cotizaciones.crear','compras.ver','compras.crear','inventario.ver','envios.gestionar'])
                      then (select count(*) from public.productos where negocio_id = v_neg) end,
    'clientes',  case when public.puede_alguno(array['clientes.ver','clientes.editar','ventas.crear','cotizaciones.crear','credito.ver','credito.abonar','credito.gestionar'])
                      then (select count(*) from public.clientes where negocio_id = v_neg) end);
end $$;

-- Lectura directa de tablas
drop policy if exists sel on public.productos;
create policy sel on public.productos for select to authenticated
  using (negocio_id = public.mi_negocio()
         and public.puede_alguno(array['productos.editar','inventario.ver_costos','compras.ver','compras.crear']));

drop policy if exists sel on public.clientes;
create policy sel on public.clientes for select to authenticated
  using (negocio_id = public.mi_negocio()
         and public.puede_alguno(array['clientes.ver','clientes.editar','ventas.crear','cotizaciones.crear','credito.ver','credito.abonar','credito.gestionar']));

drop policy if exists sel on public.proveedores;
create policy sel on public.proveedores for select to authenticated
  using (negocio_id = public.mi_negocio()
         and public.puede_alguno(array['proveedores.ver','proveedores.editar','compras.ver','compras.crear']));

drop policy if exists sel on public.cuentas_credito;
create policy sel on public.cuentas_credito for select to authenticated
  using (negocio_id = public.mi_negocio()
         and public.puede_alguno(array['credito.ver','credito.vender','credito.abonar','credito.gestionar']));

drop policy if exists sel on public.abonos;
create policy sel on public.abonos for select to authenticated
  using (negocio_id = public.mi_negocio() and public.puede_alguno(array['credito.ver','credito.abonar']));

drop policy if exists sel on public.abono_aplicaciones;
create policy sel on public.abono_aplicaciones for select to authenticated
  using (negocio_id = public.mi_negocio() and public.puede_alguno(array['credito.ver','credito.abonar']));

update public.permisos_catalogo set descripcion = 'Consultar productos y existencias (sin costos)' where clave = 'productos.ver';

notify pgrst, 'reload schema';
