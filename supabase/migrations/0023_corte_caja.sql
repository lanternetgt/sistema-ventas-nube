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
