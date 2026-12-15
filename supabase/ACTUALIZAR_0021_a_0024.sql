-- =====================================================================
--  ACTUALIZACIÓN 0021 a 0024 — mejoras de seguridad y funciones nuevas
--  Requiere haber ejecutado antes hasta ACTUALIZAR_0020.sql.
--  Supabase → SQL Editor → pega todo → "Run". Una sola vez.
--   0021 · Cierre de sesión por inactividad (30 min por defecto)
--   0022 · Verificación en dos pasos para el superadmin
--   0023 · Corte de caja (permiso nuevo "caja.corte")
--   0024 · Ventas sin conexión (no se duplican al reenviarse)
-- =====================================================================

-- >>>>>>>>>>>>>>>>>>>> 0021_inactividad.sql
-- =====================================================================
--  0021 · Cierre de sesión por inactividad
--  Minutos sin uso antes de cerrar la sesión (0 = nunca). Lo configura el
--  administrador del negocio en Configuración. Por defecto 30 minutos.
-- =====================================================================
alter table public.negocios
  add column if not exists inactividad_min integer not null default 30;

do $$ begin
  alter table public.negocios add constraint negocios_inactividad_rango check (inactividad_min between 0 and 480);
exception when duplicate_object then null;
end $$;

notify pgrst, 'reload schema';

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
