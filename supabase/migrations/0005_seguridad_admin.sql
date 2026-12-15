-- =====================================================================
-- 0005_seguridad_admin.sql — RLS, permisos de ejecución, alta de negocios,
-- catálogos para el navegador y respaldo por negocio.
-- =====================================================================

-- ---------------------------------------------------------------------
-- Protecciones en productos y negocios contra cambios directos por API
-- (las funciones del sistema corren como propietario y no se ven afectadas)
-- ---------------------------------------------------------------------
create or replace function public.tg_productos_proteger()
returns trigger language plpgsql as $$
begin
  if current_user in ('authenticated', 'anon') then
    -- El costo solo lo calculan los ingresos
    if tg_op = 'INSERT' then
      new.costo_promedio := 0; new.ultimo_costo := 0;
    else
      new.costo_promedio := old.costo_promedio; new.ultimo_costo := old.ultimo_costo;
      new.negocio_id := old.negocio_id;
      if new.precio_venta is distinct from old.precio_venta
         and not public.tengo_permiso('productos.precios') then
        raise exception 'No tienes permiso para cambiar precios' using errcode = '42501';
      end if;
    end if;
  end if;
  return new;
end $$;
create trigger productos_proteger before insert or update on public.productos
  for each row execute function public.tg_productos_proteger();

create or replace function public.tg_negocios_proteger()
returns trigger language plpgsql as $$
begin
  if current_user in ('authenticated', 'anon') and not public.es_superadmin() then
    new.codigo := old.codigo;      -- el código va en el enlace/ícono: solo lo cambia el superadmin
    new.activo := old.activo;
    new.id := old.id;
  end if;
  return new;
end $$;
create trigger negocios_proteger before update on public.negocios
  for each row execute function public.tg_negocios_proteger();

-- ---------------------------------------------------------------------
-- ROW LEVEL SECURITY
-- ---------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array[
    'negocios','sucursales','permisos_catalogo','roles','rol_permisos','usuarios','usuario_sucursales',
    'superadmins','secuencias','auditoria','categorias','productos','historial_precios','clientes',
    'proveedores','planes_cuotas','stock','movimientos','traslados','traslado_detalle','autorizaciones',
    'compras','compra_detalle','cuentas_credito','ventas','venta_detalle','abonos','abono_aplicaciones',
    'devoluciones','cotizaciones','cotizacion_detalle']
  loop
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;

-- Lectura general dentro del propio negocio
create policy sel on public.negocios   for select to authenticated using (id = public.mi_negocio() or public.es_superadmin());
create policy upd on public.negocios   for update to authenticated
  using ((id = public.mi_negocio() and public.tengo_permiso('config.editar')) or public.es_superadmin())
  with check ((id = public.mi_negocio() and public.tengo_permiso('config.editar')) or public.es_superadmin());

create policy sel on public.permisos_catalogo for select to authenticated using (true);

create policy sel on public.sucursales for select to authenticated using (negocio_id = public.mi_negocio());
create policy ins on public.sucursales for insert to authenticated
  with check (negocio_id = public.mi_negocio() and public.tengo_permiso('config.editar'));
create policy upd on public.sucursales for update to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('config.editar'))
  with check (negocio_id = public.mi_negocio());

create policy sel on public.roles for select to authenticated using (negocio_id = public.mi_negocio());
create policy ins on public.roles for insert to authenticated
  with check (negocio_id = public.mi_negocio() and public.tengo_permiso('usuarios.gestionar'));
create policy upd on public.roles for update to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('usuarios.gestionar'))
  with check (negocio_id = public.mi_negocio());
create policy del on public.roles for delete to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('usuarios.gestionar') and not es_admin);

create policy sel on public.rol_permisos for select to authenticated using (negocio_id = public.mi_negocio());
create policy ins on public.rol_permisos for insert to authenticated
  with check (negocio_id = public.mi_negocio() and public.tengo_permiso('usuarios.gestionar')
              and exists (select 1 from public.roles r where r.id = rol_id and r.negocio_id = public.mi_negocio()));
create policy del on public.rol_permisos for delete to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('usuarios.gestionar'));

create policy sel on public.usuarios for select to authenticated using (negocio_id = public.mi_negocio());
create policy upd on public.usuarios for update to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('usuarios.gestionar'))
  with check (negocio_id = public.mi_negocio()
              and exists (select 1 from public.roles r where r.id = rol_id and r.negocio_id = public.mi_negocio()));
-- (crear usuarios y cambiar contraseñas: Edge Function "usuarios", con la llave de servicio)

create policy sel on public.usuario_sucursales for select to authenticated using (negocio_id = public.mi_negocio());
create policy ins on public.usuario_sucursales for insert to authenticated
  with check (negocio_id = public.mi_negocio() and public.tengo_permiso('usuarios.gestionar'));
create policy del on public.usuario_sucursales for delete to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('usuarios.gestionar'));

create policy sel on public.superadmins for select to authenticated using (user_id = auth.uid());

create policy sel on public.secuencias for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('config.editar'));
create policy sel on public.auditoria for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('config.editar'));

-- Catálogos
create policy sel on public.categorias for select to authenticated using (negocio_id = public.mi_negocio());
create policy ins on public.categorias for insert to authenticated
  with check (negocio_id = public.mi_negocio() and public.tengo_permiso('productos.editar'));
create policy upd on public.categorias for update to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('productos.editar'))
  with check (negocio_id = public.mi_negocio());

-- Productos: lectura directa solo para quien edita o ve costos;
-- los demás usan catalogo_productos(), que no incluye costos.
create policy sel on public.productos for select to authenticated
  using (negocio_id = public.mi_negocio()
         and (public.tengo_permiso('productos.editar') or public.tengo_permiso('inventario.ver_costos')));
create policy ins on public.productos for insert to authenticated
  with check (negocio_id = public.mi_negocio() and public.tengo_permiso('productos.editar'));
create policy upd on public.productos for update to authenticated
  using (negocio_id = public.mi_negocio()
         and (public.tengo_permiso('productos.editar') or public.tengo_permiso('productos.precios')))
  with check (negocio_id = public.mi_negocio());

create policy sel on public.historial_precios for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('productos.ver'));

create policy sel on public.clientes for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('clientes.ver'));
create policy ins on public.clientes for insert to authenticated
  with check (negocio_id = public.mi_negocio() and public.tengo_permiso('clientes.editar') and not es_consumidor_final);
create policy upd on public.clientes for update to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('clientes.editar'))
  with check (negocio_id = public.mi_negocio());

create policy sel on public.proveedores for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('proveedores.ver'));
create policy ins on public.proveedores for insert to authenticated
  with check (negocio_id = public.mi_negocio() and public.tengo_permiso('proveedores.editar'));
create policy upd on public.proveedores for update to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('proveedores.editar'))
  with check (negocio_id = public.mi_negocio());

create policy sel on public.planes_cuotas for select to authenticated using (negocio_id = public.mi_negocio());
create policy ins on public.planes_cuotas for insert to authenticated
  with check (negocio_id = public.mi_negocio() and public.tengo_permiso('config.editar'));
create policy upd on public.planes_cuotas for update to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('config.editar'))
  with check (negocio_id = public.mi_negocio());
create policy del on public.planes_cuotas for delete to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('config.editar'));

-- Operaciones: SOLO lectura directa. Toda escritura pasa por funciones.
create policy sel on public.stock for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('inventario.ver'));
create policy sel on public.movimientos for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('inventario.ver'));
create policy sel on public.traslados for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('inventario.ver'));
create policy sel on public.traslado_detalle for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('inventario.ver'));
create policy sel on public.compras for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('compras.ver'));
create policy sel on public.compra_detalle for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('compras.ver'));
create policy sel on public.ventas for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('ventas.ver'));
create policy sel on public.venta_detalle for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('ventas.ver'));
create policy sel on public.devoluciones for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('ventas.ver'));
create policy sel on public.cuentas_credito for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('credito.ver'));
create policy sel on public.abonos for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('credito.ver'));
create policy sel on public.abono_aplicaciones for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('credito.ver'));
create policy sel on public.cotizaciones for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('cotizaciones.ver'));
create policy sel on public.cotizacion_detalle for select to authenticated
  using (negocio_id = public.mi_negocio() and public.tengo_permiso('cotizaciones.ver'));
-- autorizaciones: sin políticas → nadie la lee directamente

-- ---------------------------------------------------------------------
-- Catálogos para el navegador (autocompletado instantáneo).
-- El navegador guarda el catálogo y solo pide lo modificado desde p_desde,
-- así casi no se consume tráfico (egress) de Supabase.
-- ---------------------------------------------------------------------
create or replace function public.catalogo_productos(p_desde timestamptz default null)
returns table (id uuid, codigo text, codigo_barras text, nombre text, marca text, categoria_id uuid,
               precio_venta numeric, precio_minimo numeric, stock_minimo numeric, activo boolean,
               updated_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('productos.ver');
begin
  return query
  select p.id, p.codigo, p.codigo_barras, p.nombre, p.marca, p.categoria_id, p.precio_venta,
         p.precio_minimo, p.stock_minimo, p.activo, p.updated_at
  from public.productos p
  where p.negocio_id = v_neg and (p_desde is null or p.updated_at > p_desde)
  order by p.updated_at;
end $$;

create or replace function public.catalogo_clientes(p_desde timestamptz default null)
returns table (id uuid, codigo text, nombre text, nit text, telefono text, email text, direccion text,
               es_consumidor_final boolean, activo boolean, updated_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('clientes.ver');
begin
  return query
  select c.id, c.codigo, c.nombre, c.nit, c.telefono, c.email, c.direccion, c.es_consumidor_final,
         c.activo, c.updated_at
  from public.clientes c
  where c.negocio_id = v_neg and (p_desde is null or c.updated_at > p_desde)
  order by c.updated_at;
end $$;

-- Existencias de una sucursal (para mostrar stock en el autocompletado)
create or replace function public.stock_sucursal(p_sucursal uuid)
returns table (producto_id uuid, cantidad numeric)
language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.exigir_permiso('productos.ver');
begin
  return query
  select s.producto_id, s.cantidad from public.stock s
  where s.negocio_id = v_neg and s.sucursal_id = p_sucursal;
end $$;

-- ---------------------------------------------------------------------
-- Alta de negocio (solo superadmin): crea el negocio, su sucursal
-- principal y los roles por defecto con sus permisos.
-- El usuario administrador se crea después con la Edge Function "usuarios".
-- ---------------------------------------------------------------------
create or replace function public._crear_rol(p_negocio uuid, p_nombre text, p_admin boolean, p_permisos text[])
returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  insert into public.roles (negocio_id, nombre, es_admin) values (p_negocio, p_nombre, p_admin)
  returning id into v;
  insert into public.rol_permisos (rol_id, permiso, negocio_id)
  select v, unnest(p_permisos), p_negocio;
  return v;
end $$;

create or replace function public.crear_negocio(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_neg uuid;
  v_suc uuid;
  v_admin uuid;
begin
  if not public.es_superadmin() then
    raise exception 'Solo el administrador de la plataforma puede crear negocios' using errcode = '42501';
  end if;
  insert into public.negocios (codigo, nombre, nombre_comercial, nit, direccion, telefono, color_primario, logo_url)
  values (lower(trim(p->>'codigo')), p->>'nombre', p->>'nombre_comercial', p->>'nit', p->>'direccion',
          p->>'telefono', coalesce(p->>'color_primario', '#2563eb'), p->>'logo_url')
  returning id into v_neg;

  insert into public.sucursales (negocio_id, nombre, direccion, es_principal)
  values (v_neg, coalesce(p->>'sucursal', 'Principal'), p->>'direccion', true)
  returning id into v_suc;

  v_admin := public._crear_rol(v_neg, 'Administrador', true, '{}');
  perform public._crear_rol(v_neg, 'Gerente', false, array(
    select clave from public.permisos_catalogo
    where clave not in ('usuarios.gestionar', 'config.editar', 'config.respaldo')));
  perform public._crear_rol(v_neg, 'Vendedor', false, array[
    'ventas.ver','ventas.crear','cotizaciones.ver','cotizaciones.crear','cotizaciones.convertir',
    'productos.ver','clientes.ver','clientes.editar','inventario.ver','credito.ver','envios.ver','envios.gestionar']);
  perform public._crear_rol(v_neg, 'Cajero', false, array[
    'ventas.ver','ventas.crear','productos.ver','clientes.ver','clientes.editar','inventario.ver',
    'credito.ver','credito.abonar','cotizaciones.ver','cotizaciones.convertir']);
  perform public._crear_rol(v_neg, 'Bodega', false, array[
    'compras.ver','compras.crear','inventario.ver','inventario.ajustar','inventario.trasladar',
    'productos.ver','productos.editar','proveedores.ver','proveedores.editar']);
  perform public._crear_rol(v_neg, 'Repartidor', false, array['envios.ver','envios.entregar']);

  perform public._consumidor_final(v_neg);
  return jsonb_build_object('negocio_id', v_neg, 'sucursal_id', v_suc, 'rol_admin_id', v_admin);
end $$;

-- ---------------------------------------------------------------------
-- Respaldo de UN negocio: devuelve únicamente sus datos.
-- (El administrador lo descarga desde Configuración; también lo usa el
--  respaldo programado.) No incluye contraseñas.
-- ---------------------------------------------------------------------
create or replace function public.exportar_negocio()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_neg  uuid := public.exigir_permiso('config.respaldo');
  v_res  jsonb;
  v_tab  jsonb;
  t      text;
begin
  v_res := jsonb_build_object(
    'version', 1, 'generado', now(),
    'negocio', (select to_jsonb(n) - 'fel_config' from public.negocios n where n.id = v_neg));
  foreach t in array array[
    'sucursales','roles','rol_permisos','usuarios','usuario_sucursales','secuencias','categorias',
    'productos','historial_precios','clientes','proveedores','planes_cuotas','stock','movimientos',
    'traslados','traslado_detalle','compras','compra_detalle','cuentas_credito','ventas','venta_detalle',
    'abonos','abono_aplicaciones','devoluciones','cotizaciones','cotizacion_detalle','auditoria']
  loop
    execute format('select coalesce(jsonb_agg(to_jsonb(x)), ''[]''::jsonb) from public.%I x where x.negocio_id = $1', t)
      into v_tab using v_neg;
    v_res := v_res || jsonb_build_object(t, v_tab);
  end loop;
  perform public.auditar(v_neg, 'exportar_negocio', null, null, null);
  return v_res;
end $$;

-- ---------------------------------------------------------------------
-- Permisos de ejecución: las funciones internas (con "_") y las de
-- infraestructura no se pueden llamar desde la API.
-- ---------------------------------------------------------------------
revoke execute on all functions in schema public from public, anon;
grant  execute on all functions in schema public to authenticated;

revoke execute on function public._mover_stock(uuid,uuid,uuid,numeric,text,text,uuid,text,numeric,text,boolean) from authenticated;
revoke execute on function public._permiso_o_autorizacion(text,uuid,text) from authenticated;
revoke execute on function public._consumidor_final(uuid) from authenticated;
revoke execute on function public._resolver_cliente(uuid,jsonb) from authenticated;
revoke execute on function public._crear_rol(uuid,text,boolean,text[]) from authenticated;
revoke execute on function public.siguiente_folio(uuid,text,text,int) from authenticated;
revoke execute on function public.auditar(uuid,text,text,text,jsonb) from authenticated;

-- La pantalla de inicio de sesión (sin sesión) solo puede ver nombre/logo del negocio
grant execute on function public.negocio_publico(text) to anon;
grant execute on function public.normalizar(text) to anon;

-- Las tablas no se exponen al rol anónimo
revoke all on all tables in schema public from anon;

-- ---------------------------------------------------------------------
-- Solo un administrador puede dar el rol de Administrador (evita que alguien
-- con permiso de gestionar usuarios se suba a sí mismo los privilegios).
-- ---------------------------------------------------------------------
create or replace function public.tg_usuarios_proteger()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if current_user in ('authenticated', 'anon') then
    new.id := old.id;
    new.negocio_id := old.negocio_id;
    new.usuario := old.usuario;
    if new.rol_id is distinct from old.rol_id
       and (select es_admin from public.roles where id = new.rol_id)
       and not exists (select 1 from public.usuarios u join public.roles r on r.id = u.rol_id
                       where u.id = auth.uid() and r.es_admin) then
      raise exception 'Solo un administrador puede asignar el rol de Administrador' using errcode = '42501';
    end if;
    if old.id = auth.uid() and (new.activo is distinct from old.activo or new.rol_id is distinct from old.rol_id) then
      raise exception 'No puedes cambiar tu propio rol ni desactivarte' using errcode = '42501';
    end if;
  end if;
  return new;
end $$;
create trigger usuarios_proteger before update on public.usuarios
  for each row execute function public.tg_usuarios_proteger();
revoke execute on function public.tg_usuarios_proteger() from authenticated;
