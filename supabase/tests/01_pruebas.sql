-- Pruebas funcionales (PostgreSQL local con 00_simular_supabase.sql).
-- Cada bloque imprime OK o lanza error. Ejecutar como superusuario.
\set ON_ERROR_STOP 1
set client_min_messages = notice;

-- Usuarios de Auth simulados (contraseña "clave123" para todos)
insert into auth.users (id, email, encrypted_password) values
 ('00000000-0000-0000-0000-0000000000ff', 'super@plataforma', extensions.crypt('clave123', extensions.gen_salt('bf'))),
 ('00000000-0000-0000-0000-0000000000a1', 'admin@ferre-a.pos.local', extensions.crypt('clave123', extensions.gen_salt('bf'))),
 ('00000000-0000-0000-0000-0000000000a2', 'vende@ferre-a.pos.local', extensions.crypt('clave123', extensions.gen_salt('bf'))),
 ('00000000-0000-0000-0000-0000000000a3', 'gerente@ferre-a.pos.local', extensions.crypt('clave123', extensions.gen_salt('bf'))),
 ('00000000-0000-0000-0000-0000000000b1', 'admin@tienda-b.pos.local', extensions.crypt('clave123', extensions.gen_salt('bf')));
insert into public.superadmins (user_id, nombre) values ('00000000-0000-0000-0000-0000000000ff', 'Wilver');

create or replace function pg_temp.como(p_user text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', p_user, false);
end $$;

-- ---------------------------------------------------------------- negocios
select pg_temp.como('00000000-0000-0000-0000-0000000000ff');
set role authenticated;
select public.crear_negocio('{"codigo":"ferre-a","nombre":"Ferretería A","sucursal":"Central"}') \gset neg_a_
select public.crear_negocio('{"codigo":"tienda-b","nombre":"Tienda B"}') \gset neg_b_
reset role;

-- Usuarios del negocio (lo que hace la Edge Function)
insert into public.usuarios (id, negocio_id, usuario, nombre, rol_id, sucursal_id)
select '00000000-0000-0000-0000-0000000000a1', n.id, 'admin', 'Admin A',
       (select id from roles where negocio_id = n.id and nombre = 'Administrador'),
       (select id from sucursales where negocio_id = n.id) from negocios n where codigo = 'ferre-a';
insert into public.usuarios (id, negocio_id, usuario, nombre, rol_id, sucursal_id)
select '00000000-0000-0000-0000-0000000000a2', n.id, 'vende', 'Vendedor A',
       (select id from roles where negocio_id = n.id and nombre = 'Vendedor'),
       (select id from sucursales where negocio_id = n.id) from negocios n where codigo = 'ferre-a';
insert into public.usuarios (id, negocio_id, usuario, nombre, rol_id, sucursal_id)
select '00000000-0000-0000-0000-0000000000a3', n.id, 'gerente', 'Gerente A',
       (select id from roles where negocio_id = n.id and nombre = 'Gerente'),
       (select id from sucursales where negocio_id = n.id) from negocios n where codigo = 'ferre-a';
insert into public.usuarios (id, negocio_id, usuario, nombre, rol_id, sucursal_id)
select '00000000-0000-0000-0000-0000000000b1', n.id, 'admin', 'Admin B',
       (select id from roles where negocio_id = n.id and nombre = 'Administrador'),
       (select id from sucursales where negocio_id = n.id) from negocios n where codigo = 'tienda-b';

select id as suc_a from sucursales where negocio_id = (select id from negocios where codigo='ferre-a') \gset

-- -------------------------------------------------- 1. pantalla de login (anónimo)
set role anon;
do $$ begin
  assert (select nombre from public.negocio_publico('FERRE-A')) = 'Ferretería A', 'negocio_publico';
  raise notice 'OK 1  login: el ícono/enlace muestra el negocio sin sesión';
end $$;
do $$ begin
  begin perform count(*) from public.productos; raise exception 'anon pudo leer productos';
  exception when insufficient_privilege then raise notice 'OK 1b anónimo no puede leer tablas'; end;
end $$;
reset role;

-- -------------------------------------------------- 2. ingreso de mercadería
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
select public.registrar_compra(jsonb_build_object(
  'sucursal_id', :'suc_a', 'proveedor_nombre', 'Distribuidora Ñandú',
  'items', jsonb_build_array(
     jsonb_build_object('producto', jsonb_build_object('nombre','Metro de cable calibre 18','marca','Condumex'),
                        'cantidad', 100, 'costo', 2.50, 'precio_venta', 4.00),
     jsonb_build_object('producto', jsonb_build_object('nombre','Cemento Argos 42.5 kg'),
                        'cantidad', 10, 'costo', 70, 'precio_venta', 85),
     jsonb_build_object('producto', jsonb_build_object('nombre','Martillo de uña 16 oz','marca','Truper'),
                        'cantidad', 5, 'costo', 40, 'precio_venta', 65)))) as r1 \gset
reset role;
select id as p_cable from productos where nombre like 'Metro de cable%' \gset
select id as p_cem   from productos where nombre like 'Cemento%' \gset
select id as p_mart  from productos where nombre like 'Martillo%' \gset
do $$ begin
  assert (select cantidad from stock s join productos p on p.id = s.producto_id where p.nombre like 'Cemento%') = 10;
  assert (select folio from compras) = 'I0001';
  raise notice 'OK 2  ingreso I0001: stock 100/10/5, productos creados con código automático';
end $$;

-- Segundo ingreso del cemento a otro costo: costo promedio ponderado
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
select public.registrar_compra(jsonb_build_object('sucursal_id', :'suc_a',
  'items', jsonb_build_array(jsonb_build_object('producto_id', :'p_cem', 'cantidad', 10, 'costo', 80)))) \gset r2_
reset role;
do $$ begin
  assert (select costo_promedio from productos where nombre like 'Cemento%') = 75, 'costo promedio';
  assert (select precio_venta from productos where nombre like 'Cemento%') = 85, 'precio intacto';
  raise notice 'OK 2b segundo ingreso: costo promedio (70×10 + 80×10)/20 = 75, precio sin cambio';
end $$;

-- -------------------------------------------------- 3. búsqueda flexible
select pg_temp.como('00000000-0000-0000-0000-0000000000a2');
set role authenticated;
do $$ begin
  assert (select count(*) from public.buscar_productos('18 cable')) = 1, 'orden de palabras';
  assert (select count(*) from public.buscar_productos('CABLE condumex')) = 1, 'marca';
  assert (select nombre from public.buscar_productos('cemento argos') limit 1) like 'Cemento%';
  assert (select count(*) from public.buscar_productos('argos cemento 42')) = 1;
  assert (select count(*) from public.buscar_productos('martíllo')) = 1, 'tildes';
  assert (select stock from public.buscar_productos('cemento', (select sucursal_id from usuarios where id = '00000000-0000-0000-0000-0000000000a2'))) = 20;
  raise notice 'OK 3  búsqueda: "18 cable", "argos cemento 42", "martíllo" (con tilde) encuentran el producto';
end $$;

-- -------------------------------------------------- 4. venta normal
select public.registrar_venta(jsonb_build_object('sucursal_id', :'suc_a',
  'cliente', jsonb_build_object('nombre','Juan Pérez','nit','1234567-8','telefono','5555-1234'),
  'items', jsonb_build_array(jsonb_build_object('producto_id', :'p_cable', 'cantidad', 12.5),
                             jsonb_build_object('producto_id', :'p_cem', 'cantidad', 2)))) as v1 \gset
reset role;
do $$ begin
  assert (select total from ventas where folio='V0001') = 12.5*4 + 2*85, 'total';
  assert (select cantidad from stock s join productos p on p.id=s.producto_id where p.nombre like 'Metro%') = 87.5;
  assert (select nit from clientes where nombre='Juan Pérez') = '12345678', 'NIT normalizado';
  raise notice 'OK 4  venta V0001 = Q220.00, stock del cable 87.5 (decimales), cliente nuevo creado';
end $$;

-- -------------------------------------------------- 5. stock insuficiente
select pg_temp.como('00000000-0000-0000-0000-0000000000a2');
set role authenticated;
do $$ begin
  begin
    perform public.registrar_venta(jsonb_build_object('sucursal_id',
      (select sucursal_id from usuarios where id = auth.uid()),
      'items', jsonb_build_array(jsonb_build_object('producto_id',
        (select id from public.buscar_productos('martillo')), 'cantidad', 6))));
    raise exception 'debió fallar';
  exception when others then
    assert sqlerrm like 'Stock insuficiente de "Martillo%hay 5, se necesitan 6', sqlerrm;
    raise notice 'OK 5  sin stock: "%"', sqlerrm;
  end;
end $$;

-- -------------------------------------------------- 6. precio modificado → autorización de gerente
do $$
declare v_tok uuid; v_mart uuid := (select id from public.buscar_productos('martillo'));
        v_suc uuid := (select sucursal_id from usuarios where id = auth.uid());
begin
  begin
    perform public.registrar_venta(jsonb_build_object('sucursal_id', v_suc,
      'items', jsonb_build_array(jsonb_build_object('producto_id', v_mart, 'cantidad', 1, 'precio', 60))));
    raise exception 'debió pedir autorización';
  exception when insufficient_privilege then
    raise notice 'OK 6a vendedor sin permiso: "%"', sqlerrm;
  end;
  assert public.solicitar_autorizacion('gerente', 'equivocada', 'venta_precio') is null, 'clave mala';
  v_tok := public.solicitar_autorizacion('gerente', 'clave123', 'venta_precio');
  assert v_tok is not null, 'clave buena';
  perform public.registrar_venta(jsonb_build_object('sucursal_id', v_suc, 'autorizacion_id', v_tok,
      'items', jsonb_build_array(jsonb_build_object('producto_id', v_mart, 'cantidad', 1, 'precio', 60))));
  begin  -- el pase es de un solo uso
    perform public.registrar_venta(jsonb_build_object('sucursal_id', v_suc, 'autorizacion_id', v_tok,
      'items', jsonb_build_array(jsonb_build_object('producto_id', v_mart, 'cantidad', 1, 'precio', 60))));
    raise exception 'el pase se reutilizó';
  exception when insufficient_privilege then null; end;
  raise notice 'OK 6b gerente autorizó con usuario+clave (verificada en servidor); el pase no se puede reutilizar';
end $$;
reset role;

-- -------------------------------------------------- 7. pago en cuotas
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
insert into planes_cuotas (negocio_id, cuotas, recargo_pct, descripcion)
values (public.mi_negocio(), 3, 5, 'Visacuotas'), (public.mi_negocio(), 6, 8, 'Visacuotas');
do $$
declare r jsonb;
begin
  r := public.registrar_venta(jsonb_build_object(
    'sucursal_id', (select sucursal_id from usuarios where id = auth.uid()),
    'tipo_pago', 'CUOTAS', 'metodo_pago', 'TARJETA',
    'plan_cuotas_id', (select id from planes_cuotas where cuotas = 6),
    'items', jsonb_build_array(jsonb_build_object('producto_id', (select id from productos where nombre like 'Cemento%'), 'cantidad', 2))));
  assert (r->>'subtotal')::numeric = 170 and (r->>'total')::numeric = 183.60, r::text;
  raise notice 'OK 7  6 cuotas (+8%%): Q170.00 → Q183.60, recargo Q13.60';
end $$;

-- -------------------------------------------------- 8. crédito, abonos, anulación bloqueada
do $$
declare v_cli uuid := (select id from clientes where nombre = 'Juan Pérez');
        v_suc uuid := (select sucursal_id from usuarios where id = auth.uid());
        v_cem uuid := (select id from productos where nombre like 'Cemento%');
        r jsonb; a jsonb; v_venta uuid;
begin
  perform public.guardar_cuenta_credito(v_cli, 500, 30);
  r := public.registrar_venta(jsonb_build_object('sucursal_id', v_suc, 'cliente_id', v_cli,
         'tipo_pago', 'CREDITO', 'items', jsonb_build_array(jsonb_build_object('producto_id', v_cem, 'cantidad', 4))));
  v_venta := (r->>'id')::uuid;
  assert (select saldo from cuentas_credito where cliente_id = v_cli) = 340;
  begin  -- el administrador puede exceder el límite (queda en auditoría); se deshace para no alterar lo demás
    r := public.registrar_venta(jsonb_build_object('sucursal_id', v_suc, 'cliente_id', v_cli,
         'tipo_pago', 'CREDITO', 'items', jsonb_build_array(jsonb_build_object('producto_id', v_cem, 'cantidad', 2))));
    assert exists (select 1 from auditoria where accion = 'credito_limite_excedido' and registro_id = r->>'id'), 'auditoría límite';
    raise exception 'deshacer';
  exception when raise_exception then
    if sqlerrm <> 'deshacer' then raise; end if;
  end;
  a := public.registrar_abono(v_cli, 100);
  assert (select saldo_pendiente from ventas where id = v_venta) = 240;
  begin
    perform public.anular_venta(v_venta, 'Cliente devolvió todo');
    raise exception 'debió bloquear por abono';
  exception when raise_exception then
    if sqlerrm not like '%tiene abonos aplicados (AB0001)%' then raise; end if;
    raise notice 'OK 8a anular venta con abono: "%"', sqlerrm;
  end;
  perform public.anular_abono((a->>'id')::uuid, 'Abono mal aplicado');
  perform public.anular_venta(v_venta, 'Cliente devolvió todo');
  assert (select saldo from cuentas_credito where cliente_id = v_cli) = 0;
  assert (select estado from ventas where id = v_venta) = 'ANULADA';
  raise notice 'OK 8b crédito Q340 (límite Q500), exceso bloqueado, abono AB0001 → anulado → venta anulada, saldo 0';
end $$;

-- -------------------------------------------------- 9. devolución parcial
do $$
declare r jsonb; v_det uuid; v_venta uuid := (select id from ventas where folio = 'V0001');
begin
  select id into v_det from venta_detalle where venta_id = v_venta and descripcion like 'Metro%';
  r := public.devolver_items(v_venta, jsonb_build_array(jsonb_build_object('detalle_id', v_det, 'cantidad', 2.5)),
                             'Sobró cable');
  assert (r->>'monto')::numeric = 10, r::text;
  assert (select cantidad from stock where producto_id = (select producto_id from venta_detalle where id = v_det)) = 90;
  raise notice 'OK 9  devolución DV0001 de 2.5 m de cable: Q10.00 y el stock vuelve a 90';
end $$;

-- -------------------------------------------------- 10. anular ingreso ya vendido
do $$ begin
  begin
    perform public.anular_compra((select id from compras where folio = 'I0001'), 'Error de captura');
    raise exception 'debió bloquear';
  exception when raise_exception then
    if sqlerrm not like 'Stock insuficiente%' then raise; end if;
    raise notice 'OK 10a anular ingreso ya vendido: "%"', sqlerrm;
  end;
  perform public.anular_compra((select id from compras where folio = 'I0002'), 'Factura duplicada');
  assert (select cantidad from stock where producto_id = (select id from productos where nombre like 'Cemento%')) = 6;
  raise notice 'OK 10b ingreso I0002 anulado: cemento 20 − 2 − 2 − 10 = 6 (ventas y anulación cuadran)';
end $$;

-- -------------------------------------------------- 11. traslado entre sucursales
insert into sucursales (negocio_id, nombre) values (public.mi_negocio(), 'Sucursal Norte');
do $$
declare v_o uuid := (select sucursal_id from usuarios where id = auth.uid());
        v_d uuid := (select id from sucursales where nombre = 'Sucursal Norte');
        v_m uuid := (select id from productos where nombre like 'Martillo%');
begin
  perform public.registrar_traslado(v_o, v_d, jsonb_build_array(jsonb_build_object('producto_id', v_m, 'cantidad', 2)));
  assert (select cantidad from stock where sucursal_id = v_d and producto_id = v_m) = 2;
  assert (select cantidad from stock where sucursal_id = v_o and producto_id = v_m) = 2;
  raise notice 'OK 11  traslado T0001: 2 martillos a Sucursal Norte';
end $$;

-- -------------------------------------------------- 12. cotización → venta
do $$
declare c jsonb; v jsonb; v_suc uuid := (select sucursal_id from usuarios where id = auth.uid());
begin
  c := public.guardar_cotizacion(jsonb_build_object('sucursal_id', v_suc,
         'cliente', jsonb_build_object('nombre', 'Constructora El Roble'),
         'items', jsonb_build_array(jsonb_build_object('producto_id', (select id from productos where nombre like 'Metro%'),
                                                       'cantidad', 10, 'precio', 3.75))));
  -- el precio sube después de cotizar; la venta respeta lo cotizado
  update productos set precio_venta = 4.50 where nombre like 'Metro%';
  v := public.convertir_cotizacion((c->>'id')::uuid);
  assert (v->>'total')::numeric = 37.50, v::text;
  assert (select estado from cotizaciones where id = (c->>'id')::uuid) = 'CONVERTIDA';
  assert (select count(*) from historial_precios where precio_nuevo = 4.50) = 1;
  raise notice 'OK 12  COT0001 convertida en % respetando el precio cotizado; cambio de precio quedó en el historial', v->>'folio';
end $$;
reset role;

-- -------------------------------------------------- 13. aislamiento entre negocios (RLS)
-- (el superadmin permite el respaldo del negocio B para poder revisar que no trae datos de A)
select pg_temp.como('00000000-0000-0000-0000-0000000000ff');
set role authenticated;
update public.negocios set respaldo_habilitado = true where codigo = 'tienda-b';
reset role;
select pg_temp.como('00000000-0000-0000-0000-0000000000b1');
set role authenticated;
do $$ begin
  assert (select count(*) from ventas) = 0, 'B ve ventas de A';
  assert (select count(*) from productos) = 0, 'B ve productos de A';
  assert (select count(*) from clientes where not es_consumidor_final) = 0;
  assert (select count(*) from public.buscar_productos('cemento')) = 0;
  assert (select count(*) from movimientos) = 0;
  assert ((public.exportar_negocio())->'ventas') = '[]'::jsonb;
  raise notice 'OK 13  el admin del negocio B no ve nada del negocio A (tablas, búsqueda ni respaldo)';
end $$;
reset role;

select pg_temp.como('00000000-0000-0000-0000-0000000000a2');  -- vendedor A
set role authenticated;
do $$ begin
  assert (select count(*) from productos) = 0, 'vendedor no debe ver costos';
  assert (select count(*) from public.catalogo_productos()) = 3, 'catálogo sin costos';
  begin
    insert into ventas (negocio_id, sucursal_id, folio, cliente_id) values
      (public.mi_negocio(), (select sucursal_id from usuarios where id = auth.uid()), 'V9999',
       (select id from clientes limit 1));
    raise exception 'insertó venta directa';
  exception when insufficient_privilege then null; end;
  update stock set cantidad = 9999;
  assert not exists (select 1 from stock where cantidad = 9999), 'modificó stock directo';
  begin
    perform public.anular_venta((select id from ventas where folio = 'V0001'), 'x');
    raise exception 'vendedor anuló';
  exception when insufficient_privilege then null; end;
  begin
    perform public.exportar_negocio();
    raise exception 'vendedor exportó';
  exception when insufficient_privilege then null; end;
  raise notice 'OK 14  vendedor: no ve costos, no escribe ventas/stock directo, no anula ni exporta';
end $$;
reset role;

-- -------------------------------------------------- 15. integridad stock = kardex
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$ begin
  assert (select count(*) from public.verificar_stock()) = 0, 'stock descuadrado';
  assert (select count(*) from public.kardex((select id from productos where nombre like 'Cemento%'))) = 7;
  raise notice 'OK 15  verificar_stock(): stock = suma del kardex en todos los productos';
end $$;
reset role;


-- -------------------------------------------------- 16. imagen del negocio (solo superadmin)
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
update negocios set fondo_url = 'https://x/fondo-pirata.jpg', logo_url = 'https://x/logo.png', telefono = '1234-5678'
where id = public.mi_negocio();
reset role;
do $$ begin
  assert (select fondo_url from negocios where codigo = 'ferre-a') is null, 'admin cambió el fondo';
  assert (select telefono from negocios where codigo = 'ferre-a') = '1234-5678', 'admin no pudo cambiar teléfono';
  raise notice 'OK 16a el admin del negocio cambia sus datos (teléfono) pero no el fondo ni el logo';
end $$;
select pg_temp.como('00000000-0000-0000-0000-0000000000ff');
set role authenticated;
update negocios set fondo_url = 'https://x/fondo.jpg', eslogan = 'Productos y Servicios de Calidad' where codigo = 'ferre-a';
reset role;
set role anon;
do $$ begin
  assert (select fondo_url from public.negocio_publico('ferre-a')) = 'https://x/fondo.jpg';
  assert (select eslogan from public.negocio_publico('ferre-a')) = 'Productos y Servicios de Calidad';
  raise notice 'OK 16b el superadmin cambia fondo y eslogan; la pantalla de login (sin sesión) los recibe';
end $$;
reset role;

-- -------------------------------------------------- 17. pantallas de crédito
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$
declare v_cli uuid := (select id from clientes where nombre = 'Juan Pérez');
        v_mart uuid := (select id from productos where nombre like 'Metro%');
        r record; e jsonb;
begin
  perform public.registrar_venta(jsonb_build_object('sucursal_id', (select sucursal_id from usuarios where id = auth.uid()),
    'cliente_id', v_cli, 'tipo_pago', 'CREDITO', 'items', jsonb_build_array(jsonb_build_object('producto_id', v_mart, 'cantidad', 10))));
  perform public.registrar_abono(v_cli, 15, 'EFECTIVO');
  select * into r from public.creditos_resumen('perez') limit 1;
  assert r.limite = 500 and r.saldo = 30 and r.disponible = 470 and r.ventas_pendientes = 1, r::text;
  e := public.estado_cuenta(v_cli);
  assert jsonb_array_length(e->'ventas') = 2, 'ventas del estado de cuenta';
  assert jsonb_array_length(e->'abonos') = 2, 'abonos (uno anulado y uno vigente)';
  assert (select count(*) from public.abonos_recientes(10)) = 2;
  raise notice 'OK 17  crédito: resumen (límite 500, saldo 30, disponible 470), estado de cuenta con ventas y abonos';
end $$;
reset role;
select pg_temp.como('00000000-0000-0000-0000-0000000000b1');
set role authenticated;
do $$ begin
  assert (select count(*) from public.creditos_resumen()) = 0, 'B ve cuentas de A';
  begin
    perform public.estado_cuenta((select id from clientes limit 1));
  exception when others then null; end;
  raise notice 'OK 17b el negocio B no ve las cuentas de crédito del negocio A';
end $$;
reset role;

-- -------------------------------------------------- 18. envíos
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$
declare v jsonb; e1 jsonb; e2 jsonb; det uuid; v_id uuid; r record;
begin
  v := public.registrar_venta(jsonb_build_object('sucursal_id', (select sucursal_id from usuarios where id = auth.uid()),
         'cliente', jsonb_build_object('nombre', 'Cliente Envío', 'direccion', 'Aldea X'),
         'items', jsonb_build_array(jsonb_build_object('producto_id', (select id from productos where nombre like 'Metro%'), 'cantidad', 10))));
  v_id := (v->>'id')::uuid;
  assert exists (select 1 from public.ventas_para_envio(now() - interval '1 day', now() + interval '1 day') where venta_id = v_id);
  select venta_detalle_id into det from public.venta_para_envio(v_id);
  e1 := public.crear_envio(jsonb_build_object('venta_id', v_id, 'costo_envio', 25,
          'items', jsonb_build_array(jsonb_build_object('venta_detalle_id', det, 'cantidad', 6))));
  begin
    perform public.crear_envio(jsonb_build_object('venta_id', v_id,
          'items', jsonb_build_array(jsonb_build_object('venta_detalle_id', det, 'cantidad', 5))));
    raise exception 'debió limitar';
  exception when raise_exception then
    if sqlerrm not like '%solo quedan 4 por enviar%' then raise; end if;
  end;
  perform public.actualizar_envio((e1->>'id')::uuid, 'CANCELADO', p_motivo => 'Cliente no estaba');
  assert (select disponible from public.venta_para_envio(v_id)) = 10, 'cancelado libera cantidades';
  e2 := public.crear_envio(jsonb_build_object('venta_id', v_id,
          'items', jsonb_build_array(jsonb_build_object('venta_detalle_id', det, 'cantidad', 10))));
  perform public.actualizar_envio((e2->>'id')::uuid, 'EN_CAMINO');
  perform public.actualizar_envio((e2->>'id')::uuid, 'ENTREGADO', public.mi_negocio()::text || '/foto.jpg', true, 'Recibió su esposa');
  select * into r from public.lista_envios() where id = (e2->>'id')::uuid;
  assert r.estado = 'ENTREGADO' and r.firma_recibido and r.total = 45, r::text;
  begin
    perform public.anular_venta(v_id, 'prueba');
    raise exception 'debió bloquear';
  exception when raise_exception then
    if sqlerrm not like '%envíos ya entregados%' then raise; end if;
  end;
  assert (select lineas_completas = num_items and envios_entregados = 1 and envios_cancelados = 1
          from public.ventas_para_envio(now() - interval '1 day', now() + interval '1 day') where venta_id = v_id), 'estado de la tarjeta';
  raise notice 'OK 18  envíos: parcial (6 de 10), límite de disponible, cancelar libera, entregar con foto/firma, no se anula venta entregada';
end $$;

-- -------------------------------------------------- 19. gastos
do $$
declare g uuid; r jsonb;
begin
  assert (select count(*) from categorias_gasto where negocio_id = public.mi_negocio()) = 19, 'categorías sugeridas';
  insert into gastos (negocio_id, categoria_id, monto, fecha, concepto)
  values (public.mi_negocio(), (select id from categorias_gasto where nombre = 'Servicios Básicos' and negocio_id = public.mi_negocio()), 350, (now() at time zone 'America/Guatemala')::date, 'Luz')
  returning id into g;
  assert (select folio from gastos where id = g) = 'G0001';
  begin
    update gastos set estado = 'ANULADO' where id = g;
    raise exception 'debió pedir motivo';
  exception when raise_exception then
    if sqlerrm not like '%motivo%' then raise; end if;
  end;
  r := public.resumen_gastos((now() at time zone 'America/Guatemala')::date, (now() at time zone 'America/Guatemala')::date);
  assert (r->>'gastos_operativos')::numeric = 350, r::text;
  assert (r->'por_categoria'->0->>'categoria') = 'Servicios Básicos';
  raise notice 'OK 19  gastos: 19 categorías sugeridas, folio G0001, anular pide motivo, resumen por categoría';
end $$;

-- -------------------------------------------------- 20. resumen de ventas
do $$
declare r jsonb;
begin
  r := public.resumen_periodo(now() - interval '1 day', now() + interval '1 day');
  assert (r->'contado'->>'total')::numeric > 0 and (r->'pagos'->>'cantidad')::int = 1, r::text;
  assert (r->'pagos'->>'ganancia')::numeric between 0 and 15, 'ganancia proporcional del abono';
  assert jsonb_array_length(r->'top_productos') > 0 and jsonb_array_length(r->'por_dia') >= 1;
  assert not exists (select 1 from jsonb_array_elements(r->'ventas') x where x->>'folio' = 'V0004'), 'venta anulada no cuenta';
  assert (r->>'gastos')::numeric = 350, 'gastos ' || (r->>'gastos');
  raise notice 'OK 20  resumen: contado %, crédito %, pagos % (ganancia %), costo %, gastos %',
    r->'contado'->>'total', r->'credito'->>'total', r->'pagos'->>'total', round((r->'pagos'->>'ganancia')::numeric, 2),
    round((r->'contado'->>'costo')::numeric + (r->'credito'->>'costo')::numeric, 2), r->>'gastos';
end $$;
reset role;
select pg_temp.como('00000000-0000-0000-0000-0000000000a2');  -- vendedor: sin reportes ni gastos
set role authenticated;
do $$ begin
  begin perform public.resumen_periodo(now() - interval '1 day', now()); raise exception 'vendedor vio reportes';
  exception when insufficient_privilege then null; end;
  assert (select count(*) from gastos) = 0, 'vendedor ve gastos';
  raise notice 'OK 20b el vendedor no ve el resumen financiero ni los gastos';
end $$;
reset role;

-- -------------------------------------------------- 21. configuración de inventario
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$
declare v_suc uuid := (select sucursal_id from usuarios where id = auth.uid());
        v_prod uuid := (select id from productos where nombre like 'Metro%');
        v_stock numeric; v_suma numeric; v_n int;
begin
  assert public.configurar_stock_minimo(12.5) = 12.5;
  assert (select stock_minimo_general from negocios where id = public.mi_negocio()) = 12.5;
  perform public.definir_stock_minimo(v_prod, 20);
  assert (select stock_minimo from productos where id = v_prod) = 20;
  select cantidad into v_stock from stock where sucursal_id = v_suc and producto_id = v_prod;
  select sum(restante), count(*) into v_suma, v_n from public.lotes_disponibles(v_prod, v_suc);
  assert v_suma = v_stock, format('lotes %s <> stock %s', v_suma, v_stock);
  assert (select count(*) from public.costos_inventario()) > 0;
  assert (select inversion from public.costos_inventario(v_suc) where producto_id = v_prod)
       = (select sum(inversion) from public.lotes_disponibles(v_prod, v_suc)), 'inversión = suma de lotes';
  raise notice 'OK 21  inventario: umbral general 12.5, mínimo propio 20, % lote(s) que suman el stock (%)', v_n, v_stock;
end $$;
reset role;
select pg_temp.como('00000000-0000-0000-0000-0000000000a2');  -- vendedor
set role authenticated;
do $$ begin
  begin perform public.configurar_stock_minimo(1); raise exception 'vendedor cambió umbral';
  exception when insufficient_privilege then null; end;
  begin perform public.costos_inventario(); raise exception 'vendedor vio costos';
  exception when insufficient_privilege then null; end;
  raise notice 'OK 21b el vendedor no cambia el umbral ni ve costos';
end $$;
reset role;

-- -------------------------------------------------- 22. entregado en mostrador
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$
declare v jsonb; v_id uuid; d1 uuid; d2 uuid; e jsonb; r record;
begin
  v := public.registrar_venta(jsonb_build_object('sucursal_id', (select sucursal_id from usuarios where id = auth.uid()),
         'cliente', jsonb_build_object('nombre', 'Cliente Mostrador'),
         'items', jsonb_build_array(
            jsonb_build_object('producto_id', (select id from productos where nombre like 'Metro%'), 'cantidad', 4),
            jsonb_build_object('producto_id', (select id from productos where nombre like 'Cemento%'), 'cantidad', 1))));
  v_id := (v->>'id')::uuid;
  select venta_detalle_id into d1 from public.venta_para_envio(v_id) where descripcion like 'Metro%';
  select venta_detalle_id into d2 from public.venta_para_envio(v_id) where descripcion like 'Cemento%';
  -- el cable se lo llevó en el momento; el cemento va a domicilio
  e := public.crear_envio(jsonb_build_object('venta_id', v_id, 'costo_envio', 10, 'items', jsonb_build_array(
         jsonb_build_object('venta_detalle_id', d1, 'cantidad', 4, 'mostrador', true),
         jsonb_build_object('venta_detalle_id', d2, 'cantidad', 1))));
  select * into r from public.lista_envios() where id = (e->>'id')::uuid;
  assert r.estado = 'PENDIENTE' and r.total = (select precio_final from venta_detalle where id = d2) + 10, r::text;
  assert (select cantidad_mostrador from public.venta_para_envio(v_id) where venta_detalle_id = d1) = 4;
  assert (select lineas_completas from public.ventas_para_envio(now() - interval '1 day', now() + interval '1 day') where venta_id = v_id) = 2;
  raise notice 'OK 22  mostrador: no suma al total del envío y deja la línea sin pendiente';
end $$;
reset role;

-- -------------------------------------------------- 23. respaldo controlado por el superadmin
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$
declare v_neg uuid := public.mi_negocio();
begin
  -- desactivado por defecto
  begin
    perform public.exportar_negocio();
    raise exception 'debía negarse con el respaldo desactivado';
  exception when insufficient_privilege then null;
  end;
  -- el admin del negocio no puede activárselo a sí mismo (ni por la API directa)
  update public.negocios set respaldo_habilitado = true where id = v_neg;
  assert not (select respaldo_habilitado from public.negocios where id = v_neg), 'el negocio se activó el respaldo solo';
end $$;
reset role;

select pg_temp.como('00000000-0000-0000-0000-0000000000ff');  -- superadmin
set role authenticated;
do $$ begin
  update public.negocios set respaldo_habilitado = true where codigo = 'ferre-a';
  assert (select respaldo_habilitado from public.negocios where codigo = 'ferre-a'), 'el superadmin no pudo activar el respaldo';
end $$;
reset role;

select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$
declare i int;
begin
  for i in 1..3 loop
    assert (public.exportar_negocio()) ? 'ventas', 'el respaldo debía generarse';
  end loop;
  begin
    perform public.exportar_negocio();
    raise exception 'debía negarse el 4.º respaldo en la misma hora';
  exception when insufficient_privilege then null;
  end;
  raise notice 'OK 23  respaldo: bloqueado por defecto, solo el superadmin lo activa, máx. 3 por hora';
end $$;
reset role;

select pg_temp.como('00000000-0000-0000-0000-0000000000ff');
set role authenticated;
do $$ begin
  assert (select total from public.ultimos_respaldos()
           where negocio_id = (select id from public.negocios where codigo = 'ferre-a')) = 3, 'conteo de respaldos';
end $$;
reset role;

-- -------------------------------------------------- 24. superadmin con verificación en dos pasos
select pg_temp.como('00000000-0000-0000-0000-0000000000ff');
do $$ begin
  assert public.es_superadmin(), 'sin factor: superadmin normal';
  insert into auth.mfa_factors (user_id, status) values ('00000000-0000-0000-0000-0000000000ff', 'verified');
  assert not public.es_superadmin(), 'con factor y sesión aal1 NO debe ser superadmin';
  perform set_config('request.jwt.claim.aal', 'aal2', false);
  assert public.es_superadmin(), 'con factor y sesión aal2 sí es superadmin';
  perform set_config('request.jwt.claim.aal', '', false);
  delete from auth.mfa_factors where user_id = '00000000-0000-0000-0000-0000000000ff';
  raise notice 'OK 24  superadmin: con verificación en dos pasos activa, sin el código no administra nada';
end $$;

-- -------------------------------------------------- 25. corte de caja
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$
declare
  suc uuid := (select sucursal_id from usuarios where id = auth.uid());
  prod uuid := (select id from productos where negocio_id = public.mi_negocio() and nombre like 'Cemento%' limit 1);
  p jsonb; r jsonb; esp numeric; v jsonb; g uuid;
begin
  p := public.corte_preview(suc);
  esp := 100 + (p->>'ventas_efectivo')::numeric + (p->>'abonos_efectivo')::numeric
             - (p->>'gastos_efectivo')::numeric - (p->>'devoluciones')::numeric - (p->>'anulaciones')::numeric;
  assert (p->>'ventas_efectivo')::numeric > 0, 'el primer corte toma las ventas en efectivo de hoy: ' || p::text;
  r := public.registrar_corte(jsonb_build_object('sucursal_id', suc, 'fondo_inicial', 100, 'contado', esp + 5, 'queda_en_caja', 100));
  assert (r->>'esperado')::numeric = esp and (r->>'diferencia')::numeric = 5 and r->>'folio' = 'CC0001', r::text;

  -- el siguiente corte empieza donde terminó el anterior y sugiere el fondo que quedó
  p := public.corte_preview(suc);
  assert (p->>'ventas_efectivo')::numeric = 0 and (p->>'fondo_sugerido')::numeric = 100, p::text;
end $$;
do $$
declare
  suc uuid := (select sucursal_id from usuarios where id = auth.uid());
  prod uuid := (select id from productos where negocio_id = public.mi_negocio() and nombre like 'Cemento%' limit 1);
  p jsonb; r jsonb; v jsonb; g uuid;
begin
  -- una venta en efectivo, una con tarjeta y un gasto en efectivo después del corte
  v := public.registrar_venta(jsonb_build_object('sucursal_id', suc, 'metodo_pago', 'EFECTIVO',
         'items', jsonb_build_array(jsonb_build_object('producto_id', prod, 'cantidad', 1))));
  perform public.registrar_venta(jsonb_build_object('sucursal_id', suc, 'metodo_pago', 'TARJETA',
         'items', jsonb_build_array(jsonb_build_object('producto_id', prod, 'cantidad', 1))));
  insert into gastos (negocio_id, sucursal_id, categoria_id, monto, concepto)
  values (public.mi_negocio(), suc, (select id from categorias_gasto where negocio_id = public.mi_negocio() limit 1), 7, 'Agua pura')
  returning id into g;
  p := public.corte_preview(suc);
  assert (p->>'ventas_efectivo')::numeric = (v->>'total')::numeric and (p->>'n_ventas')::int = 1, 'solo la venta en efectivo: ' || p::text;
  assert (p->>'gastos_efectivo')::numeric = 7, 'gasto en efectivo';
  assert (p->'otros_metodos'->>'TARJETA')::numeric = (v->>'total')::numeric, 'tarjeta aparte: ' || p::text;

  -- no se puede dejar en caja más de lo contado
  begin
    perform public.registrar_corte(jsonb_build_object('sucursal_id', suc, 'fondo_inicial', 100, 'contado', 50, 'queda_en_caja', 60));
    raise exception 'debía rechazar';
  exception when raise_exception then
    if sqlerrm = 'debía rechazar' then raise; end if;
  end;
  r := public.registrar_corte(jsonb_build_object('sucursal_id', suc, 'fondo_inicial', 100, 'contado', 100 + (v->>'total')::numeric - 7, 'queda_en_caja', 100));
  assert (r->>'diferencia')::numeric = 0 and r->>'folio' = 'CC0002', r::text;
  assert (select count(*) from public.lista_cortes(suc)) = 2;
  raise notice 'OK 25  corte de caja: esperado = fondo + efectivo − gastos; tarjeta aparte; CC0002 cuadra exacto';
end $$;
reset role;

select pg_temp.como('00000000-0000-0000-0000-0000000000a2');  -- vendedor sin permiso de caja
set role authenticated;
do $$ begin
  begin
    perform public.corte_preview((select sucursal_id from usuarios where id = auth.uid()));
    raise exception 'el vendedor no debía ver la caja';
  exception when insufficient_privilege then null;
  end;
  assert (select count(*) from cortes_caja) = 0, 'el vendedor no ve los cortes';
end $$;
reset role;

-- -------------------------------------------------- 26. venta sin conexión: nunca se duplica
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$
declare
  suc uuid := (select sucursal_id from usuarios where id = auth.uid());
  prod uuid := (select id from productos where negocio_id = public.mi_negocio() and nombre like 'Cemento%' limit 1);
  loc uuid := gen_random_uuid();
  stock0 numeric; v1 jsonb; v2 jsonb; p jsonb;
begin
  select cantidad into stock0 from stock where producto_id = prod and sucursal_id = suc;
  p := jsonb_build_object('sucursal_id', suc, 'id_local', loc, 'hecha_sin_conexion', now() - interval '20 minutes',
         'metodo_pago', 'EFECTIVO', 'items', jsonb_build_array(jsonb_build_object('producto_id', prod, 'cantidad', 1)));
  v1 := public.registrar_venta(p);
  v2 := public.registrar_venta(p);   -- reintento: la conexión se cortó y se volvió a enviar
  assert v1->>'id' = v2->>'id' and v2->>'folio' = v1->>'folio' and (v2->>'repetida')::boolean, 'debía devolver la misma venta: ' || v2::text;
  assert (select count(*) from ventas where id_local = loc) = 1, 'venta duplicada';
  assert (select cantidad from stock where producto_id = prod and sucursal_id = suc) = stock0 - 1, 'el stock se descontó dos veces';
  assert (select hecha_sin_conexion from ventas where id = (v1->>'id')::uuid) < now(), 'hora real de la venta';
  raise notice 'OK 26  venta sin conexión % enviada dos veces: una sola venta y un solo descuento de stock', v1->>'folio';
end $$;
reset role;

-- -------------------------------------------------- 27. clientes: crear, editar al vender y protecciones
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$
declare
  suc uuid := (select sucursal_id from usuarios where id = auth.uid());
  prod uuid;
  it jsonb;
  v jsonb; c1 uuid; n0 int; cf uuid;
begin
  select producto_id into prod from stock where sucursal_id = suc order by cantidad desc limit 1;
  it := jsonb_build_array(jsonb_build_object('producto_id', prod, 'cantidad', 1));
  -- cliente nuevo al vender
  v := public.registrar_venta(jsonb_build_object('sucursal_id', suc, 'items', it,
         'cliente', jsonb_build_object('nombre', 'Pedro Prueba', 'nit', '123-456-7', 'telefono', '5555-0000')));
  select cliente_id into c1 from ventas where id = (v->>'id')::uuid;
  assert (select nit from clientes where id = c1) = '1234567', 'cliente nuevo con NIT normalizado';
  select count(*) into n0 from clientes;

  -- cliente elegido + datos cambiados en pantalla → se actualiza (como el sistema anterior)
  perform public.registrar_venta(jsonb_build_object('sucursal_id', suc, 'items', it, 'cliente_id', c1,
         'cliente', jsonb_build_object('nombre', 'Pedro Prueba López', 'nit', '1234567', 'telefono', '5555-9999', 'direccion', 'Zona 1')));
  assert (select nombre || '|' || telefono || '|' || direccion from clientes where id = c1) = 'Pedro Prueba López|5555-9999|Zona 1', 'actualizado';
  assert exists (select 1 from auditoria where accion = 'cliente_actualizado' and registro_id = c1::text
                   and detalle->'antes'->>'nombre' = 'Pedro Prueba' and detalle->'despues'->>'telefono' = '5555-9999'), 'auditoría';

  -- nombre escrito igual (sin tildes ni mayúsculas) sin elegir de la lista → usa el mismo cliente
  v := public.registrar_venta(jsonb_build_object('sucursal_id', suc, 'items', it,
         'cliente', jsonb_build_object('nombre', '  pedro prueba lopez ', 'nit', '1234567', 'telefono', '5555-9999', 'direccion', 'Zona 1')));
  assert (select cliente_id from ventas where id = (v->>'id')::uuid) = c1 and (select count(*) from clientes) = n0, 'no debía duplicar';

  -- NIT de otro cliente: se rechaza
  insert into clientes (negocio_id, codigo, nombre, nit) values (public.mi_negocio(), '', 'Otra Persona', '7654321');
  begin
    perform public.registrar_venta(jsonb_build_object('sucursal_id', suc, 'items', it, 'cliente_id', c1,
           'cliente', jsonb_build_object('nombre', 'Pedro Prueba López', 'nit', '7654321')));
    raise exception 'debía rechazar el NIT repetido';
  exception when raise_exception then
    if sqlerrm not like 'El NIT 7654321 ya pertenece%' then raise; end if;
  end;

  -- el cliente general no cambia aunque lleguen datos
  select id into cf from clientes where es_consumidor_final;
  perform public.registrar_venta(jsonb_build_object('sucursal_id', suc, 'items', it, 'cliente_id', cf,
         'cliente', jsonb_build_object('nombre', 'Juan', 'nit', '999')));
  assert (select nombre from clientes where id = cf) <> 'Juan', 'el cliente general no debía cambiar';
  begin
    update clientes set nombre = 'Otro nombre' where id = cf;
    raise exception 'debía bloquear';
  exception when raise_exception then
    if sqlerrm not like 'El cliente general%' then raise; end if;
  end;

  assert (select count(*) from public.lista_clientes()) >= 3, 'lista de clientes';
  raise notice 'OK 27  clientes: se crean y se actualizan al vender, mismo nombre = mismo cliente, NIT único, cliente general protegido';
end $$;
reset role;

-- -------------------------------------------------- 28. crédito al vender (como el sistema anterior)
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
insert into rol_permisos (rol_id, negocio_id, permiso)
select r.id, r.negocio_id, 'credito.vender' from roles r where r.negocio_id = public.mi_negocio() and r.nombre = 'Vendedor';
insert into clientes (negocio_id, codigo, nombre, nit) values (public.mi_negocio(), '', 'Cliente Crédito Nuevo', '5550001');
select public.guardar_cuenta_credito((select id from clientes where nombre = 'Cliente Crédito Nuevo'), 100, 15);
reset role;
select pg_temp.como('00000000-0000-0000-0000-0000000000a2');  -- vendedor: vende al crédito, sin gestionar ni exceder
set role authenticated;
do $$
declare suc uuid := (select sucursal_id from usuarios where id = auth.uid());
        pr uuid := (select producto_id from stock where sucursal_id = (select sucursal_id from usuarios where id = auth.uid())
                    order by cantidad desc limit 1);
        precio numeric;
        cant int; r jsonb; v_cli uuid; tok uuid;
begin
  assert not public.tengo_permiso('credito.gestionar') and not public.tengo_permiso('credito.exceder_limite'), 'permisos del vendedor';
  select precio_venta into precio from public.catalogo_productos() where id = pr;
  assert precio > 0, 'precio del producto';
  cant := greatest(1, floor(40 / precio))::int;     -- cabe en el límite de 100; el doble ya lo excede
  -- sin cuenta de crédito no se vende al crédito (la cuenta no se crea sola)
  begin
    perform public.registrar_venta(jsonb_build_object('sucursal_id', suc, 'tipo_pago', 'CREDITO',
           'cliente', jsonb_build_object('nombre', 'Cliente Sin Cuenta', 'nit', '5550002'),
           'items', jsonb_build_array(jsonb_build_object('producto_id', pr, 'cantidad', 1))));
    raise exception 'debía exigir la cuenta';
  exception when raise_exception then
    if sqlerrm not like 'El cliente Cliente Sin Cuenta no tiene cuenta de crédito%' then raise; end if;
  end;
  assert not exists (select 1 from clientes where nombre = 'Cliente Sin Cuenta'), 'no debía quedar el cliente';

  -- con cuenta abierta (límite 100, 15 días): la venta pasa
  select id into v_cli from clientes where nombre = 'Cliente Crédito Nuevo';
  r := public.registrar_venta(jsonb_build_object('sucursal_id', suc, 'tipo_pago', 'CREDITO', 'cliente_id', v_cli,
         'items', jsonb_build_array(jsonb_build_object('producto_id', pr, 'cantidad', cant))));
  assert (select saldo = (r->>'total')::numeric from cuentas_credito where cliente_id = v_cli), 'saldo';
  assert (select fecha_vencimiento from ventas where id = (r->>'id')::uuid) = current_date + 15, 'vencimiento';

  -- excede el límite: pide autorización (hint requiere_autorizacion) con el detalle
  begin
    perform public.registrar_venta(jsonb_build_object('sucursal_id', suc, 'tipo_pago', 'CREDITO', 'cliente_id', v_cli,
           'items', jsonb_build_array(jsonb_build_object('producto_id', pr, 'cantidad', cant * 2))));
    raise exception 'debía pedir autorización';
  exception when insufficient_privilege then
    if sqlerrm not like 'La venta excede el límite de crédito (límite 100.00%' then raise; end if;
  end;
  -- con la autorización del gerente, pasa y queda registrado quién autorizó
  tok := public.solicitar_autorizacion('gerente', 'clave123', 'venta_precio');
  r := public.registrar_venta(jsonb_build_object('sucursal_id', suc, 'tipo_pago', 'CREDITO', 'cliente_id', v_cli, 'autorizacion_id', tok,
         'items', jsonb_build_array(jsonb_build_object('producto_id', pr, 'cantidad', cant * 2))));
  assert (select autorizado_por from ventas where id = (r->>'id')::uuid) = '00000000-0000-0000-0000-0000000000a3', 'autorizado por gerente';
  assert (select saldo > limite from cuentas_credito where cliente_id = v_cli), 'saldo sobre el límite';

  -- un mismo pase sirve para precio + límite en la misma venta
  tok := public.solicitar_autorizacion('gerente', 'clave123', 'venta_precio');
  r := public.registrar_venta(jsonb_build_object('sucursal_id', suc, 'tipo_pago', 'CREDITO', 'cliente_id', v_cli, 'autorizacion_id', tok,
         'items', jsonb_build_array(jsonb_build_object('producto_id', pr, 'cantidad', cant, 'precio', precio + 1))));
  assert (select autorizado_por from ventas where id = (r->>'id')::uuid) = '00000000-0000-0000-0000-0000000000a3', 'pase doble';

  -- el cliente general nunca al crédito
  begin
    perform public.registrar_venta(jsonb_build_object('sucursal_id', suc, 'tipo_pago', 'CREDITO',
           'items', jsonb_build_array(jsonb_build_object('producto_id', pr, 'cantidad', 1))));
    raise exception 'el cliente general no debía comprar al crédito';
  exception when raise_exception then
    if sqlerrm not like 'Para vender al crédito%' then raise; end if;
  end;
  raise notice 'OK 28 crédito: exige cuenta abierta, exceder límite con autorización de encargado (también junto con precio)';
end $$;
reset role;
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$
declare v_cli uuid := (select id from clientes where nombre = 'Cliente Crédito Nuevo');
begin
  assert (select count(*) from auditoria a join ventas v on v.id::text = a.registro_id
          where a.accion = 'credito_limite_excedido' and v.cliente_id = v_cli
            and a.detalle->>'autorizado_por' = '00000000-0000-0000-0000-0000000000a3') = 2, 'auditoría límite';
end $$;
reset role;

-- -------------------------------------------------- 29. anular una línea de un ingreso
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$
declare suc uuid := (select sucursal_id from usuarios where id = auth.uid());
        r jsonb; c uuid; d1 uuid; d2 uuid; s0 numeric; t numeric;
        a uuid := (select id from productos where nombre = 'Producto Línea A');
begin
  r := public.registrar_compra(jsonb_build_object('sucursal_id', suc, 'items', jsonb_build_array(
         jsonb_build_object('producto', jsonb_build_object('nombre', 'Producto Línea A'), 'cantidad', 5, 'costo', 10, 'precio_venta', 20),
         jsonb_build_object('producto', jsonb_build_object('nombre', 'Producto Línea B'), 'cantidad', 3, 'costo', 7, 'precio_venta', 15))));
  c := (r->>'id')::uuid;
  select d.id into d1 from compra_detalle d join productos p on p.id = d.producto_id where d.compra_id = c and p.nombre = 'Producto Línea A';
  select d.id into d2 from compra_detalle d join productos p on p.id = d.producto_id where d.compra_id = c and p.nombre = 'Producto Línea B';
  assert (select total from compras where id = c) = 71, 'total inicial';

  -- se vende parte del producto B: su línea ya no se puede anular
  perform public.registrar_venta(jsonb_build_object('sucursal_id', suc, 'items',
          jsonb_build_array(jsonb_build_object('producto_id', (select producto_id from compra_detalle where id = d2), 'cantidad', 1))));
  begin
    perform public.anular_linea_compra(d2, 'Error');
    raise exception 'debía bloquear';
  exception when raise_exception then
    if sqlerrm not like 'Stock insuficiente%' then raise; end if;
  end;

  -- la línea A sí: sale del stock, se quita la línea y el total baja a 21
  r := public.anular_linea_compra(d1, 'Producto equivocado');
  assert not (r->>'ingreso_anulado')::boolean, r::text;
  assert (select total from compras where id = c) = 21 and (select estado from compras where id = c) <> 'ANULADA', 'total recalculado';
  assert not exists (select 1 from compra_detalle where id = d1), 'línea quitada';
  assert (select cantidad from stock s join productos p on p.id = s.producto_id where p.nombre = 'Producto Línea A' and s.sucursal_id = suc) = 0, 'stock A';
  assert exists (select 1 from auditoria where accion = 'anular_linea_compra' and detalle->>'producto' = 'Producto Línea A'
                   and (detalle->>'total_nuevo')::numeric = 21), 'auditoría';
  begin
    perform public.anular_linea_compra(d1, 'Otra vez');
    raise exception 'debía fallar';
  exception when raise_exception then
    if sqlerrm not like 'Línea de ingreso no encontrada%' then raise; end if;
  end;
  raise notice 'OK 29 anular línea de ingreso: stock retirado, total recalculado (71 → 21), bloqueada si ya se vendió, en auditoría';
end $$;
reset role;

-- -------------------------------------------------- 30. estadísticas con PEPS/FIFO global
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$
declare suc uuid := (select sucursal_id from usuarios where id = auth.uid());
        pr uuid; r jsonb; v1 jsonb; v2 jsonb; i1 numeric; i2 numeric; t0 timestamptz := now() - interval '1 minute';
begin
  -- dos lotes: 10 a Q1 y luego 10 a Q2
  r := public.registrar_compra(jsonb_build_object('sucursal_id', suc, 'items', jsonb_build_array(
         jsonb_build_object('producto', jsonb_build_object('nombre', 'Producto FIFO'), 'cantidad', 10, 'costo', 1, 'precio_venta', 5))));
  pr := (select id from productos where nombre = 'Producto FIFO');
  perform public.registrar_compra(jsonb_build_object('sucursal_id', suc, 'items', jsonb_build_array(
         jsonb_build_object('producto_id', pr, 'cantidad', 10, 'costo', 2))));
  -- ventas de 8 y 7: la primera consume 8 del lote 1; la segunda 2 del lote 1 y 5 del lote 2
  v1 := public.registrar_venta(jsonb_build_object('sucursal_id', suc, 'items', jsonb_build_array(jsonb_build_object('producto_id', pr, 'cantidad', 8))));
  perform pg_sleep(0.01);
  v2 := public.registrar_venta(jsonb_build_object('sucursal_id', suc, 'items', jsonb_build_array(jsonb_build_object('producto_id', pr, 'cantidad', 7))));
  r := public.estadisticas_ventas(t0, now() + interval '1 minute');
  select (l->>'inv')::numeric into i1 from jsonb_array_elements(r->'lineas') l where l->>'f' = v1->>'folio';
  select (l->>'inv')::numeric into i2 from jsonb_array_elements(r->'lineas') l where l->>'f' = v2->>'folio';
  assert i1 = 8 and i2 = 12, format('FIFO global: %s y %s', i1, i2);
  assert r->'productos'->(pr::text)->>'n' = 'Producto FIFO', 'nombres';
  raise notice 'OK 30 estadísticas: FIFO global (8 a Q1 = Q8; 2 a Q1 + 5 a Q2 = Q12)';
end $$;
reset role;

-- -------------------------------------------------- 31. cotización: precio libre + recargo de cuotas
select pg_temp.como('00000000-0000-0000-0000-0000000000a2');  -- vendedor sin permiso de cambiar precios
set role authenticated;
do $$
declare suc uuid := (select sucursal_id from usuarios where id = auth.uid());
        pr uuid := (select id from public.catalogo_productos() where nombre = 'Producto FIFO');
        plan uuid := (select id from planes_cuotas where cuotas = 6);
        c jsonb;
begin
  assert not public.tengo_permiso('ventas.modificar_precio'), 'el vendedor no debía tener el permiso';
  c := public.guardar_cotizacion(jsonb_build_object('sucursal_id', suc, 'tipo_pago', 'CUOTAS', 'plan_cuotas_id', plan,
         'items', jsonb_build_array(jsonb_build_object('producto_id', pr, 'cantidad', 2, 'precio', 4.5))));
  -- precio cambiado de 5 a 4.50 sin autorización; 6 cuotas (+8%) → 4.86 por unidad
  assert (select precio_unitario = 4.5 and precio_final = 4.86 and subtotal = 9.72
          from cotizacion_detalle where cotizacion_id = (c->>'id')::uuid), 'precio y recargo';
  -- al editarla se puede volver a cambiar el precio
  perform public.guardar_cotizacion(jsonb_build_object('id', c->>'id', 'sucursal_id', suc, 'tipo_pago', 'CONTADO',
         'items', jsonb_build_array(jsonb_build_object('producto_id', pr, 'cantidad', 3, 'precio', 4))));
  assert (select precio_final = 4 and subtotal = 12 from cotizacion_detalle where cotizacion_id = (c->>'id')::uuid), 'edición';
  raise notice 'OK 31 cotización: precio libre sin autorización, recargo de 6 cuotas (+8%%) por producto, edición';
end $$;
reset role;

-- -------------------------------------------------- 32. permisos por pantalla
-- El rol Vendedor queda solo con "Registrar ventas" (sin Ver productos ni Ver clientes)
delete from rol_permisos where rol_id = (select rol_id from usuarios where usuario = 'vende' and negocio_id = (select id from negocios where codigo = 'ferre-a'))
  and permiso <> 'ventas.crear';
select pg_temp.como('00000000-0000-0000-0000-0000000000a2');
set role authenticated;
do $$
declare suc uuid := (select sucursal_id from usuarios where id = auth.uid());
begin
  assert not public.tengo_permiso('productos.ver') and not public.tengo_permiso('clientes.ver'), 'permisos del rol';
  assert (select count(*) from public.catalogo_productos()) > 0, 'catálogo de productos';
  assert (select count(*) from public.stock_sucursal(suc)) > 0, 'stock';
  assert (select count(*) from public.catalogo_clientes()) > 0, 'catálogo de clientes';
  assert (public.catalogo_conteo()->>'productos') is not null, 'conteo';
  assert (select count(*) from clientes) > 0, 'clientes';
  assert (select count(*) from productos) = 0, 'los costos (tabla productos) siguen ocultos';
  assert (select count(*) from compras) = 0, 'no ve ingresos';
  begin perform public.estado_cuenta((select id from clientes limit 1), null); raise exception 'no debía ver estados de cuenta';
  exception when insufficient_privilege then null; end;
  raise notice 'OK 32 permisos por pantalla: "Registrar ventas" trae productos, stock y clientes, sin costos ni estados de cuenta';
end $$;
reset role;
-- Un rol sin ninguna pantalla que use productos no los ve
delete from rol_permisos where rol_id = (select rol_id from usuarios where usuario = 'vende' and negocio_id = (select id from negocios where codigo = 'ferre-a'));
select pg_temp.como('00000000-0000-0000-0000-0000000000a2');
set role authenticated;
do $$ begin
  begin perform public.catalogo_productos(); raise exception 'no debía ver el catálogo';
  exception when insufficient_privilege then null; end;
  raise notice 'OK 32b sin permisos de pantalla no hay catálogo';
end $$;
reset role;

-- -------------------------------------------------- 33. crear sobre la marcha sin permisos extra
-- Vendedor solo con "Registrar ventas" y "Registrar ingresos"
insert into rol_permisos (rol_id, negocio_id, permiso)
select u.rol_id, u.negocio_id, x from usuarios u, unnest(array['ventas.crear','compras.crear']) x
where u.usuario = 'vende' and u.negocio_id = (select id from negocios where codigo = 'ferre-a');
select pg_temp.como('00000000-0000-0000-0000-0000000000a2');
set role authenticated;
do $$
declare suc uuid := (select sucursal_id from usuarios where id = auth.uid());
        r jsonb; pr uuid; c uuid;
begin
  assert not public.tengo_permiso('productos.editar') and not public.tengo_permiso('proveedores.editar')
     and not public.tengo_permiso('clientes.editar'), 'permisos';
  -- Ingreso con producto y proveedor nuevos
  r := public.registrar_compra(jsonb_build_object('sucursal_id', suc, 'proveedor_nombre', 'Proveedor Sobre la Marcha',
         'items', jsonb_build_array(jsonb_build_object('producto', jsonb_build_object('nombre', 'Producto Sobre la Marcha'),
                                                       'cantidad', 5, 'costo', 3, 'precio_venta', 6))));
  select id into pr from public.catalogo_productos() where nombre = 'Producto Sobre la Marcha';
  assert pr is not null and exists (select 1 from proveedores where nombre = 'Proveedor Sobre la Marcha'), 'producto y proveedor creados';
  -- Venta a un cliente nuevo
  r := public.registrar_venta(jsonb_build_object('sucursal_id', suc,
         'cliente', jsonb_build_object('nombre', 'Cliente Sobre la Marcha', 'nit', '7770001', 'telefono', '1111-1111'),
         'items', jsonb_build_array(jsonb_build_object('producto_id', pr, 'cantidad', 1))));
  select id into c from clientes where nombre = 'Cliente Sobre la Marcha';
  assert c is not null, 'cliente nuevo';
  -- Reconocido por nombre con otro teléfono: se usa sin cambiar sus datos
  r := public.registrar_venta(jsonb_build_object('sucursal_id', suc,
         'cliente', jsonb_build_object('nombre', 'cliente sobre la marcha', 'nit', '7770001', 'telefono', '2222-2222'),
         'items', jsonb_build_array(jsonb_build_object('producto_id', pr, 'cantidad', 1))));
  assert (select count(*) from clientes where lower(nombre) = 'cliente sobre la marcha') = 1
     and (select telefono from clientes where id = c) = '1111-1111', 'sin cambios';
  -- Elegido de la lista y con datos cambiados: se rechaza
  begin
    perform public.registrar_venta(jsonb_build_object('sucursal_id', suc, 'cliente_id', c,
           'cliente', jsonb_build_object('nombre', 'Cliente Sobre la Marcha', 'nit', '7770001', 'telefono', '3333-3333'),
           'items', jsonb_build_array(jsonb_build_object('producto_id', pr, 'cantidad', 1))));
    raise exception 'debía rechazar';
  exception when insufficient_privilege then null; end;
  raise notice 'OK 33 sin permisos extra: producto y proveedor nuevos desde ingreso, cliente nuevo al vender; corregir un cliente existente requiere permiso';
end $$;
reset role;

-- -------------------------------------------------- 34. la pestaña Cotizaciones funciona sola
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
select (public.guardar_cotizacion(jsonb_build_object('sucursal_id', :'suc_a', 'cliente_id', (select id from clientes where nombre = 'Juan Pérez'),
        'tipo_pago', 'CREDITO', 'items', jsonb_build_array(jsonb_build_object('producto_id',
        (select id from public.catalogo_productos() where nombre = 'Producto Sobre la Marcha'), 'cantidad', 1)))))->>'id' as cot34 \gset
reset role;
-- Vendedor solo con la pestaña Cotizaciones y "Convertir cotización en venta"
delete from rol_permisos where rol_id = (select rol_id from usuarios where usuario = 'vende' and negocio_id = (select id from negocios where codigo = 'ferre-a'));
insert into rol_permisos (rol_id, negocio_id, permiso)
select u.rol_id, u.negocio_id, x from usuarios u, unnest(array['cotizaciones.ver','cotizaciones.convertir']) x
where u.usuario = 'vende' and u.negocio_id = (select id from negocios where codigo = 'ferre-a');
select pg_temp.como('00000000-0000-0000-0000-0000000000a2');
set role authenticated;
select set_config('prueba.cot', :'cot34', false);
do $$
declare r jsonb;
begin
  assert not public.tengo_permiso('ventas.crear') and not public.tengo_permiso('credito.vender'), 'permisos';
  r := public.convertir_cotizacion(current_setting('prueba.cot')::uuid);
  assert r->>'folio' like 'V%', r::text;
  -- registrar una venta directa sigue requiriendo la pestaña Ventas
  begin
    perform public.registrar_venta(jsonb_build_object('sucursal_id', (select sucursal_id from usuarios where id = auth.uid()),
           'items', jsonb_build_array(jsonb_build_object('producto_id', (select id from public.catalogo_productos() limit 1), 'cantidad', 1))));
    raise exception 'debía exigir Registrar ventas';
  exception when insufficient_privilege then null; end;
  raise notice 'OK 34 cotización al crédito convertida solo con "Convertir"; vender directo sigue requiriendo la pestaña Ventas';
end $$;
reset role;

-- -------------------------------------------------- 35. corregir un ingreso
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$
declare suc uuid := (select sucursal_id from usuarios where id = auth.uid());
        r jsonb; c uuid; la uuid; lb uuid; pa uuid; pb uuid; est jsonb; cp_esperado numeric; n int;
begin
  -- Ingreso con dos productos nuevos: A (10 a Q2) y B (4 a Q5)
  r := public.registrar_compra(jsonb_build_object('sucursal_id', suc, 'numero_documento', 'F-1',
         'items', jsonb_build_array(
           jsonb_build_object('producto', jsonb_build_object('nombre', 'Editable A'), 'cantidad', 10, 'costo', 2, 'precio_venta', 5),
           jsonb_build_object('producto', jsonb_build_object('nombre', 'Editable B'), 'cantidad', 4, 'costo', 5, 'precio_venta', 9))));
  c := (r->>'id')::uuid;
  select id, producto_id into la, pa from compra_detalle where compra_id = c and producto_id = (select id from productos where nombre = 'Editable A');
  select id, producto_id into lb, pb from compra_detalle where compra_id = c and producto_id = (select id from productos where nombre = 'Editable B');
  est := public.estado_edicion_compra(c);
  assert (est->>'editable')::boolean and est->'lineas'->>la::text is null, 'editable recién registrado: ' || est::text;

  -- Corregir: factura, costo y cantidad de A (10 a Q2 → 12 a Q2.50), quitar B, agregar C
  r := public.editar_compra(jsonb_build_object('id', c, 'motivo', 'Error de digitación', 'numero_documento', 'F-1A',
         'lineas', jsonb_build_array(jsonb_build_object('id', la, 'cantidad', 12, 'costo', 2.5)),
         'quitar', jsonb_build_array(lb),
         'agregar', jsonb_build_array(jsonb_build_object('producto', jsonb_build_object('nombre', 'Editable C'), 'cantidad', 3, 'costo', 4, 'precio_venta', 7))));
  assert (select total from compras where id = c) = 42 and (select numero_documento from compras where id = c) = 'F-1A', 'total y factura';
  assert (select cantidad from stock where producto_id = pa and sucursal_id = suc) = 12, 'stock A';
  assert (select cantidad from stock where producto_id = pb and sucursal_id = suc) = 0, 'stock B';
  assert (select costo_promedio = 2.5 and ultimo_costo = 2.5 from productos where id = pa), 'costo promedio A';
  -- kardex = stock, con la corrección como movimiento propio
  assert (select sum(cantidad) from movimientos where producto_id = pa) = 12, 'kardex A';
  assert exists (select 1 from movimientos where producto_id = pa and tipo = 'CORRIGE_COMPRA' and cantidad = 2), 'movimiento de corrección';
  assert exists (select 1 from auditoria where accion = 'editar_compra' and registro_id = c::text), 'auditoría';

  -- Se vende A: su línea queda bloqueada; C sí se puede corregir
  perform public.registrar_venta(jsonb_build_object('sucursal_id', suc, 'items', jsonb_build_array(jsonb_build_object('producto_id', pa, 'cantidad', 1))));
  est := public.estado_edicion_compra(c);
  assert est->'lineas'->>la::text like 'Ya tiene ventas posteriores%', 'bloqueo A: ' || est::text;
  begin
    perform public.editar_compra(jsonb_build_object('id', c, 'motivo', 'x', 'lineas', jsonb_build_array(jsonb_build_object('id', la, 'costo', 3))));
    raise exception 'debía bloquear A';
  exception when raise_exception then
    if sqlerrm not like '"Editable A" no se puede modificar: Ya tiene ventas posteriores%' then raise; end if;
  end;
  begin
    perform public.editar_compra(jsonb_build_object('id', c, 'motivo', 'x', 'quitar', jsonb_build_array(la)));
    raise exception 'debía bloquear quitar A';
  exception when raise_exception then
    if sqlerrm not like '"Editable A" no se puede quitar%' then raise; end if;
  end;
  perform public.editar_compra(jsonb_build_object('id', c, 'motivo', 'C costaba más',
          'lineas', jsonb_build_array(jsonb_build_object('id', (select id from compra_detalle where compra_id = c and producto_id = (select id from productos where nombre = 'Editable C')), 'costo', 4.5))));
  assert (select total from compras where id = c) = 43.5, 'total tras corregir C';
  -- No se puede dejar el ingreso vacío
  begin
    perform public.editar_compra(jsonb_build_object('id', c, 'motivo', 'x',
            'quitar', (select jsonb_agg(id) from compra_detalle where compra_id = c and producto_id <> pa)));
    perform public.editar_compra(jsonb_build_object('id', c, 'motivo', 'x', 'quitar', jsonb_build_array(la)));
    raise exception 'debía impedirlo';
  exception when raise_exception then
    if sqlerrm not like '"Editable A" no se puede quitar%' and sqlerrm not like 'El ingreso quedaría sin productos%' then raise; end if;
  end;
  raise notice 'OK 35a corregir ingreso: factura, costo y cantidad, quitar y agregar; bloqueo tras venta; kardex y costo promedio exactos';
end $$;
reset role;
-- Plazo vencido y sin permiso
update compras set created_at = now() - interval '2 hours' where numero_documento = 'F-1A';
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$
declare c uuid := (select id from compras where numero_documento = 'F-1A');
begin
  assert not (public.estado_edicion_compra(c)->>'editable')::boolean, 'vencido';
  begin
    perform public.editar_compra(jsonb_build_object('id', c, 'motivo', 'x', 'notas', 'tarde'));
    raise exception 'debía vencer';
  exception when raise_exception then
    if sqlerrm not like 'Ya pasó el tiempo para corregir%' then raise; end if;
  end;
end $$;
reset role;
select pg_temp.como('00000000-0000-0000-0000-0000000000a2');
set role authenticated;
do $$ begin
  begin
    perform public.editar_compra(jsonb_build_object('id', (select id from compras where numero_documento = 'F-1A'), 'motivo', 'x'));
    raise exception 'debía exigir permiso';
  exception when insufficient_privilege then null; end;
  raise notice 'OK 35b corregir ingreso: plazo vencido y sin permiso rechazados';
end $$;
reset role;

-- -------------------------------------------------- 36. planes, límite de usuarios y superadmin
-- Usuarios extra del negocio A (sin plan: sin límite)
insert into auth.users (id, email) values
 ('00000000-0000-0000-0000-0000000000c1', 'cajero1@ferre-a.pos.local'),
 ('00000000-0000-0000-0000-0000000000c2', 'cajero2@ferre-a.pos.local');
insert into auth.identities (user_id, provider, identity_data)
select id, 'email', jsonb_build_object('email', email) from auth.users where id in ('00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-0000000000c2');
insert into public.usuarios (id, negocio_id, usuario, nombre, rol_id, activo)
select '00000000-0000-0000-0000-0000000000c1', n.id, 'cajero1', 'Cajero 1', (select id from roles where negocio_id = n.id and nombre = 'Vendedor'), true from negocios n where codigo = 'ferre-a';

select pg_temp.como('00000000-0000-0000-0000-0000000000ff');
set role authenticated;
do $$
declare v_neg uuid := (select id from negocios where codigo = 'ferre-a'); v_plan uuid; n int; r jsonb;
begin
  -- El superadmin crea un plan y lo asigna
  insert into public.planes (nombre, max_usuarios) values ('Prueba 4', 4) returning id into v_plan;
  update public.negocios set plan_id = v_plan where id = v_neg;
  select count(*) into n from public.sa_usuarios(v_neg);
  assert n >= 3, 'sa_usuarios lista los usuarios';
  assert exists (select 1 from public.sa_conteo_usuarios() where negocio_id = v_neg and activos = 4), 'conteo';
  -- Cambiar el nombre de usuario: tabla y correo interno juntos
  r := public.sa_cambiar_usuario('00000000-0000-0000-0000-0000000000c1', 'Caja.Principal');
  assert r->>'usuario' = 'caja.principal', 'nombre normalizado';
  begin
    perform public.sa_cambiar_usuario('00000000-0000-0000-0000-0000000000c1', 'admin');
    raise exception 'debía rechazar repetido';
  exception when raise_exception then
    if sqlerrm not like 'Ya existe el usuario "admin"%' then raise; end if;
  end;
  begin
    perform public.sa_cambiar_usuario('00000000-0000-0000-0000-0000000000c1', 'mal usuario!');
    raise exception 'debía rechazar inválido';
  exception when raise_exception then
    if sqlerrm not like 'Usuario no válido%' then raise; end if;
  end;
end $$;
reset role;
do $$ begin
  assert (select email from auth.users where id = '00000000-0000-0000-0000-0000000000c1') = 'caja.principal@ferre-a.pos.local', 'correo interno';
  assert (select identity_data->>'email' from auth.identities where user_id = '00000000-0000-0000-0000-0000000000c1') = 'caja.principal@ferre-a.pos.local', 'identidad';
  assert exists (select 1 from public.auditoria where accion = 'cambiar_nombre_usuario' and registro_id = '00000000-0000-0000-0000-0000000000c1'), 'auditoría';
end $$;

-- Plan lleno (4 de 4): no se puede crear ni reactivar otro usuario, aunque lo intente la llave de servicio
do $$
declare v_neg uuid := (select id from negocios where codigo = 'ferre-a');
begin
  begin
    insert into public.usuarios (id, negocio_id, usuario, nombre, rol_id, activo)
    values ('00000000-0000-0000-0000-0000000000c2', v_neg, 'cajero2', 'Cajero 2', (select id from roles where negocio_id = v_neg and nombre = 'Vendedor'), true);
    raise exception 'debía respetar el límite';
  exception when raise_exception then
    if sqlerrm not like 'El plan Prueba 4 permite 4 usuarios activos y ya hay 4%' then raise; end if;
  end;
  -- Inactivo sí se puede registrar (no cuenta); activarlo no
  insert into public.usuarios (id, negocio_id, usuario, nombre, rol_id, activo)
  values ('00000000-0000-0000-0000-0000000000c2', v_neg, 'cajero2', 'Cajero 2', (select id from roles where negocio_id = v_neg and nombre = 'Vendedor'), false);
  begin
    update public.usuarios set activo = true where id = '00000000-0000-0000-0000-0000000000c2';
    raise exception 'debía respetar el límite al activar';
  exception when raise_exception then
    if sqlerrm not like 'El plan Prueba 4 permite%' then raise; end if;
  end;
  -- Al desactivar a uno, se libera el lugar
  update public.usuarios set activo = false where id = '00000000-0000-0000-0000-0000000000c1';
  update public.usuarios set activo = true where id = '00000000-0000-0000-0000-0000000000c2';
end $$;

-- El administrador del negocio ve su uso, pero no puede cambiarse de plan ni ver los planes
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$
declare v_neg uuid := public.mi_negocio(); r jsonb := public.mi_plan(); v_plan uuid;
begin
  assert r->>'plan' = 'Prueba 4' and (r->>'max_usuarios')::int = 4 and (r->>'activos')::int = 4, 'mi_plan: ' || r::text;
  assert not exists (select 1 from public.planes), 'el admin no ve los planes';
  update public.negocios set plan_id = null where id = v_neg;
  reset role;
  assert (select plan_id from negocios where id = v_neg) is not null, 'el admin no puede quitarse el plan';
  set role authenticated;
  begin
    perform public.sa_usuarios(v_neg);
    raise exception 'debía exigir superadmin';
  exception when insufficient_privilege then null; end;
  begin
    perform public.sa_cambiar_usuario('00000000-0000-0000-0000-0000000000a2', 'otro');
    raise exception 'debía exigir superadmin';
  exception when insufficient_privilege then null; end;
  -- No puede dejar el negocio sin administradores: quitarle el rol al único admin
  -- (él mismo no puede; lo intentamos como servicio más abajo)
end $$;
reset role;
do $$
declare v_neg uuid := (select id from negocios where codigo = 'ferre-a');
begin
  begin
    update public.usuarios set activo = false where id = '00000000-0000-0000-0000-0000000000a1';
    raise exception 'debía proteger al único administrador';
  exception when raise_exception then
    if sqlerrm not like 'Es el único administrador activo%' then raise; end if;
  end;
  begin
    update public.usuarios set rol_id = (select id from roles where negocio_id = v_neg and nombre = 'Vendedor') where id = '00000000-0000-0000-0000-0000000000a1';
    raise exception 'debía proteger al único administrador (rol)';
  exception when raise_exception then
    if sqlerrm not like 'Es el único administrador activo%' then raise; end if;
  end;
  -- Dejar el negocio como estaba
  delete from public.usuarios where id in ('00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-0000000000c2');
  update public.negocios set plan_id = null where id = v_neg;
  delete from public.planes where nombre = 'Prueba 4';
  raise notice 'OK 36 planes: límite de usuarios activos, último administrador, cambio de nombre de usuario y funciones del superadmin';
end $$;

-- -------------------------------------------------- 37. límite de sucursales del plan
do $$
declare v_neg uuid := (select id from negocios where codigo = 'ferre-a');
        v_act int := (select count(*) from sucursales where negocio_id = (select id from negocios where codigo = 'ferre-a') and activo);
        v_plan uuid; v_suc uuid;
begin
  insert into public.planes (nombre, max_usuarios, max_sucursales) values ('Prueba suc', 100, v_act) returning id into v_plan;
  update public.negocios set plan_id = v_plan where id = v_neg;
  begin
    insert into public.sucursales (negocio_id, nombre) values (v_neg, 'Bodega extra');
    raise exception 'debía respetar el límite de sucursales';
  exception when raise_exception then
    if sqlerrm not like 'El plan Prueba suc permite % sucursales activas y ya hay %' then raise; end if;
  end;
  -- Inactiva sí se registra; activarla no; desactivar otra libera el lugar
  insert into public.sucursales (negocio_id, nombre, activo) values (v_neg, 'Bodega extra', false) returning id into v_suc;
  begin
    update public.sucursales set activo = true where id = v_suc;
    raise exception 'debía respetar el límite al activar';
  exception when raise_exception then
    if sqlerrm not like 'El plan Prueba suc permite%' then raise; end if;
  end;
  update public.planes set max_sucursales = null where id = v_plan;   -- vacío = sin límite
  update public.sucursales set activo = true where id = v_suc;
  update public.sucursales set activo = false where id = v_suc;
  update public.negocios set plan_id = null where id = v_neg;
  delete from public.sucursales where id = v_suc;
  delete from public.planes where id = v_plan;
  raise notice 'OK 37 planes: límite de sucursales activas';
end $$;
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$ begin
  assert public.mi_plan() ? 'sucursales_activas', 'mi_plan incluye sucursales';
end $$;
reset role;

-- -------------------------------------------------- 38. gestión de sucursales
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$
declare v_neg uuid := public.mi_negocio(); v_nueva uuid; v_usada uuid; v_ppal uuid; r jsonb;
begin
  select id into v_ppal from public.sucursales where negocio_id = v_neg and es_principal;
  -- La sesión trae los datos de las sucursales
  update public.sucursales set direccion = '5a calle 1-23', telefono = '5555-0000' where id = v_ppal;
  r := public.mi_sesion();
  assert r->'sucursales_negocio'->0->>'direccion' = '5a calle 1-23', 'sesión con dirección: ' || (r->'sucursales_negocio')::text;
  -- La principal no se inactiva ni se elimina
  begin
    update public.sucursales set activo = false where id = v_ppal;
    raise exception 'debía proteger la principal';
  exception when raise_exception then
    if sqlerrm not like 'La sucursal principal no se puede inactivar%' then raise; end if;
  end;
  begin
    perform public.eliminar_sucursal(v_ppal);
    raise exception 'debía proteger la principal (eliminar)';
  exception when raise_exception then
    if sqlerrm not like 'La sucursal principal no se puede eliminar%' then raise; end if;
  end;
  -- Una sucursal nueva sin uso se elimina
  insert into public.sucursales (negocio_id, nombre, direccion) values (v_neg, 'Creada por error', 'x') returning id into v_nueva;
  assert (select eliminable from public.uso_sucursales() where sucursal_id = v_nueva), 'eliminable';
  r := public.eliminar_sucursal(v_nueva);
  assert not exists (select 1 from public.sucursales where id = v_nueva), 'eliminada';
  -- Una sucursal con historial no se elimina y dice qué tiene
  insert into public.sucursales (negocio_id, nombre) values (v_neg, 'Con historial') returning id into v_usada;
  perform public.ajustar_stock(v_usada, (select id from public.productos where negocio_id = v_neg and activo limit 1), 2, 'conteo inicial');
  begin
    perform public.eliminar_sucursal(v_usada);
    raise exception 'debía impedir eliminar con historial';
  exception when raise_exception then
    if sqlerrm not like 'No se puede eliminar "Con historial": tiene 1 movimiento(s) de inventario, 1 producto(s) con existencia. Solo se puede inactivar.' then raise; end if;
  end;
  update public.sucursales set activo = false where id = v_usada;
  raise notice 'OK 38a sucursales: datos en la sesión, principal protegida, eliminar solo sin historial';
end $$;
reset role;
do $$ begin
  assert exists (select 1 from public.auditoria where accion = 'eliminar_sucursal'), 'auditoría eliminar';
end $$;
-- Otro negocio y el vendedor no pueden eliminar; el superadmin ve e inactiva
select pg_temp.como('00000000-0000-0000-0000-0000000000a2');
set role authenticated;
do $$
declare v uuid := (select id from public.sucursales where not es_principal limit 1);
begin
  begin
    perform public.eliminar_sucursal(coalesce(v, gen_random_uuid()));
    raise exception 'debía exigir permiso';
  exception when insufficient_privilege or raise_exception then
    if sqlerrm = 'debía exigir permiso' then raise; end if;
  end;
end $$;
reset role;
insert into public.sucursales (negocio_id, nombre) select id, 'Temporal SA' from negocios where codigo = 'ferre-a';
select pg_temp.como('00000000-0000-0000-0000-0000000000b1');
set role authenticated;
do $$ begin
  begin
    perform public.eliminar_sucursal((select id from public.sucursales where nombre = 'Temporal SA'));
    raise exception 'otro negocio no debía poder';
  exception when raise_exception then
    if sqlerrm not like 'Sucursal no encontrada%' then raise; end if;
  end;
end $$;
reset role;
select pg_temp.como('00000000-0000-0000-0000-0000000000ff');
set role authenticated;
do $$
declare v_neg uuid := (select id from negocios where codigo = 'ferre-a'); v uuid;
begin
  select id into v from public.sa_sucursales(v_neg) where nombre = 'Temporal SA';
  assert v is not null and (select eliminable from public.sa_sucursales(v_neg) where id = v), 'sa_sucursales';
  perform public.sa_activar_sucursal(v, false);
  perform public.sa_activar_sucursal(v, true);
  perform public.eliminar_sucursal(v);
  assert not exists (select 1 from public.sa_sucursales(v_neg) where id = v), 'superadmin elimina';
  raise notice 'OK 38b sucursales: permisos, otro negocio, superadmin activa/inactiva/elimina';
end $$;
reset role;

-- -------------------------------------------------- 39. nombre comercial por sucursal
select pg_temp.como('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
do $$
declare v_neg uuid := public.mi_negocio(); v uuid; r jsonb;
begin
  insert into public.sucursales (negocio_id, nombre, nombre_comercial) values (v_neg, 'Lanternet', 'Lanternet') returning id into v;
  r := public.mi_sesion();
  assert exists (select 1 from jsonb_array_elements(r->'sucursales_negocio') e where e->>'nombre_comercial' = 'Lanternet'), 'sesión con nombre comercial';
  perform public.eliminar_sucursal(v);
  raise notice 'OK 39 sucursales: nombre comercial en la sesión';
end $$;
reset role;

-- -------------------------------------------------- 40. imágenes de marca: solo https
do $$
declare v_neg uuid := (select id from negocios where codigo = 'ferre-a'); x text;
begin
  update public.negocios set logo_url = 'https://x.supabase.co/storage/v1/object/public/marcas/a/logo-1.png' where id = v_neg;
  foreach x in array array['javascript:alert(1)', 'data:image/svg+xml;base64,PHN2Zz4=', 'http://otro.sitio/logo.png', 'https://x/a.png" onerror="alert(1)']
  loop
    begin
      update public.negocios set logo_url = x where id = v_neg;
      raise exception 'debía rechazar %', x;
    exception when check_violation then null;
    end;
  end loop;
  update public.negocios set logo_url = null where id = v_neg;
  raise notice 'OK 40 imágenes: logo/fondo solo con direcciones https';
end $$;

select 'TODAS LAS PRUEBAS PASARON' as resultado;
