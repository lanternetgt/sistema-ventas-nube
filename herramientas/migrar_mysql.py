#!/usr/bin/env python3
"""
Genera el script SQL que pasa los datos del sistema anterior (MySQL) a un
negocio del sistema en la nube (Supabase).

Uso:
  1. Cargar el respaldo .sql del sistema anterior en un MySQL/MariaDB local.
  2. python3 migrar_mysql.py --host localhost --usuario sv --clave sv --base sv2 --salida MIGRAR_DATOS
     (genera MIGRAR_DATOS_1.sql, _2.sql, … para ejecutar en orden en el SQL Editor)

Qué hace:
  * Catálogos: productos, clientes, proveedores (conservan sus códigos P0001, C0001, PR0001).
  * Ingresos (por lote I0001…) con su detalle y costos.
  * Ventas (V0001…) con su detalle; el costo de cada línea se calcula con PEPS
    (lo primero que entró es lo primero que sale), igual que el inventario anterior.
  * Crédito: cuentas, saldos por venta, pagos (AB0001…) y a qué venta se aplicó cada pago.
  * Gastos y sus categorías.
  * Inventario: reconstruye el kardex (cada ingreso y cada venta) y el stock final.
  * Folios: los contadores siguen donde se quedó el sistema anterior.
Las fechas de ventas/ingresos del sistema anterior están en hora de Guatemala;
las de "registro" (created_at) en UTC.
"""
import argparse, uuid, datetime as dt
from collections import defaultdict
from decimal import Decimal
import pymysql

p = argparse.ArgumentParser()
p.add_argument('--host', default='localhost'); p.add_argument('--usuario', default='sv')
p.add_argument('--clave', default='sv'); p.add_argument('--base', default='sv2')
p.add_argument('--salida', default='MIGRAR_DATOS', help='Prefijo de los archivos: MIGRAR_DATOS_1.sql, _2.sql, …')
p.add_argument('--max-kb', type=int, default=180, help='Tamaño máximo de cada parte (el SQL Editor de Supabase rechaza consultas grandes)')
p.add_argument('--cf', default='C0002', help='Código del cliente que hace de "Consumidor final" / venta en local')
a = p.parse_args()

db = pymysql.connect(host=a.host, user=a.usuario, password=a.clave, database=a.base, charset='utf8mb4',
                     cursorclass=pymysql.cursors.DictCursor)
def q(sql):
    with db.cursor() as c:
        c.execute(sql); return c.fetchall()

def L(v):
    """Literal SQL."""
    if v is None: return 'NULL'
    if isinstance(v, bool): return 'true' if v else 'false'
    if isinstance(v, (int, float, Decimal)): return str(v)
    if isinstance(v, dt.datetime): return "'" + v.strftime('%Y-%m-%d %H:%M:%S') + "'"
    if isinstance(v, dt.date): return "'" + v.isoformat() + "'"
    s = str(v).replace("'", "''")
    return "'" + s + "'"
def U(v):  # timestamp guardado en UTC
    return 'NULL' if v is None else "'" + v.strftime('%Y-%m-%d %H:%M:%S') + "+00'"
def limpio(s):
    s = (s or '').strip()
    return s or None
def nuevo():
    return str(uuid.uuid4())
D = lambda x: Decimal(str(x or 0))

productos = q('select * from productos order by id_producto')
proveedores = q('select * from proveedores order by id_proveedor')
clientes = q('select * from clientes order by id_cliente')
ingresos = q('select * from ingresos order by fecha, id_ingreso')
egresos = q('select * from egresos order by fecha, id_egreso')
cuentas = q('select * from cuentas_credito order by id_cuenta')
pagos = q('select * from pagos_credito order by id_pago')
pdet = q('select * from pagos_credito_detalle order by id_detalle')
cats = q('select * from categorias_gastos order by id_categoria')
gastos = q('select * from gastos order by fecha_gasto, id_gasto')

idp = {r['id_producto']: nuevo() for r in productos}
idpr = {r['id_proveedor']: nuevo() for r in proveedores}
idc = {r['id_cliente']: nuevo() for r in clientes}
idcta = {r['id_cuenta']: nuevo() for r in cuentas}
nombre_prod = {r['id_producto']: r['nombre_producto'] for r in productos}

# ---------- PEPS: costo de cada línea vendida y lotes restantes ----------
lotes = defaultdict(list)   # producto -> [[restante, costo]]
ultimo = {}
eventos = [(r['fecha'], 0, 'I', r) for r in ingresos] + [(r['fecha'], 1, 'E', r) for r in egresos]
eventos.sort(key=lambda e: (e[0], e[1], e[3].get('id_ingreso') or e[3].get('id_egreso')))
costo_linea = {}
faltantes = 0
for fecha, _, t, r in eventos:
    pid = r['id_producto']
    if t == 'I':
        lotes[pid].append([D(r['cantidad']), D(r['precio_compra'])]); ultimo[pid] = D(r['precio_compra'])
    else:
        falta = D(r['cantidad']); valor = Decimal(0)
        for lote in lotes[pid]:
            if falta <= 0: break
            usar = min(falta, lote[0])
            if usar > 0:
                valor += usar * lote[1]; lote[0] -= usar; falta -= usar
        if falta > 0:  # vendido antes de registrar su ingreso: se valora al último costo conocido
            faltantes += 1
            futuro = next((D(i['precio_compra']) for i in ingresos if i['id_producto'] == pid), Decimal(0))
            valor += falta * ultimo.get(pid, futuro)
        costo_linea[r['id_egreso']] = (valor / D(r['cantidad'])).quantize(Decimal('0.0001'))

costo_prom = {}
for pid in idp:
    rest = sum(l[0] for l in lotes[pid] if l[0] > 0)
    val = sum(l[0] * l[1] for l in lotes[pid] if l[0] > 0)
    costo_prom[pid] = (val / rest).quantize(Decimal('0.0001')) if rest > 0 else ultimo.get(pid, Decimal(0))

# ---------- Agrupar ventas e ingresos ----------
ventas = defaultdict(list)
for r in egresos: ventas[r['id_venta']].append(r)
lotes_ing = defaultdict(list)
for r in ingresos: lotes_ing[r['id_ingreso_lote']].append(r)
idv = {k: nuevo() for k in ventas}
idcomp = {k: nuevo() for k in lotes_ing}
egreso_venta = {r['id_egreso']: r['id_venta'] for r in egresos}

# Pagos aplicados por venta (pagos no anulados)
pagos_ok = {r['id_pago'] for r in pagos if r['estado'] != 'ANULADO'}
aplic = defaultdict(lambda: defaultdict(Decimal))  # pago -> venta -> monto
aplicado_venta = defaultdict(Decimal)
for d in pdet:
    v = egreso_venta.get(d['id_egreso_referencia'])
    if v is None: continue
    aplic[d['id_pago']][v] += D(d['monto_aplicado'])
    if d['id_pago'] in pagos_ok: aplicado_venta[v] += D(d['monto_aplicado'])

avisos = []
saldo_venta = {}
for k, ls in ventas.items():
    if ls[0]['tipo_venta'] != 'CREDITO':
        continue
    total = sum(D(x['total_producto']) for x in ls)
    calc = total - aplicado_venta[k]
    anterior = sum(D(x['saldo_pendiente']) for x in ls)
    if calc != anterior:
        avisos.append(f'{k}: saldo en el sistema anterior {anterior}, calculado con los pagos {calc} (se usa el calculado)')
    saldo_venta[k] = max(calc, Decimal(0))

# ---------- Escribir SQL (en partes pequeñas) ----------
# Cada parte es independiente y se puede volver a ejecutar sin duplicar nada:
# los registros se buscan por su código (P0001, C0001, V0001, I0001, AB0001…).
stmts = []   # (titulo, sql)

def bloque(titulo, columnas, filas, sql_insert, por=300):
    for i in range(0, len(filas), por):
        parte = filas[i:i + por]
        vals = ',\n'.join('(' + ', '.join(f) + ')' for f in parte)
        stmts.append((f'{titulo} · {i + 1}-{i + len(parte)} de {len(filas)}',
                      sql_insert.replace('{VALUES}', f'(values\n{vals}\n) v({columnas})')))

bloque('Proveedores', 'codigo, nombre, creado',
       [[L(r['id_proveedor']), L(r['nombre'].strip()), U(r['created_at'])] for r in proveedores],
       """insert into public.proveedores (negocio_id, codigo, nombre, created_at)
select _m.neg, v.codigo, v.nombre, v.creado::timestamptz from _m, {VALUES}
where not exists (select 1 from public.proveedores x where x.negocio_id = _m.neg and x.codigo = v.codigo);""")

bloque('Clientes', 'codigo, nombre, nit, tel, email, dir, cf, creado',
       [[L(r['id_cliente']), L(r['nombre'].strip() or r['id_cliente']), L((limpio(r['nit']) or 'CF').upper().replace('C/F', 'CF')),
         L(limpio(r['telefono'])), L(limpio(r['email'])), L(limpio(r['direccion'])), L(r['id_cliente'] == a.cf), U(r['created_at'])] for r in clientes],
       """insert into public.clientes (negocio_id, codigo, nombre, nit, telefono, email, direccion, es_consumidor_final, created_at)
select _m.neg, v.codigo, v.nombre, v.nit, v.tel, v.email, v.dir, v.cf, v.creado::timestamptz from _m, {VALUES}
where not exists (select 1 from public.clientes x where x.negocio_id = _m.neg and x.codigo = v.codigo);""")

bloque('Productos', 'codigo, nombre, marca, precio, costo, ultimo, activo, creado',
       [[L(r['id_producto']), L(r['nombre_producto'].strip()), L(limpio(r['marca'])), L(D(r['precio_venta'])),
         L(costo_prom[r['id_producto']]), L(ultimo.get(r['id_producto'], Decimal(0))), L(bool(r['activo'])), U(r['created_at'])] for r in productos],
       """insert into public.productos (negocio_id, codigo, nombre, marca, precio_venta, costo_promedio, ultimo_costo, activo, created_at)
select _m.neg, v.codigo, v.nombre, v.marca, v.precio, v.costo, v.ultimo, v.activo, v.creado::timestamptz from _m, {VALUES}
where not exists (select 1 from public.productos x where x.negocio_id = _m.neg and x.codigo = v.codigo);""")

filas = []
for k, ls in sorted(lotes_ing.items()):
    filas.append([L(k), L(ls[0]['id_proveedor']), L(min(x['fecha'] for x in ls)), L(sum(D(x['total_compra']) for x in ls)), U(min(x['created_at'] for x in ls))])
bloque('Ingresos', 'folio, prov, fecha, total, creado', filas,
       """insert into public.compras (negocio_id, sucursal_id, folio, proveedor_id, fecha, total, estado, notas, created_at)
select _m.neg, _m.suc, v.folio, (select id from public.proveedores x where x.negocio_id = _m.neg and x.codigo = v.prov),
       (v.fecha::timestamp at time zone _m.tz), v.total, 'REGISTRADA', 'Migrado del sistema anterior', v.creado::timestamptz
from _m, {VALUES}
where not exists (select 1 from public.compras x where x.negocio_id = _m.neg and x.folio = v.folio);""")

# detalle agrupado por ingreso para que cada ingreso quede completo en una sola parte
filas = []
for k, ls in sorted(lotes_ing.items()):
    for r in ls:
        filas.append([str(len(filas) + 1), L(k), L(r['id_producto']), L(D(r['cantidad'])), L(D(r['precio_compra'])), L(D(r['total_compra'])), L(D(r['precio_venta']))])
def en_grupos(filas, tam, col=1):
    # cortar en bloques sin partir un documento (ingreso o venta) entre dos bloques
    grupos, actual = [], []
    for f in filas:
        if actual and len(actual) >= tam and actual[-1][col] != f[col]:
            grupos.append(actual); actual = []
        actual.append(f)
    if actual: grupos.append(actual)
    return grupos
gs = en_grupos(filas, 400)
for gi, g in enumerate(gs):
    bloque(f'Detalle de ingresos (bloque {gi + 1} de {len(gs)})', 'n, folio, prod, cant, costo, sub, pv', g,
           """insert into public.compra_detalle (compra_id, negocio_id, producto_id, cantidad, costo_unitario, subtotal, precio_venta_nuevo)
    select c.id, _m.neg, p.id, v.cant, v.costo, v.sub, v.pv
    from _m, {VALUES}
    join public.compras c on c.folio = v.folio
    join public.productos p on p.codigo = v.prod and p.negocio_id = c.negocio_id
    where c.negocio_id = _m.neg and not exists (select 1 from public.compra_detalle d where d.compra_id = c.id)
    order by v.n;""", por=10 ** 6)

bloque('Cuentas de crédito', 'cli, limite, dias, saldo, estado, notas, abierta',
       [[L(r['id_cliente']), L(D(r['limite_credito'])), L(r['dias_credito'] or 30),
         L(sum(saldo_venta.get(k, 0) for k, ls in ventas.items() if ls[0]['id_cuenta_credito'] == r['id_cuenta'])),
         L({'BLOQUEADA': 'SUSPENDIDA'}.get(r['estado'], r['estado'])), L(limpio(r['notas'])),
         L(f"{r['fecha_apertura']} 12:00:00" if r['fecha_apertura'] else None)] for r in cuentas],
       """insert into public.cuentas_credito (negocio_id, cliente_id, limite, dias_credito, saldo, estado, notas, created_at)
select _m.neg, c.id, v.limite, v.dias, v.saldo, v.estado, v.notas, coalesce((v.abierta::timestamp at time zone _m.tz), now())
from _m, {VALUES}
join public.clientes c on c.codigo = v.cli
where c.negocio_id = _m.neg and not exists (select 1 from public.cuentas_credito x where x.cliente_id = c.id);""")

orden_ventas = sorted(ventas.items(), key=lambda x: (x[1][0]['fecha'], x[0]))
filas = []
for k, ls in orden_ventas:
    r = ls[0]; cred = r['tipo_venta'] == 'CREDITO'
    venc = max((x['fecha_vencimiento'] for x in ls if x['fecha_vencimiento']), default=None)
    filas.append([L(k), L(r['id_cliente']), L(r['fecha']), L('CR' if cred else 'CO'), L(sum(D(x['total_producto']) for x in ls)),
                  L(saldo_venta.get(k, Decimal(0)) if cred else Decimal(0)), L(venc), U(min(x['created_at'] for x in ls))])
bloque('Ventas', 'folio, cli, fecha, tipo, total, saldo, venc, creado', filas,
       """insert into public.ventas (negocio_id, sucursal_id, folio, cliente_id, fecha, tipo_pago, metodo_pago, subtotal, total,
                           saldo_pendiente, fecha_vencimiento, cuenta_credito_id, estado, created_at)
select _m.neg, _m.suc, v.folio, c.id, (v.fecha::timestamp at time zone _m.tz),
       case v.tipo when 'CR' then 'CREDITO' else 'CONTADO' end, case v.tipo when 'CR' then null else 'EFECTIVO' end,
       v.total, v.total, v.saldo, v.venc::date,
       case v.tipo when 'CR' then (select id from public.cuentas_credito x where x.cliente_id = c.id) end,
       'COMPLETADA', v.creado::timestamptz
from _m, {VALUES}
join public.clientes c on c.codigo = v.cli
where c.negocio_id = _m.neg and not exists (select 1 from public.ventas x where x.negocio_id = _m.neg and x.folio = v.folio);""", por=250)

filas = []
for k, ls in orden_ventas:
    for r in ls:
        filas.append([str(len(filas) + 1), L(k), L(r['id_producto']), L(D(r['cantidad'])), L(D(r['precio_venta'])), L(D(r['total_producto'])), L(costo_linea[r['id_egreso']])])
# cortar sin partir una venta entre dos bloques
grupos, actual = [], []
for f in filas:
    if actual and len(actual) >= 500 and actual[-1][1] != f[1]:
        grupos.append(actual); actual = []
    actual.append(f)
if actual: grupos.append(actual)
for gi, g in enumerate(grupos):
    bloque(f'Detalle de ventas (bloque {gi + 1} de {len(grupos)})', 'n, folio, prod, cant, precio, sub, costo', g,
           """insert into public.venta_detalle (venta_id, negocio_id, producto_id, descripcion, cantidad, precio_lista, precio_unitario, precio_final, subtotal, costo_unitario)
select ve.id, _m.neg, p.id, p.nombre, v.cant, v.precio, v.precio, v.precio, v.sub, v.costo
from _m, {VALUES}
join public.ventas ve on ve.folio = v.folio
join public.productos p on p.codigo = v.prod and p.negocio_id = ve.negocio_id
where ve.negocio_id = _m.neg and not exists (select 1 from public.venta_detalle d where d.venta_id = ve.id)
order by v.n;""", por=10 ** 6)

filas = []
for r in pagos:
    reg = r['fecha_registro'] or r['created_at']
    local = reg - dt.timedelta(hours=6) if reg else None
    fecha = f"{r['fecha_pago']} 12:00:00" if r['fecha_pago'] and (not local or local.date() != r['fecha_pago']) else local
    notas = ' · '.join(x for x in [limpio(r['notas']), f"Recibió: {r['recibido_por']}" if limpio(r['recibido_por']) else None] if x)
    filas.append([L(f"AB{r['id_pago']:04d}"), L(next(c['id_cliente'] for c in cuentas if c['id_cuenta'] == r['id_cuenta'])), L(D(r['monto_pago'])),
                  L(r['metodo_pago'] or 'EFECTIVO'), L(limpio(r['referencia_pago'])), L(fecha),
                  L('ANULADO' if r['estado'] == 'ANULADO' else 'REGISTRADO'), L(notas or None), U(r['created_at'])])
bloque('Pagos de crédito', 'folio, cli, monto, metodo, ref, fecha, estado, notas, creado', filas,
       """insert into public.abonos (negocio_id, folio, cuenta_id, cliente_id, sucursal_id, monto, metodo_pago, referencia, fecha, estado, notas, created_at)
select _m.neg, v.folio, cc.id, c.id, _m.suc, v.monto, v.metodo, v.ref, (v.fecha::timestamp at time zone _m.tz), v.estado, v.notas, v.creado::timestamptz
from _m, {VALUES}
join public.clientes c on c.codigo = v.cli
join public.cuentas_credito cc on cc.cliente_id = c.id
where c.negocio_id = _m.neg and not exists (select 1 from public.abonos x where x.negocio_id = _m.neg and x.folio = v.folio);""")

bloque('Aplicación de pagos', 'abono, venta, monto',
       [[L(f'AB{pid:04d}'), L(v), L(m)] for pid, vs in aplic.items() for v, m in vs.items() if m > 0],
       """insert into public.abono_aplicaciones (abono_id, venta_id, negocio_id, monto)
select ab.id, ve.id, _m.neg, v.monto
from _m, {VALUES}
join public.abonos ab on ab.folio = v.abono
join public.ventas ve on ve.folio = v.venta and ve.negocio_id = ab.negocio_id
where ab.negocio_id = _m.neg and not exists (select 1 from public.abono_aplicaciones x where x.abono_id = ab.id and x.venta_id = ve.id);""")

stmts.append(('Categorías de gastos', 'insert into public.categorias_gasto (negocio_id, nombre, descripcion, tipo, frecuencia, es_fijo, activo)\nselect _m.neg, v.nombre, v.descr, v.tipo, v.frec, v.fijo, v.activo from _m, (values\n' +
  ',\n'.join(f"({L(c['nombre'].strip())}, {L(limpio(c['descripcion']))}, {L(c['tipo'])}, {L(c['frecuencia'] or 'UNICO')}, {L(bool(c['es_fijo']))}, {L(bool(c['activo']))})" for c in cats) +
  '\n) v(nombre, descr, tipo, frec, fijo, activo)\non conflict (negocio_id, nombre) do nothing;'))
nombre_cat = {c['id_categoria']: c['nombre'].strip() for c in cats}
bloque('Gastos', 'cat, concepto, monto, fecha, metodo, ref, prov, nit, per, ded, estado, motivo, notas, creado',
       [[L(nombre_cat.get(g['id_categoria'], 'Otros Gastos')), L(limpio(g['descripcion']) or limpio(g['concepto'])), L(D(g['monto'])), L(g['fecha_gasto']),
         L(g['metodo_pago'] or 'EFECTIVO'), L(limpio(g['referencia_pago'])), L(limpio(g['proveedor'])), L(limpio(g['nit_proveedor'])),
         L(g['periodicidad'] or 'UNICO'), L(bool(g['es_deducible'])), L('ANULADO' if g['estado'] == 'ANULADO' else 'REGISTRADO'),
         L('Anulado en el sistema anterior' if g['estado'] == 'ANULADO' else None),
         L(' · '.join(x for x in [limpio(g['notas']), f"Registró: {g['registrado_por']}" if limpio(g['registrado_por']) else None] if x) or None),
         U(g['created_at'])] for g in gastos],
       """insert into public.gastos (negocio_id, sucursal_id, categoria_id, concepto, monto, fecha, metodo_pago, referencia, proveedor, nit_proveedor,
                           periodicidad, es_deducible, estado, motivo_anulacion, notas, created_at)
select _m.neg, _m.suc, (select id from public.categorias_gasto c where c.negocio_id = _m.neg and c.nombre = v.cat), v.concepto, v.monto, v.fecha::date,
       v.metodo, v.ref, v.prov, v.nit, v.per, v.ded, v.estado, v.motivo, v.notas, v.creado::timestamptz
from _m, {VALUES}
where not exists (select 1 from public.gastos x where x.negocio_id = _m.neg and x.created_at = v.creado::timestamptz and x.monto = v.monto);""")

def num(cod, pref):
    try: return int(cod[len(pref):])
    except Exception: return 0
sec = {
    'producto': max((num(r['id_producto'], 'P') for r in productos), default=0),
    'cliente': max((num(r['id_cliente'], 'C') for r in clientes), default=0),
    'proveedor': max((num(r['id_proveedor'], 'PR') for r in proveedores), default=0),
    'compra': max((num(k, 'I') for k in lotes_ing), default=0),
    'venta': max((num(k, 'V') for k in ventas), default=0),
    'abono': max((r['id_pago'] for r in pagos), default=0),
}
esperado = {'productos': len(productos), 'clientes': len(clientes), 'proveedores': len(proveedores), 'compras': len(lotes_ing),
            'compra_detalle': len(ingresos), 'cuentas_credito': len(cuentas), 'ventas': len(ventas), 'venta_detalle': len(egresos),
            'abonos': len(pagos), 'gastos': len(gastos)}

FINAL = """
-- ¿Están completas todas las partes anteriores?
do $$
declare v_neg uuid := (select neg from _m); v_falta text := '';
begin
""" + ''.join(f"""  if (select count(*) from public.{t} where negocio_id = v_neg) < {n} then v_falta := v_falta || ' {t} ' || (select count(*) from public.{t} where negocio_id = v_neg) || '/{n};'; end if;
""" for t, n in esperado.items()) + """  if v_falta <> '' then
    raise exception 'Faltan datos de partes anteriores:%. Ejecuta las partes que falten (se pueden repetir sin duplicar) y luego esta.', v_falta;
  end if;
end $$;

-- Kardex: se reconstruye completo (cada ingreso y cada venta, en orden de fecha)
delete from public.movimientos m using _m where m.negocio_id = _m.neg;
delete from public.stock s using _m where s.negocio_id = _m.neg;
insert into public.movimientos (negocio_id, sucursal_id, producto_id, tipo, cantidad, saldo, costo_unitario,
                                documento_tipo, documento_id, folio, motivo, created_at)
select _m.neg, _m.suc, x.producto_id, x.tipo, x.cant,
       sum(x.cant) over (partition by x.producto_id order by x.fecha, x.orden, x.folio, x.linea rows unbounded preceding),
       x.costo, x.doc_tipo, x.doc_id, x.folio, 'Migrado del sistema anterior', x.fecha
from _m, (
  select d.producto_id, 'COMPRA' as tipo, d.cantidad as cant, d.costo_unitario as costo, 'compra' as doc_tipo,
         c.id as doc_id, c.folio, c.fecha, 0 as orden, d.linea
  from public.compra_detalle d join public.compras c on c.id = d.compra_id, _m m where c.negocio_id = m.neg
  union all
  select d.producto_id, 'VENTA', -d.cantidad, d.costo_unitario, 'venta', v.id, v.folio, v.fecha, 1, 0
  from public.venta_detalle d join public.ventas v on v.id = d.venta_id, _m m where v.negocio_id = m.neg
) x
order by x.fecha, x.orden, x.folio, x.linea;

insert into public.stock (negocio_id, sucursal_id, producto_id, cantidad)
select _m.neg, _m.suc, mv.producto_id, sum(mv.cantidad)
from _m join public.movimientos mv on mv.negocio_id = _m.neg
group by _m.neg, _m.suc, mv.producto_id;

-- Folios: continúan donde se quedó el sistema anterior
insert into public.secuencias (negocio_id, clave, valor) select _m.neg, v.clave, v.valor from _m, (values """ + \
    ', '.join(f"('{k}', {v})" for k, v in sec.items()) + """) v(clave, valor)
on conflict (negocio_id, clave) do update set valor = greatest(public.secuencias.valor, excluded.valor);
delete from public.secuencias s using _m where s.negocio_id = _m.neg and s.clave = 'migracion';
drop table if exists public._migracion;
"""

RESUMEN = """
-- =====================================================================
--  RESUMEN — compáralo con lo que muestra el sistema anterior
-- =====================================================================
select n.codigo,
  (select count(*) from public.productos x where x.negocio_id = n.id)                          as productos,
  (select count(*) from public.clientes x where x.negocio_id = n.id)                           as clientes,
  (select count(*) from public.compras x where x.negocio_id = n.id)                            as ingresos,
  (select coalesce(sum(total), 0) from public.compras x where x.negocio_id = n.id)             as total_comprado,
  (select count(*) from public.ventas x where x.negocio_id = n.id)                             as ventas,
  (select coalesce(sum(total), 0) from public.ventas x where x.negocio_id = n.id)              as total_vendido,
  (select coalesce(sum(saldo), 0) from public.cuentas_credito x where x.negocio_id = n.id)     as por_cobrar,
  (select coalesce(sum(monto), 0) from public.abonos x where x.negocio_id = n.id and x.estado = 'REGISTRADO') as pagos_recibidos,
  (select coalesce(sum(cantidad), 0) from public.stock x where x.negocio_id = n.id)            as unidades_inventario,
  (select count(*) from public.stock s where s.negocio_id = n.id and s.cantidad <>
     (select coalesce(sum(m.cantidad), 0) from public.movimientos m where m.sucursal_id = s.sucursal_id and m.producto_id = s.producto_id)) as errores_kardex
from public.negocios n order by n.codigo;
"""

import re as _re
def aux(t):
    t = _re.sub(r'from _m([ ,\n])', r'from public._migracion _m\1', t)
    t = t.replace('using _m ', 'using public._migracion _m ').replace(', _m m ', ', public._migracion m ')
    return t.replace('(select neg from _m)', '(select neg from public._migracion)')

def cabecera(k, total, contenido, primera):
    chequeo = """  -- Primera parte: el negocio debe estar vacío (o con una migración a medias)
  if not exists (select 1 from public.secuencias where negocio_id = v_neg and clave = 'migracion') then
    if exists (select 1 from public.productos where negocio_id = v_neg)
       or exists (select 1 from public.ventas where negocio_id = v_neg)
       or exists (select 1 from public.clientes where negocio_id = v_neg) then
      raise exception 'El negocio ya tiene datos. Ejecuta primero LIMPIAR_NEGOCIO.sql';
    end if;
    insert into public.secuencias (negocio_id, clave, valor) values (v_neg, 'migracion', 1);
  end if;""" if primera else """  if not exists (select 1 from public.secuencias where negocio_id = v_neg and clave = 'migracion')
     and not exists (select 1 from public.productos where negocio_id = v_neg) then
    raise exception 'Primero ejecuta la parte 1 (MIGRAR_DATOS_1.sql).';
  end if;"""
    return f"""-- =====================================================================
--  MIGRACIÓN DE DATOS DEL SISTEMA ANTERIOR — PARTE {k} DE {total}
--  {contenido}
--
--  Ejecuta las partes EN ORDEN (1, 2, 3 …) en Supabase → SQL Editor.
--  Si una parte falla o la ejecutas dos veces no pasa nada: no duplica datos.
--  Si tienes varios negocios cambia AUTO por el código del negocio.
-- =====================================================================
begin;

-- Tabla auxiliar con el negocio elegido (se borra al terminar la parte final).
-- Sin políticas de acceso: la API no la puede leer.
create table if not exists public._migracion (neg uuid, suc uuid, tz text);
alter table public._migracion enable row level security;
revoke all on public._migracion from anon, authenticated;

do $$
declare
  v_codigo text := 'AUTO';            -- <<< cambia AUTO por el código si tienes varios negocios
  v_neg uuid; v_suc uuid; v_tz text; v_lista text;
begin
  if upper(v_codigo) = 'AUTO' then
    if (select count(*) from public.negocios) <> 1 then
      select string_agg(codigo, ', ') into v_lista from public.negocios;
      raise exception 'Hay varios negocios (%). Escribe el código en la línea v_codigo.', v_lista;
    end if;
    select id, zona_horaria into v_neg, v_tz from public.negocios;
  else
    select id, zona_horaria into v_neg, v_tz from public.negocios where codigo = lower(trim(v_codigo));
    if v_neg is null then raise exception 'No existe el negocio con código %', v_codigo; end if;
  end if;
  select id into v_suc from public.sucursales where negocio_id = v_neg order by es_principal desc, created_at limit 1;
  if v_suc is null then raise exception 'El negocio no tiene sucursales'; end if;
{chequeo}
  delete from public._migracion;
  insert into public._migracion (neg, suc, tz) values (v_neg, v_suc, v_tz);
end $$;
"""

# Empaquetar en partes de tamaño máximo
limite = a.max_kb * 1024
partes, actual, tam = [], [], 0
for t, sql in stmts:
    b = len(sql.encode('utf-8'))
    if actual and tam + b > limite:
        partes.append(actual); actual, tam = [], 0
    actual.append((t, sql)); tam += b
if actual: partes.append(actual)
total = len(partes) + 1
archivos = []
for k, parte in enumerate(partes, 1):
    temas = []
    for t, _ in parte:
        base = t.split(' · ')[0].split(' (bloque')[0]
        if base not in temas: temas.append(base)
    texto = cabecera(k, total, 'Contenido: ' + ', '.join(temas), k == 1) + '\n'.join(f'\n-- {t}\n{sql}' for t, sql in parte) + '\n\ncommit;\n'
    if k == 1:
        texto += f"\nselect 'Parte 1 de {total} lista. Ahora ejecuta MIGRAR_DATOS_2.sql' as siguiente_paso;\n"
    else:
        texto += f"\nselect 'Parte {k} de {total} lista. Ahora ejecuta MIGRAR_DATOS_{k + 1}.sql' as siguiente_paso;\n"
    nombre = f'{a.salida}_{k}.sql'
    open(nombre, 'w', encoding='utf-8').write(aux(texto)); archivos.append(nombre)
nombre = f'{a.salida}_{total}.sql'
open(nombre, 'w', encoding='utf-8').write(aux(cabecera(total, total, 'Contenido: inventario (kardex y stock), folios y resumen final', False) + FINAL + '\ncommit;\n' + RESUMEN))
archivos.append(nombre)

tot_v = sum(D(r['total_producto']) for r in egresos)
tot_c = sum(D(r['total_compra']) for r in ingresos)
stock_total = sum(D(r['cantidad']) for r in ingresos) - sum(D(r['cantidad']) for r in egresos)
for f in archivos:
    import os
    print(f'{f}: {os.path.getsize(f) // 1024} KB')
print(f'Productos {len(productos)} · Clientes {len(clientes)} · Proveedores {len(proveedores)}')
print(f'Ingresos {len(lotes_ing)} (Q{tot_c}) · Ventas {len(ventas)} (Q{tot_v}) · Crédito por cobrar Q{sum(saldo_venta.values())}')
print(f'Pagos {len(pagos)} (Q{sum(D(r["monto_pago"]) for r in pagos if r["estado"] != "ANULADO")}) · Gastos {len(gastos)}')
print(f'Unidades en inventario {stock_total} · Ventas valoradas sin ingreso previo: {faltantes}')
print('Folios:', sec)
for x in avisos: print('AVISO', x)
