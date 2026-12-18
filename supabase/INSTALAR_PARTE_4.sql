-- =====================================================================
--  INSTALACIÓN NUEVA — PARTE 4 de 5
--  Solo para un proyecto de Supabase VACÍO. Ejecuta las partes en orden
--  (1, 2, ...) en SQL Editor → "Run". No ejecutes después los ACTUALIZAR_00xx:
--  estas partes ya los incluyen (migraciones 0001 a 0036).
--  Contiene: 0022_superadmin_2fa.sql, 0023_corte_caja.sql, 0024_ventas_sin_conexion.sql, 0025_clientes_edicion.sql, 0026_credito_al_vender.sql, 0027_anular_linea_ingreso.sql, 0028_estadisticas.sql, 0029_cotizacion_precios_libres.sql, 0030_permisos_por_pantalla.sql, 0031_cliente_sin_permiso_editar.sql, 0032_pantallas_independientes.sql
-- =====================================================================

-- >>>>>>>>>>>>>>>>>>>> 0022_superadmin_2fa.sql
-- =====================================================================
--  0022 · Verificación en dos pasos para el superadmin
--  Si el superadmin activó la verificación en dos pasos (factor TOTP
--  verificado), la base de datos solo lo reconoce como superadmin cuando su
--  sesión está verificada con el código (nivel aal2). Así, aunque alguien
--  obtenga su contraseña, sin el teléfono no puede administrar la plataforma.
--  Si no tiene factor activado, funciona igual que antes.
--
--  Si pierdes el teléfono: en Supabase → SQL Editor ejecuta
--    delete from auth.mfa_factors
--     where user_id = (select user_id from public.superadmins limit 1);
--  y vuelve a activarla desde el panel de Plataforma.
-- =====================================================================
create or replace function public.es_superadmin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.superadmins where user_id = auth.uid())
     and (coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
          or not exists (select 1 from auth.mfa_factors f
                          where f.user_id = auth.uid() and f.status = 'verified'))
$$;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0023_corte_caja.sql
-- =====================================================================
--  0023 · Corte de caja
--  Al cerrar el turno o el día: efectivo que DEBERÍA haber en caja contra el
--  efectivo CONTADO, con la diferencia y quién hizo el corte. Por sucursal.
--
--  Efectivo esperado = fondo inicial
--                    + ventas al contado en efectivo
--                    + abonos de crédito en efectivo
--                    − gastos pagados en efectivo
--                    − devoluciones de ventas al contado
--                    − ventas en efectivo de periodos anteriores anuladas en este periodo
--                    − abonos en efectivo de periodos anteriores anulados en este periodo
--  El periodo va desde el corte anterior de la sucursal (o el inicio del día si
--  es el primero) hasta el momento del corte. Tarjeta, transferencia y cuotas
--  se muestran aparte, solo como información.
-- =====================================================================

insert into public.permisos_catalogo (clave, modulo, descripcion, orden)
values ('caja.corte', 'Caja', 'Hacer y ver cortes de caja', 95)
on conflict (clave) do nothing;

create table if not exists public.cortes_caja (
  id                 uuid primary key default gen_random_uuid(),
  negocio_id         uuid not null references public.negocios(id) on delete cascade,
  sucursal_id        uuid not null references public.sucursales(id),
  folio              text not null,
  desde              timestamptz not null,
  hasta              timestamptz not null,
  fondo_inicial      numeric(14,2) not null default 0,
  ventas_efectivo    numeric(14,2) not null default 0,
  abonos_efectivo    numeric(14,2) not null default 0,
  gastos_efectivo    numeric(14,2) not null default 0,
  devoluciones       numeric(14,2) not null default 0,
  anulaciones        numeric(14,2) not null default 0,
  esperado           numeric(14,2) not null,
  contado            numeric(14,2) not null,
  diferencia         numeric(14,2) not null,
  queda_en_caja      numeric(14,2) not null default 0,   -- fondo para el siguiente turno
  otros_metodos      jsonb not null default '{}'::jsonb, -- tarjeta, transferencia, cuotas (informativo)
  conteo             jsonb,                              -- billetes y monedas contados (opcional)
  notas              text,
  usuario_id         uuid references public.usuarios(id),
  created_at         timestamptz not null default now(),
  unique (negocio_id, folio)
);
create index if not exists cortes_caja_suc on public.cortes_caja (negocio_id, sucursal_id, hasta desc);

alter table public.cortes_caja enable row level security;
drop policy if exists sel on public.cortes_caja;
create policy sel on public.cortes_caja for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('caja.corte'));
grant select on public.cortes_caja to authenticated;   -- se crean solo con registrar_corte()

-- Cálculo del corte en un momento dado (lo usan la vista previa y el registro)
create or replace function public._calcular_corte(p_neg uuid, p_suc uuid, p_hasta timestamptz)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_ult    public.cortes_caja;
  v_desde  timestamptz;
  v_tz     text := coalesce((select zona_horaria from public.negocios where id = p_neg), 'America/Guatemala');
  v_ventas numeric; v_nv int; v_abonos numeric; v_na int; v_gastos numeric; v_ng int;
  v_dev numeric; v_nd int; v_anv numeric; v_ana numeric; v_otros jsonb;
begin
  select * into v_ult from public.cortes_caja
   where negocio_id = p_neg and sucursal_id = p_suc order by hasta desc limit 1;
  -- Primer corte: desde el inicio del día (hora del negocio)
  v_desde := coalesce(v_ult.hasta, date_trunc('day', p_hasta at time zone v_tz) at time zone v_tz);

  select coalesce(sum(total), 0), count(*) into v_ventas, v_nv from public.ventas
   where negocio_id = p_neg and sucursal_id = p_suc and tipo_pago = 'CONTADO'
     and coalesce(upper(metodo_pago), 'EFECTIVO') = 'EFECTIVO'
     and fecha > v_desde and fecha <= p_hasta
     and (estado = 'COMPLETADA' or anulada_en > p_hasta);

  select coalesce(sum(monto), 0), count(*) into v_abonos, v_na from public.abonos
   where negocio_id = p_neg and sucursal_id = p_suc and upper(metodo_pago) = 'EFECTIVO'
     and fecha > v_desde and fecha <= p_hasta
     and (estado = 'REGISTRADO' or anulado_en > p_hasta);

  select coalesce(sum(monto), 0), count(*) into v_gastos, v_ng from public.gastos
   where negocio_id = p_neg and (sucursal_id = p_suc or sucursal_id is null)
     and upper(metodo_pago) = 'EFECTIVO' and estado = 'REGISTRADO'
     and created_at > v_desde and created_at <= p_hasta;

  select coalesce(sum(d.monto), 0), count(*) into v_dev, v_nd
    from public.devoluciones d join public.ventas v on v.id = d.venta_id
   where d.negocio_id = p_neg and v.sucursal_id = p_suc and v.tipo_pago = 'CONTADO'
     and coalesce(upper(v.metodo_pago), 'EFECTIVO') = 'EFECTIVO'
     and d.created_at > v_desde and d.created_at <= p_hasta;

  -- Dinero que ya se había contado en un corte anterior y se devolvió al anular
  select coalesce(sum(total), 0) into v_anv from public.ventas
   where negocio_id = p_neg and sucursal_id = p_suc and tipo_pago = 'CONTADO'
     and coalesce(upper(metodo_pago), 'EFECTIVO') = 'EFECTIVO'
     and estado = 'ANULADA' and fecha <= v_desde and anulada_en > v_desde and anulada_en <= p_hasta;
  select coalesce(sum(monto), 0) into v_ana from public.abonos
   where negocio_id = p_neg and sucursal_id = p_suc and upper(metodo_pago) = 'EFECTIVO'
     and estado = 'ANULADO' and fecha <= v_desde and anulado_en > v_desde and anulado_en <= p_hasta;

  -- Otras formas de pago (solo informativo)
  select coalesce(jsonb_object_agg(metodo, total), '{}'::jsonb) into v_otros from (
    select case when tipo_pago = 'CUOTAS' then 'CUOTAS' else upper(metodo_pago) end as metodo, sum(total) as total
      from public.ventas
     where negocio_id = p_neg and sucursal_id = p_suc and tipo_pago in ('CONTADO', 'CUOTAS') and estado = 'COMPLETADA'
       and (tipo_pago = 'CUOTAS' or coalesce(upper(metodo_pago), 'EFECTIVO') <> 'EFECTIVO')
       and fecha > v_desde and fecha <= p_hasta
     group by 1
    union all
    select 'ABONOS ' || upper(metodo_pago), sum(monto) from public.abonos
     where negocio_id = p_neg and sucursal_id = p_suc and upper(metodo_pago) <> 'EFECTIVO' and estado = 'REGISTRADO'
       and fecha > v_desde and fecha <= p_hasta
     group by 1) x;

  return jsonb_build_object(
    'desde', v_desde, 'hasta', p_hasta, 'es_primero', v_ult.id is null,
    'fondo_sugerido', coalesce(v_ult.queda_en_caja, 0),
    'ventas_efectivo', v_ventas, 'n_ventas', v_nv,
    'abonos_efectivo', v_abonos, 'n_abonos', v_na,
    'gastos_efectivo', v_gastos, 'n_gastos', v_ng,
    'devoluciones', v_dev, 'n_devoluciones', v_nd,
    'anulaciones', v_anv + v_ana,
    'otros_metodos', v_otros);
end $$;
revoke all on function public._calcular_corte(uuid, uuid, timestamptz) from public, anon, authenticated;

-- Vista previa del corte (no guarda nada)
create or replace function public.corte_preview(p_sucursal uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('caja.corte');
begin
  if not public.puedo_sucursal(p_sucursal) then
    raise exception 'No tienes acceso a esta sucursal' using errcode = '42501';
  end if;
  return public._calcular_corte(v_neg, p_sucursal, now());
end $$;

-- Registrar el corte: el esperado se vuelve a calcular en el servidor
create or replace function public.registrar_corte(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg    uuid := public.exigir_permiso('caja.corte');
  v_suc    uuid := (p->>'sucursal_id')::uuid;
  v_c      jsonb;
  v_fondo  numeric := round(coalesce((p->>'fondo_inicial')::numeric, 0), 2);
  v_cont   numeric := round((p->>'contado')::numeric, 2);
  v_queda  numeric := round(coalesce((p->>'queda_en_caja')::numeric, 0), 2);
  v_esp    numeric;
  r        public.cortes_caja;
begin
  if not public.puedo_sucursal(v_suc) then
    raise exception 'No tienes acceso a esta sucursal' using errcode = '42501';
  end if;
  if v_cont is null or v_cont < 0 then raise exception 'Escribe el efectivo contado'; end if;
  if v_fondo < 0 or v_queda < 0 then raise exception 'Los montos no pueden ser negativos'; end if;
  if v_queda > v_cont then raise exception 'Lo que queda en caja no puede ser mayor que lo contado'; end if;

  -- Un corte a la vez por sucursal
  perform pg_advisory_xact_lock(hashtext('corte_caja:' || v_suc::text));
  v_c := public._calcular_corte(v_neg, v_suc, now());
  v_esp := v_fondo + (v_c->>'ventas_efectivo')::numeric + (v_c->>'abonos_efectivo')::numeric
         - (v_c->>'gastos_efectivo')::numeric - (v_c->>'devoluciones')::numeric - (v_c->>'anulaciones')::numeric;

  insert into public.cortes_caja (negocio_id, sucursal_id, folio, desde, hasta, fondo_inicial, ventas_efectivo, abonos_efectivo,
    gastos_efectivo, devoluciones, anulaciones, esperado, contado, diferencia, queda_en_caja, otros_metodos, conteo, notas, usuario_id)
  values (v_neg, v_suc, public.siguiente_folio(v_neg, 'corte', 'CC'), (v_c->>'desde')::timestamptz, (v_c->>'hasta')::timestamptz,
    v_fondo, (v_c->>'ventas_efectivo')::numeric, (v_c->>'abonos_efectivo')::numeric, (v_c->>'gastos_efectivo')::numeric,
    (v_c->>'devoluciones')::numeric, (v_c->>'anulaciones')::numeric, v_esp, v_cont, v_cont - v_esp, v_queda,
    v_c->'otros_metodos', p->'conteo', nullif(trim(p->>'notas'), ''), auth.uid())
  returning * into r;

  perform public.auditar(v_neg, 'corte_caja', 'cortes_caja', r.id::text,
    jsonb_build_object('folio', r.folio, 'esperado', r.esperado, 'contado', r.contado, 'diferencia', r.diferencia));
  return to_jsonb(r) || jsonb_build_object('usuario', (select nombre from public.usuarios where id = auth.uid()),
                                           'sucursal', (select nombre from public.sucursales where id = v_suc));
end $$;

-- Historial de cortes
create or replace function public.lista_cortes(p_sucursal uuid default null, p_limite int default 100)
returns table (id uuid, folio text, sucursal text, desde timestamptz, hasta timestamptz, fondo_inicial numeric,
               ventas_efectivo numeric, abonos_efectivo numeric, gastos_efectivo numeric, devoluciones numeric, anulaciones numeric,
               esperado numeric, contado numeric, diferencia numeric, queda_en_caja numeric, otros_metodos jsonb, notas text, usuario text)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('caja.corte');
begin
  return query
    select c.id, c.folio, s.nombre, c.desde, c.hasta, c.fondo_inicial, c.ventas_efectivo, c.abonos_efectivo, c.gastos_efectivo,
           c.devoluciones, c.anulaciones, c.esperado, c.contado, c.diferencia, c.queda_en_caja, c.otros_metodos, c.notas, u.nombre
      from public.cortes_caja c
      join public.sucursales s on s.id = c.sucursal_id
      left join public.usuarios u on u.id = c.usuario_id
     where c.negocio_id = v_neg and (p_sucursal is null or c.sucursal_id = p_sucursal)
       and public.puedo_sucursal(c.sucursal_id)
     order by c.hasta desc
     limit greatest(1, least(p_limite, 500));
end $$;

revoke all on function public.corte_preview(uuid), public.registrar_corte(jsonb), public.lista_cortes(uuid, int) from public, anon;
grant execute on function public.corte_preview(uuid), public.registrar_corte(jsonb), public.lista_cortes(uuid, int) to authenticated;

-- El respaldo del negocio incluye los cortes de caja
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
    'envios','envio_detalle','categorias_gasto','gastos','cortes_caja','auditoria']
  loop
    execute format('select coalesce(jsonb_agg(to_jsonb(x)), ''[]''::jsonb) from public.%I x where x.negocio_id = $1', t)
      into v_tab using v_neg;
    v_res := v_res || jsonb_build_object(t, v_tab);
  end loop;
  perform public.auditar(v_neg, 'exportar_negocio', null, null, null);
  return v_res;
end $$;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0024_ventas_sin_conexion.sql
-- =====================================================================
--  0024 · Ventas sin conexión
--  Si se cae el internet, el navegador guarda las ventas de contado y las
--  envía al volver la conexión. Para que una venta NUNCA se registre dos veces
--  (por ejemplo, si la conexión se corta justo después de enviarla), cada venta
--  lleva un identificador único generado en el navegador (id_local): si llega
--  de nuevo, se devuelve la venta ya registrada.
--  hecha_sin_conexion guarda la hora real en que se hizo la venta sin internet;
--  la fecha de la venta (para reportes y cortes) es la del momento en que llegó.
--  registrar_venta queda igual que en 0004, con esos dos agregados.
-- =====================================================================
alter table public.ventas add column if not exists id_local uuid;
alter table public.ventas add column if not exists hecha_sin_conexion timestamptz;
create unique index if not exists ventas_id_local on public.ventas (negocio_id, id_local) where id_local is not null;

create or replace function public.registrar_venta(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg       uuid := public.exigir_permiso('ventas.crear');
  v_neg_row   public.negocios;
  v_suc       uuid := (p->>'sucursal_id')::uuid;
  v_tipo      text := upper(coalesce(nullif(p->>'tipo_pago', ''), 'CONTADO'));
  v_cli       uuid;
  v_cli_cf    boolean;
  v_id        uuid;
  v_folio     text;
  v_plan      public.planes_cuotas;
  v_recargo   numeric := 0;
  v_subtotal  numeric := 0;
  v_total     numeric := 0;
  v_cuenta    public.cuentas_credito;
  v_autoriz   uuid := nullif(p->>'autorizacion_id', '')::uuid;
  v_autorizado_por uuid;
  v_de_cotizacion boolean := coalesce(current_setting('app.precios_cotizacion', true), '') = 'on';
  e           jsonb;
  pr          public.productos;
  v_cant      numeric;
  v_precio    numeric;
  v_final     numeric;
  v_necesita_cambio boolean := false;
  v_necesita_bajo   boolean := false;
  v_id_local  uuid := nullif(p->>'id_local', '')::uuid;
  v_offline   timestamptz := nullif(p->>'hecha_sin_conexion', '')::timestamptz;
begin
  -- Venta hecha sin conexión que ya se había registrado (reintento): devolver la misma, no duplicar
  if v_id_local is not null then
    select jsonb_build_object('id', v.id, 'folio', v.folio, 'total', v.total, 'subtotal', v.subtotal,
                              'recargo', v.recargo, 'repetida', true)
      into e from public.ventas v where v.negocio_id = v_neg and v.id_local = v_id_local;
    if e is not null then return e; end if;
  end if;

  select * into v_neg_row from public.negocios where id = v_neg;
  if not public.puedo_sucursal(v_suc) then
    raise exception 'No tienes acceso a esa sucursal' using errcode = '42501';
  end if;
  if jsonb_typeof(p->'items') <> 'array' or jsonb_array_length(p->'items') = 0 then
    raise exception 'La venta no tiene productos';
  end if;
  if v_tipo not in ('CONTADO', 'CREDITO', 'CUOTAS') then
    raise exception 'Tipo de pago no válido';
  end if;

  v_cli := public._resolver_cliente(v_neg, p);
  select es_consumidor_final into v_cli_cf from public.clientes where id = v_cli;

  -- Cuotas: recargo porcentual según el plan
  if v_tipo = 'CUOTAS' then
    if not coalesce((v_neg_row.modulos->>'cuotas')::boolean, false) then
      raise exception 'El pago en cuotas no está habilitado';
    end if;
    select * into v_plan from public.planes_cuotas
    where id = (p->>'plan_cuotas_id')::uuid and negocio_id = v_neg and activo;
    if not found then raise exception 'Plan de cuotas no válido'; end if;
    v_recargo := v_plan.recargo_pct;
  end if;

  -- Revisión previa de precios: ¿hace falta permiso o autorización?
  for e in select * from jsonb_array_elements(p->'items') loop
    select * into pr from public.productos where id = (e->>'producto_id')::uuid and negocio_id = v_neg;
    if not found then raise exception 'Producto no encontrado'; end if;
    v_precio := coalesce(nullif(e->>'precio', '')::numeric, pr.precio_venta);
    if v_precio < 0 then raise exception 'Precio no válido para "%"', pr.nombre; end if;
    if not v_de_cotizacion then
      if v_precio <> pr.precio_venta then v_necesita_cambio := true; end if;
      if v_precio = 0 or (pr.precio_minimo is not null and v_precio < pr.precio_minimo) then
        v_necesita_bajo := true;
      end if;
    end if;
  end loop;
  if v_necesita_bajo then
    v_autorizado_por := public._permiso_o_autorizacion('ventas.precio_bajo_minimo', v_autoriz, 'venta_precio');
  elsif v_necesita_cambio then
    v_autorizado_por := public._permiso_o_autorizacion('ventas.modificar_precio', v_autoriz, 'venta_precio');
  end if;

  v_folio := public.siguiente_folio(v_neg, 'venta', 'V');
  insert into public.ventas (negocio_id, sucursal_id, folio, cliente_id, fecha, tipo_pago, metodo_pago,
                             plan_cuotas_id, cuotas, recargo_pct, notas, usuario_id, autorizado_por,
                             id_local, hecha_sin_conexion)
  values (v_neg, v_suc, v_folio, v_cli, now(), v_tipo, nullif(p->>'metodo_pago', ''),
          v_plan.id, v_plan.cuotas, v_recargo, p->>'notas', auth.uid(),
          case when v_autorizado_por <> auth.uid() then v_autorizado_por end,
          v_id_local, v_offline)
  returning id into v_id;

  for e in select * from jsonb_array_elements(p->'items') loop
    select * into pr from public.productos where id = (e->>'producto_id')::uuid;
    v_cant := (e->>'cantidad')::numeric;
    if v_cant is null or v_cant <= 0 then
      raise exception 'Cantidad no válida para "%"', pr.nombre;
    end if;
    if not pr.activo then raise exception 'El producto "%" está inactivo', pr.nombre; end if;
    v_precio := coalesce(nullif(e->>'precio', '')::numeric, pr.precio_venta);
    v_final  := round(v_precio * (1 + v_recargo / 100), 2);

    insert into public.venta_detalle (venta_id, negocio_id, producto_id, descripcion, cantidad,
                                      precio_lista, precio_unitario, precio_final, subtotal, costo_unitario)
    values (v_id, v_neg, pr.id, pr.nombre, v_cant, pr.precio_venta, v_precio, v_final,
            round(v_cant * v_final, 2), pr.costo_promedio);

    perform public._mover_stock(v_neg, v_suc, pr.id, -v_cant, 'VENTA', 'venta', v_id, v_folio,
                                pr.costo_promedio);
    v_subtotal := v_subtotal + round(v_cant * v_precio, 2);
    v_total    := v_total + round(v_cant * v_final, 2);
  end loop;

  -- Crédito: cuenta del cliente, límite y vencimiento
  if v_tipo = 'CREDITO' then
    if not coalesce((v_neg_row.modulos->>'credito')::boolean, false) then
      raise exception 'Las ventas al crédito no están habilitadas';
    end if;
    perform public.exigir_permiso('credito.vender');
    if v_cli_cf then
      raise exception 'Para vender al crédito selecciona un cliente (no Consumidor final)';
    end if;
    select * into v_cuenta from public.cuentas_credito
    where negocio_id = v_neg and cliente_id = v_cli for update;
    if not found then
      if not public.tengo_permiso('credito.gestionar') then
        raise exception 'El cliente no tiene cuenta de crédito. Pide a un encargado que la abra.';
      end if;
      insert into public.cuentas_credito (negocio_id, cliente_id, limite, dias_credito)
      values (v_neg, v_cli, nullif(v_neg_row.credito_limite_default, 0), v_neg_row.credito_dias_default)
      returning * into v_cuenta;
    end if;
    if v_cuenta.estado <> 'ACTIVA' then
      raise exception 'La cuenta de crédito del cliente está %', lower(v_cuenta.estado);
    end if;
    if v_cuenta.limite is not null and v_cuenta.saldo + v_total > v_cuenta.limite then
      raise exception 'La venta excede el límite de crédito. Límite: %, saldo actual: %, venta: %',
        v_cuenta.limite, v_cuenta.saldo, v_total;
    end if;
    update public.cuentas_credito set saldo = saldo + v_total where id = v_cuenta.id;
    update public.ventas set cuenta_credito_id = v_cuenta.id, saldo_pendiente = v_total,
                             fecha_vencimiento = current_date + v_cuenta.dias_credito
    where id = v_id;
  end if;

  update public.ventas set subtotal = v_subtotal, recargo = v_total - v_subtotal, total = v_total
  where id = v_id;

  return jsonb_build_object('id', v_id, 'folio', v_folio, 'total', v_total,
                            'subtotal', v_subtotal, 'recargo', v_total - v_subtotal);
end $$;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0025_clientes_edicion.sql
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

-- >>>>>>>>>>>>>>>>>>>> 0026_credito_al_vender.sql
-- =====================================================================
--  0026 · Crédito al vender (como el sistema anterior)
--  * La cuenta de crédito del cliente debe existir antes de vender al
--    crédito (se abre en Cuentas Crédito con su límite); ya no se crea sola.
--  * Exceder el límite ya no es un rechazo seco: requiere el permiso nuevo
--    credito.exceder_limite o la autorización de un encargado (usuario y
--    contraseña), igual que en la versión anterior. Queda en la auditoría.
--  registrar_venta queda igual que en 0024, con esos dos cambios.
-- =====================================================================
insert into public.permisos_catalogo (clave, modulo, descripcion, orden)
values ('credito.exceder_limite', 'Crédito', 'Vender al crédito por encima del límite', 75)
on conflict (clave) do nothing;

-- Los roles "Gerente" existentes reciben el permiso (los negocios nuevos lo tienen por defecto)
insert into public.rol_permisos (rol_id, negocio_id, permiso)
select r.id, r.negocio_id, 'credito.exceder_limite'
from public.roles r
where r.nombre = 'Gerente' and not r.es_admin
on conflict do nothing;

create or replace function public.registrar_venta(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg       uuid := public.exigir_permiso('ventas.crear');
  v_neg_row   public.negocios;
  v_suc       uuid := (p->>'sucursal_id')::uuid;
  v_tipo      text := upper(coalesce(nullif(p->>'tipo_pago', ''), 'CONTADO'));
  v_cli       uuid;
  v_cli_cf    boolean;
  v_id        uuid;
  v_folio     text;
  v_plan      public.planes_cuotas;
  v_recargo   numeric := 0;
  v_subtotal  numeric := 0;
  v_total     numeric := 0;
  v_cuenta    public.cuentas_credito;
  v_autoriz   uuid := nullif(p->>'autorizacion_id', '')::uuid;
  v_autorizado_por uuid;
  v_excede_por uuid;
  v_de_cotizacion boolean := coalesce(current_setting('app.precios_cotizacion', true), '') = 'on';
  e           jsonb;
  pr          public.productos;
  v_cant      numeric;
  v_precio    numeric;
  v_final     numeric;
  v_necesita_cambio boolean := false;
  v_necesita_bajo   boolean := false;
  v_id_local  uuid := nullif(p->>'id_local', '')::uuid;
  v_offline   timestamptz := nullif(p->>'hecha_sin_conexion', '')::timestamptz;
begin
  -- Venta hecha sin conexión que ya se había registrado (reintento): devolver la misma, no duplicar
  if v_id_local is not null then
    select jsonb_build_object('id', v.id, 'folio', v.folio, 'total', v.total, 'subtotal', v.subtotal,
                              'recargo', v.recargo, 'repetida', true)
      into e from public.ventas v where v.negocio_id = v_neg and v.id_local = v_id_local;
    if e is not null then return e; end if;
  end if;

  select * into v_neg_row from public.negocios where id = v_neg;
  if not public.puedo_sucursal(v_suc) then
    raise exception 'No tienes acceso a esa sucursal' using errcode = '42501';
  end if;
  if jsonb_typeof(p->'items') <> 'array' or jsonb_array_length(p->'items') = 0 then
    raise exception 'La venta no tiene productos';
  end if;
  if v_tipo not in ('CONTADO', 'CREDITO', 'CUOTAS') then
    raise exception 'Tipo de pago no válido';
  end if;

  v_cli := public._resolver_cliente(v_neg, p);
  select es_consumidor_final into v_cli_cf from public.clientes where id = v_cli;

  -- Cuotas: recargo porcentual según el plan
  if v_tipo = 'CUOTAS' then
    if not coalesce((v_neg_row.modulos->>'cuotas')::boolean, false) then
      raise exception 'El pago en cuotas no está habilitado';
    end if;
    select * into v_plan from public.planes_cuotas
    where id = (p->>'plan_cuotas_id')::uuid and negocio_id = v_neg and activo;
    if not found then raise exception 'Plan de cuotas no válido'; end if;
    v_recargo := v_plan.recargo_pct;
  end if;

  -- Revisión previa de precios: ¿hace falta permiso o autorización?
  for e in select * from jsonb_array_elements(p->'items') loop
    select * into pr from public.productos where id = (e->>'producto_id')::uuid and negocio_id = v_neg;
    if not found then raise exception 'Producto no encontrado'; end if;
    v_precio := coalesce(nullif(e->>'precio', '')::numeric, pr.precio_venta);
    if v_precio < 0 then raise exception 'Precio no válido para "%"', pr.nombre; end if;
    if not v_de_cotizacion then
      if v_precio <> pr.precio_venta then v_necesita_cambio := true; end if;
      if v_precio = 0 or (pr.precio_minimo is not null and v_precio < pr.precio_minimo) then
        v_necesita_bajo := true;
      end if;
    end if;
  end loop;
  if v_necesita_bajo then
    v_autorizado_por := public._permiso_o_autorizacion('ventas.precio_bajo_minimo', v_autoriz, 'venta_precio');
  elsif v_necesita_cambio then
    v_autorizado_por := public._permiso_o_autorizacion('ventas.modificar_precio', v_autoriz, 'venta_precio');
  end if;

  v_folio := public.siguiente_folio(v_neg, 'venta', 'V');
  insert into public.ventas (negocio_id, sucursal_id, folio, cliente_id, fecha, tipo_pago, metodo_pago,
                             plan_cuotas_id, cuotas, recargo_pct, notas, usuario_id, autorizado_por,
                             id_local, hecha_sin_conexion)
  values (v_neg, v_suc, v_folio, v_cli, now(), v_tipo, nullif(p->>'metodo_pago', ''),
          v_plan.id, v_plan.cuotas, v_recargo, p->>'notas', auth.uid(),
          case when v_autorizado_por <> auth.uid() then v_autorizado_por end,
          v_id_local, v_offline)
  returning id into v_id;

  for e in select * from jsonb_array_elements(p->'items') loop
    select * into pr from public.productos where id = (e->>'producto_id')::uuid;
    v_cant := (e->>'cantidad')::numeric;
    if v_cant is null or v_cant <= 0 then
      raise exception 'Cantidad no válida para "%"', pr.nombre;
    end if;
    if not pr.activo then raise exception 'El producto "%" está inactivo', pr.nombre; end if;
    v_precio := coalesce(nullif(e->>'precio', '')::numeric, pr.precio_venta);
    v_final  := round(v_precio * (1 + v_recargo / 100), 2);

    insert into public.venta_detalle (venta_id, negocio_id, producto_id, descripcion, cantidad,
                                      precio_lista, precio_unitario, precio_final, subtotal, costo_unitario)
    values (v_id, v_neg, pr.id, pr.nombre, v_cant, pr.precio_venta, v_precio, v_final,
            round(v_cant * v_final, 2), pr.costo_promedio);

    perform public._mover_stock(v_neg, v_suc, pr.id, -v_cant, 'VENTA', 'venta', v_id, v_folio,
                                pr.costo_promedio);
    v_subtotal := v_subtotal + round(v_cant * v_precio, 2);
    v_total    := v_total + round(v_cant * v_final, 2);
  end loop;

  -- Crédito: cuenta del cliente, límite y vencimiento
  if v_tipo = 'CREDITO' then
    if not coalesce((v_neg_row.modulos->>'credito')::boolean, false) then
      raise exception 'Las ventas al crédito no están habilitadas';
    end if;
    perform public.exigir_permiso('credito.vender');
    if v_cli_cf then
      raise exception 'Para vender al crédito selecciona un cliente (no Consumidor final)';
    end if;
    select * into v_cuenta from public.cuentas_credito
    where negocio_id = v_neg and cliente_id = v_cli for update;
    if not found then
      -- Como el sistema anterior: para vender al crédito la cuenta ya debe existir
      -- (se abre en Cuentas Crédito con su límite). No se crea automáticamente.
      raise exception 'El cliente % no tiene cuenta de crédito. Ábrela primero en Cuentas Crédito con su límite.',
        (select nombre from public.clientes where id = v_cli);
    end if;
    if v_cuenta.estado <> 'ACTIVA' then
      raise exception 'La cuenta de crédito del cliente está %', lower(v_cuenta.estado);
    end if;
    if v_cuenta.limite is not null and v_cuenta.saldo + v_total > v_cuenta.limite then
      -- Exceder el límite: con permiso propio, con la autorización que ya dio un encargado
      -- en esta misma venta (p. ej. por un cambio de precio) o con una nueva autorización.
      if public.tengo_permiso('credito.exceder_limite') then
        v_excede_por := auth.uid();
      elsif v_autorizado_por is not null and v_autorizado_por <> auth.uid() then
        v_excede_por := v_autorizado_por;   -- el pase de esta venta ya lo dio un encargado
      elsif v_autoriz is not null then
        v_excede_por := public._permiso_o_autorizacion('credito.exceder_limite', v_autoriz, 'venta_precio');
      else
        raise exception 'La venta excede el límite de crédito (límite %, saldo %, disponible %, venta %) (credito.exceder_limite)',
          v_cuenta.limite, v_cuenta.saldo, greatest(v_cuenta.limite - v_cuenta.saldo, 0), v_total
          using errcode = '42501', hint = 'requiere_autorizacion';
      end if;
      update public.ventas set autorizado_por = coalesce(autorizado_por, case when v_excede_por <> auth.uid() then v_excede_por end)
      where id = v_id;
      perform public.auditar(v_neg, 'credito_limite_excedido', 'ventas', v_id::text,
        jsonb_build_object('folio', v_folio, 'limite', v_cuenta.limite, 'saldo', v_cuenta.saldo,
                           'venta', v_total, 'autorizado_por', v_excede_por));
    end if;
    update public.cuentas_credito set saldo = saldo + v_total where id = v_cuenta.id;
    update public.ventas set cuenta_credito_id = v_cuenta.id, saldo_pendiente = v_total,
                             fecha_vencimiento = current_date + v_cuenta.dias_credito
    where id = v_id;
  end if;

  update public.ventas set subtotal = v_subtotal, recargo = v_total - v_subtotal, total = v_total
  where id = v_id;

  return jsonb_build_object('id', v_id, 'folio', v_folio, 'total', v_total,
                            'subtotal', v_subtotal, 'recargo', v_total - v_subtotal);
end $$;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0027_anular_linea_ingreso.sql
-- =====================================================================
--  0027 · Anular una sola línea de un ingreso (como el sistema anterior)
--  Retira del inventario solo ese producto (queda en el kardex como
--  ANULA_COMPRA), revierte su efecto en el costo promedio, quita la línea
--  y recalcula el total del ingreso. Si ya se vendió esa mercadería y no
--  hay stock suficiente, no se permite. Si era la última línea, el ingreso
--  completo queda ANULADO. Todo queda en la auditoría con los datos de la línea.
-- =====================================================================
create or replace function public.anular_linea_compra(p_detalle uuid, p_motivo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_permiso('compras.anular');
  d     public.compra_detalle;
  c     public.compras;
  v_nombre text;
  v_stock_total numeric;
  v_quedan int;
  v_total numeric;
begin
  if coalesce(trim(p_motivo), '') = '' then raise exception 'Indica el motivo de la anulación'; end if;
  select * into d from public.compra_detalle where id = p_detalle and negocio_id = v_neg;
  if not found then raise exception 'Línea de ingreso no encontrada'; end if;
  select * into c from public.compras where id = d.compra_id for update;
  if c.estado = 'ANULADA' then raise exception 'El ingreso % ya está anulado', c.folio; end if;
  select nombre into v_nombre from public.productos where id = d.producto_id;

  select count(*) into v_quedan from public.compra_detalle where compra_id = c.id and id <> d.id;
  if v_quedan = 0 then
    -- Última línea: se anula el ingreso completo
    return public.anular_compra(c.id, p_motivo) || jsonb_build_object('ingreso_anulado', true);
  end if;

  perform public._mover_stock(v_neg, c.sucursal_id, d.producto_id, -d.cantidad, 'ANULA_COMPRA',
                              'compra', c.id, c.folio, d.costo_unitario, p_motivo);
  select coalesce(sum(cantidad), 0) into v_stock_total from public.stock where producto_id = d.producto_id;
  if v_stock_total > 0 then
    update public.productos
       set costo_promedio = greatest(0, round(((v_stock_total + d.cantidad) * costo_promedio
                                               - d.cantidad * d.costo_unitario) / v_stock_total, 4))
     where id = d.producto_id
       and ((v_stock_total + d.cantidad) * costo_promedio - d.cantidad * d.costo_unitario) > 0;
  end if;

  delete from public.compra_detalle where id = d.id;
  select coalesce(sum(subtotal), 0) into v_total from public.compra_detalle where compra_id = c.id;
  update public.compras set total = v_total where id = c.id;

  perform public.auditar(v_neg, 'anular_linea_compra', 'compras', c.id::text,
    jsonb_build_object('folio', c.folio, 'motivo', p_motivo, 'producto', v_nombre, 'producto_id', d.producto_id,
                       'cantidad', d.cantidad, 'costo_unitario', d.costo_unitario, 'subtotal', d.subtotal,
                       'total_anterior', c.total, 'total_nuevo', v_total));
  return jsonb_build_object('folio', c.folio, 'total', v_total, 'producto', v_nombre, 'ingreso_anulado', false);
end $$;
revoke execute on function public.anular_linea_compra(uuid, text) from public, anon;
grant execute on function public.anular_linea_compra(uuid, text) to authenticated;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0028_estadisticas.sql
-- =====================================================================
--  0028 · Estadísticas por cliente y por producto (resumen_ventas.html)
--  Devuelve cada línea vendida del período (ventas completadas, sin lo
--  devuelto) con su inversión calculada con PEPS/FIFO GLOBAL, igual que el
--  sistema anterior: los lotes de ingreso de cada producto se ordenan del
--  más antiguo al más nuevo y las ventas del período los van consumiendo en
--  orden de fecha. Las unidades sin lote con costo no suman inversión.
--  El navegador agrupa por cliente o por producto; los costos se calculan
--  aquí para no tener que descargar todos los ingresos.
-- =====================================================================
create or replace function public.estadisticas_ventas(
  p_desde timestamptz, p_hasta timestamptz, p_sucursal uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_neg uuid := public.exigir_permiso('reportes.ver');
  v_res jsonb;
begin
  if p_hasta <= p_desde then raise exception 'La fecha inicio no puede ser mayor que la fecha fin'; end if;
  with lin as (
    select d.id, x.id as venta, x.folio, x.fecha, x.tipo_pago, x.cliente_id, d.producto_id,
           (d.cantidad - d.cantidad_devuelta) as cant, d.precio_final,
           round((d.cantidad - d.cantidad_devuelta) * d.precio_final, 2) as total
    from public.ventas x
    join public.venta_detalle d on d.venta_id = x.id
    where x.negocio_id = v_neg and x.estado = 'COMPLETADA'
      and x.fecha >= p_desde and x.fecha < p_hasta
      and (p_sucursal is null or x.sucursal_id = p_sucursal)
      and d.cantidad - d.cantidad_devuelta > 0
  ),
  acum as (   -- tramo de unidades que consume cada línea: (fin - cant, fin]
    select l.*, sum(l.cant) over (partition by l.producto_id order by l.fecha, l.folio, l.id
                                  rows unbounded preceding) as fin
    from lin l
  ),
  lotes as (  -- tramo de unidades de cada lote: (l_fin - cantidad, l_fin]
    select d.producto_id, d.cantidad, d.costo_unitario,
           sum(d.cantidad) over (partition by d.producto_id order by c.fecha, d.linea
                                 rows unbounded preceding) as l_fin
    from public.compra_detalle d
    join public.compras c on c.id = d.compra_id
    where c.negocio_id = v_neg and c.estado = 'REGISTRADA' and d.cantidad > 0 and d.costo_unitario > 0
      and d.producto_id in (select producto_id from lin)
  ),
  inv as (
    select a.id,
           coalesce(sum(greatest(0, least(a.fin, l.l_fin) - greatest(a.fin - a.cant, l.l_fin - l.cantidad))
                        * l.costo_unitario), 0) as inversion
    from acum a left join lotes l on l.producto_id = a.producto_id
    group by a.id
  )
  select jsonb_build_object(
    'lineas', coalesce((
      select jsonb_agg(jsonb_build_object(
               'v', a.venta, 'f', a.folio, 't', a.fecha, 'tp', a.tipo_pago, 'c', a.cliente_id, 'p', a.producto_id,
               'q', a.cant, 'pu', a.precio_final, 'tot', a.total, 'inv', round(i.inversion, 4))
             order by a.fecha desc)
      from acum a join inv i on i.id = a.id), '[]'::jsonb),
    'clientes', coalesce((
      select jsonb_object_agg(c.id, jsonb_build_object('n', c.nombre, 'cod', c.codigo, 'tel', c.telefono,
               'nit', c.nit, 'email', c.email, 'cf', c.es_consumidor_final))
      from public.clientes c where c.id in (select cliente_id from lin)), '{}'::jsonb),
    'productos', coalesce((
      select jsonb_object_agg(p.id, jsonb_build_object('n', p.nombre, 'cod', p.codigo, 'm', p.marca))
      from public.productos p where p.id in (select producto_id from lin)), '{}'::jsonb)
  ) into v_res;
  return v_res;
end $$;
revoke execute on function public.estadisticas_ventas(timestamptz, timestamptz, uuid) from public, anon;
grant execute on function public.estadisticas_ventas(timestamptz, timestamptz, uuid) to authenticated;

notify pgrst, 'reload schema';

-- >>>>>>>>>>>>>>>>>>>> 0029_cotizacion_precios_libres.sql
-- =====================================================================
--  0029 · Precios libres en cotizaciones (como el sistema anterior)
--  Al crear o editar una cotización se puede cambiar el precio de cada
--  producto sin permiso especial ni autorización. Si es en cuotas, el
--  recargo del plan se suma al precio de cada producto (igual que antes).
--  guardar_cotizacion queda igual que en 0004, sin la revisión de permiso.
-- =====================================================================
create or replace function public.guardar_cotizacion(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg    uuid := public.exigir_permiso('cotizaciones.crear');
  v_id     uuid := nullif(p->>'id', '')::uuid;
  v_suc    uuid := (p->>'sucursal_id')::uuid;
  v_tipo   text := upper(coalesce(nullif(p->>'tipo_pago', ''), 'CONTADO'));
  v_cli    uuid;
  v_folio  text;
  v_plan   public.planes_cuotas;
  v_rec    numeric := 0;
  v_sub    numeric := 0;
  v_tot    numeric := 0;
  v_orden  int := 0;
  e        jsonb;
  pr       public.productos;
  v_cant   numeric;
  v_precio numeric;
  v_final  numeric;
begin
  if not public.puedo_sucursal(v_suc) then
    raise exception 'No tienes acceso a esa sucursal' using errcode = '42501';
  end if;
  if jsonb_typeof(p->'items') <> 'array' or jsonb_array_length(p->'items') = 0 then
    raise exception 'La cotización no tiene productos';
  end if;
  v_cli := public._resolver_cliente(v_neg, p);
  if v_tipo = 'CUOTAS' then
    select * into v_plan from public.planes_cuotas
    where id = (p->>'plan_cuotas_id')::uuid and negocio_id = v_neg and activo;
    if not found then raise exception 'Plan de cuotas no válido'; end if;
    v_rec := v_plan.recargo_pct;
  end if;

  if v_id is null then
    v_folio := public.siguiente_folio(v_neg, 'cotizacion', 'COT');
    insert into public.cotizaciones (negocio_id, sucursal_id, folio, cliente_id, validez_dias, tipo_pago,
                                     plan_cuotas_id, recargo_pct, notas, usuario_id)
    values (v_neg, v_suc, v_folio, v_cli, coalesce((p->>'validez_dias')::int, 15), v_tipo,
            v_plan.id, v_rec, p->>'notas', auth.uid())
    returning id into v_id;
  else
    update public.cotizaciones
       set cliente_id = v_cli, sucursal_id = v_suc, validez_dias = coalesce((p->>'validez_dias')::int, validez_dias),
           tipo_pago = v_tipo, plan_cuotas_id = v_plan.id, recargo_pct = v_rec, notas = p->>'notas'
     where id = v_id and negocio_id = v_neg and estado = 'PENDIENTE'
    returning folio into v_folio;
    if v_folio is null then raise exception 'Solo se pueden editar cotizaciones pendientes'; end if;
    delete from public.cotizacion_detalle where cotizacion_id = v_id;
  end if;

  for e in select * from jsonb_array_elements(p->'items') loop
    select * into pr from public.productos where id = (e->>'producto_id')::uuid and negocio_id = v_neg;
    if not found then raise exception 'Producto no encontrado'; end if;
    v_cant := (e->>'cantidad')::numeric;
    if v_cant is null or v_cant <= 0 then raise exception 'Cantidad no válida para "%"', pr.nombre; end if;
    v_precio := coalesce(nullif(e->>'precio', '')::numeric, pr.precio_venta);
    if v_precio < 0 then raise exception 'Precio no válido para "%"', pr.nombre; end if;
    v_final := round(v_precio * (1 + v_rec / 100), 2);
    v_orden := v_orden + 1;
    insert into public.cotizacion_detalle (cotizacion_id, negocio_id, producto_id, descripcion, cantidad,
                                           precio_unitario, precio_final, subtotal, orden)
    values (v_id, v_neg, pr.id, coalesce(nullif(e->>'descripcion', ''), pr.nombre), v_cant,
            v_precio, v_final, round(v_cant * v_final, 2), v_orden);
    v_sub := v_sub + round(v_cant * v_precio, 2);
    v_tot := v_tot + round(v_cant * v_final, 2);
  end loop;

  update public.cotizaciones set subtotal = v_sub, recargo = v_tot - v_sub, total = v_tot where id = v_id;
  return jsonb_build_object('id', v_id, 'folio', v_folio, 'total', v_tot);
end $$;

notify pgrst, 'reload schema';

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

-- >>>>>>>>>>>>>>>>>>>> 0032_pantallas_independientes.sql
-- =====================================================================
--  0032 · Cada pestaña funciona sola
--  Convertir una cotización en venta (también al crédito, si el cliente
--  tiene cuenta) solo requiere "Convertir cotización en venta"; ya no exige
--  además los permisos de la pestaña Ventas. El límite de crédito se sigue
--  respetando (exceder requiere permiso o autorización de un encargado).
--  registrar_venta queda igual que en 0026, con esos dos cambios.
-- =====================================================================
create or replace function public.registrar_venta(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  -- Al convertir una cotización basta con poder convertirla (la pestaña Cotizaciones funciona sola)
  v_neg       uuid := public.exigir_alguno(case when coalesce(current_setting('app.precios_cotizacion', true), '') = 'on'
                                                 then array['ventas.crear', 'cotizaciones.convertir']
                                                 else array['ventas.crear'] end);
  v_neg_row   public.negocios;
  v_suc       uuid := (p->>'sucursal_id')::uuid;
  v_tipo      text := upper(coalesce(nullif(p->>'tipo_pago', ''), 'CONTADO'));
  v_cli       uuid;
  v_cli_cf    boolean;
  v_id        uuid;
  v_folio     text;
  v_plan      public.planes_cuotas;
  v_recargo   numeric := 0;
  v_subtotal  numeric := 0;
  v_total     numeric := 0;
  v_cuenta    public.cuentas_credito;
  v_autoriz   uuid := nullif(p->>'autorizacion_id', '')::uuid;
  v_autorizado_por uuid;
  v_excede_por uuid;
  v_de_cotizacion boolean := coalesce(current_setting('app.precios_cotizacion', true), '') = 'on';
  e           jsonb;
  pr          public.productos;
  v_cant      numeric;
  v_precio    numeric;
  v_final     numeric;
  v_necesita_cambio boolean := false;
  v_necesita_bajo   boolean := false;
  v_id_local  uuid := nullif(p->>'id_local', '')::uuid;
  v_offline   timestamptz := nullif(p->>'hecha_sin_conexion', '')::timestamptz;
begin
  -- Venta hecha sin conexión que ya se había registrado (reintento): devolver la misma, no duplicar
  if v_id_local is not null then
    select jsonb_build_object('id', v.id, 'folio', v.folio, 'total', v.total, 'subtotal', v.subtotal,
                              'recargo', v.recargo, 'repetida', true)
      into e from public.ventas v where v.negocio_id = v_neg and v.id_local = v_id_local;
    if e is not null then return e; end if;
  end if;

  select * into v_neg_row from public.negocios where id = v_neg;
  if not public.puedo_sucursal(v_suc) then
    raise exception 'No tienes acceso a esa sucursal' using errcode = '42501';
  end if;
  if jsonb_typeof(p->'items') <> 'array' or jsonb_array_length(p->'items') = 0 then
    raise exception 'La venta no tiene productos';
  end if;
  if v_tipo not in ('CONTADO', 'CREDITO', 'CUOTAS') then
    raise exception 'Tipo de pago no válido';
  end if;

  v_cli := public._resolver_cliente(v_neg, p);
  select es_consumidor_final into v_cli_cf from public.clientes where id = v_cli;

  -- Cuotas: recargo porcentual según el plan
  if v_tipo = 'CUOTAS' then
    if not coalesce((v_neg_row.modulos->>'cuotas')::boolean, false) then
      raise exception 'El pago en cuotas no está habilitado';
    end if;
    select * into v_plan from public.planes_cuotas
    where id = (p->>'plan_cuotas_id')::uuid and negocio_id = v_neg and activo;
    if not found then raise exception 'Plan de cuotas no válido'; end if;
    v_recargo := v_plan.recargo_pct;
  end if;

  -- Revisión previa de precios: ¿hace falta permiso o autorización?
  for e in select * from jsonb_array_elements(p->'items') loop
    select * into pr from public.productos where id = (e->>'producto_id')::uuid and negocio_id = v_neg;
    if not found then raise exception 'Producto no encontrado'; end if;
    v_precio := coalesce(nullif(e->>'precio', '')::numeric, pr.precio_venta);
    if v_precio < 0 then raise exception 'Precio no válido para "%"', pr.nombre; end if;
    if not v_de_cotizacion then
      if v_precio <> pr.precio_venta then v_necesita_cambio := true; end if;
      if v_precio = 0 or (pr.precio_minimo is not null and v_precio < pr.precio_minimo) then
        v_necesita_bajo := true;
      end if;
    end if;
  end loop;
  if v_necesita_bajo then
    v_autorizado_por := public._permiso_o_autorizacion('ventas.precio_bajo_minimo', v_autoriz, 'venta_precio');
  elsif v_necesita_cambio then
    v_autorizado_por := public._permiso_o_autorizacion('ventas.modificar_precio', v_autoriz, 'venta_precio');
  end if;

  v_folio := public.siguiente_folio(v_neg, 'venta', 'V');
  insert into public.ventas (negocio_id, sucursal_id, folio, cliente_id, fecha, tipo_pago, metodo_pago,
                             plan_cuotas_id, cuotas, recargo_pct, notas, usuario_id, autorizado_por,
                             id_local, hecha_sin_conexion)
  values (v_neg, v_suc, v_folio, v_cli, now(), v_tipo, nullif(p->>'metodo_pago', ''),
          v_plan.id, v_plan.cuotas, v_recargo, p->>'notas', auth.uid(),
          case when v_autorizado_por <> auth.uid() then v_autorizado_por end,
          v_id_local, v_offline)
  returning id into v_id;

  for e in select * from jsonb_array_elements(p->'items') loop
    select * into pr from public.productos where id = (e->>'producto_id')::uuid;
    v_cant := (e->>'cantidad')::numeric;
    if v_cant is null or v_cant <= 0 then
      raise exception 'Cantidad no válida para "%"', pr.nombre;
    end if;
    if not pr.activo then raise exception 'El producto "%" está inactivo', pr.nombre; end if;
    v_precio := coalesce(nullif(e->>'precio', '')::numeric, pr.precio_venta);
    v_final  := round(v_precio * (1 + v_recargo / 100), 2);

    insert into public.venta_detalle (venta_id, negocio_id, producto_id, descripcion, cantidad,
                                      precio_lista, precio_unitario, precio_final, subtotal, costo_unitario)
    values (v_id, v_neg, pr.id, pr.nombre, v_cant, pr.precio_venta, v_precio, v_final,
            round(v_cant * v_final, 2), pr.costo_promedio);

    perform public._mover_stock(v_neg, v_suc, pr.id, -v_cant, 'VENTA', 'venta', v_id, v_folio,
                                pr.costo_promedio);
    v_subtotal := v_subtotal + round(v_cant * v_precio, 2);
    v_total    := v_total + round(v_cant * v_final, 2);
  end loop;

  -- Crédito: cuenta del cliente, límite y vencimiento
  if v_tipo = 'CREDITO' then
    if not coalesce((v_neg_row.modulos->>'credito')::boolean, false) then
      raise exception 'Las ventas al crédito no están habilitadas';
    end if;
    if not v_de_cotizacion then
      perform public.exigir_permiso('credito.vender');
    end if;
    if v_cli_cf then
      raise exception 'Para vender al crédito selecciona un cliente (no Consumidor final)';
    end if;
    select * into v_cuenta from public.cuentas_credito
    where negocio_id = v_neg and cliente_id = v_cli for update;
    if not found then
      -- Como el sistema anterior: para vender al crédito la cuenta ya debe existir
      -- (se abre en Cuentas Crédito con su límite). No se crea automáticamente.
      raise exception 'El cliente % no tiene cuenta de crédito. Ábrela primero en Cuentas Crédito con su límite.',
        (select nombre from public.clientes where id = v_cli);
    end if;
    if v_cuenta.estado <> 'ACTIVA' then
      raise exception 'La cuenta de crédito del cliente está %', lower(v_cuenta.estado);
    end if;
    if v_cuenta.limite is not null and v_cuenta.saldo + v_total > v_cuenta.limite then
      -- Exceder el límite: con permiso propio, con la autorización que ya dio un encargado
      -- en esta misma venta (p. ej. por un cambio de precio) o con una nueva autorización.
      if public.tengo_permiso('credito.exceder_limite') then
        v_excede_por := auth.uid();
      elsif v_autorizado_por is not null and v_autorizado_por <> auth.uid() then
        v_excede_por := v_autorizado_por;   -- el pase de esta venta ya lo dio un encargado
      elsif v_autoriz is not null then
        v_excede_por := public._permiso_o_autorizacion('credito.exceder_limite', v_autoriz, 'venta_precio');
      else
        raise exception 'La venta excede el límite de crédito (límite %, saldo %, disponible %, venta %) (credito.exceder_limite)',
          v_cuenta.limite, v_cuenta.saldo, greatest(v_cuenta.limite - v_cuenta.saldo, 0), v_total
          using errcode = '42501', hint = 'requiere_autorizacion';
      end if;
      update public.ventas set autorizado_por = coalesce(autorizado_por, case when v_excede_por <> auth.uid() then v_excede_por end)
      where id = v_id;
      perform public.auditar(v_neg, 'credito_limite_excedido', 'ventas', v_id::text,
        jsonb_build_object('folio', v_folio, 'limite', v_cuenta.limite, 'saldo', v_cuenta.saldo,
                           'venta', v_total, 'autorizado_por', v_excede_por));
    end if;
    update public.cuentas_credito set saldo = saldo + v_total where id = v_cuenta.id;
    update public.ventas set cuenta_credito_id = v_cuenta.id, saldo_pendiente = v_total,
                             fecha_vencimiento = current_date + v_cuenta.dias_credito
    where id = v_id;
  end if;

  update public.ventas set subtotal = v_subtotal, recargo = v_total - v_subtotal, total = v_total
  where id = v_id;

  return jsonb_build_object('id', v_id, 'folio', v_folio, 'total', v_total,
                            'subtotal', v_subtotal, 'recargo', v_total - v_subtotal);
end $$;

notify pgrst, 'reload schema';

