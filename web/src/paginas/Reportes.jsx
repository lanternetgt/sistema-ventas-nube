import { Fragment, useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { Chart, BarController, BarElement, LineController, LineElement, PointElement, CategoryScale, LinearScale, Legend, Tooltip, Filler } from 'chart.js'
import { useSesion } from '../lib/sesion'
import { rpc } from '../lib/supabase'
import { dinero, fechaHora, cantidad as fmtCant } from '../lib/formato'
import { dma, hoyISO, inicioDia, sumarDias } from '../lib/fechas'
import { Aviso, Boton, Campo, InputFecha, Cargando, Input, Modal, Select, Tarjeta, claseTd, claseTh } from '../componentes/ui'
import Tabla from '../componentes/Tabla'

Chart.register(BarController, BarElement, LineController, LineElement, PointElement, CategoryScale, LinearScale, Legend, Tooltip, Filler)

// Configuración del día (igual que el sistema anterior: se guarda en este navegador)
function leerConfig() {
  try {
    const c = JSON.parse(localStorage.getItem('resumen_config') || '{}')
    return { contable: Boolean(c.contable), hora: Number.isInteger(c.hora) ? c.hora : 16, credito: c.credito !== false, pagos: c.pagos !== false }
  } catch {
    return { contable: false, hora: 16, credito: true, pagos: true }
  }
}

// Rango consultado, igual que el sistema anterior (resumen.html):
//  - Día natural: de la fecha inicio 00:00 a la fecha fin 23:59:59.
//  - Día contable: ventas desde la fecha inicio a la hora de cierre (16:00:01) hasta la fecha fin
//    a la hora de cierre (16:00:00); los pagos por su fecha, del día siguiente al inicial hasta el final.
function rango(desde, hasta, cfg) {
  if (!cfg.contable) return { ini: inicioDia(desde), fin: inicioDia(sumarDias(hasta, 1)), pIni: null, pFin: null }
  const ini = inicioDia(desde, cfg.hora)
  ini.setSeconds(1)
  const fin = inicioDia(hasta, cfg.hora)
  fin.setSeconds(1)
  return { ini, fin, pIni: inicioDia(sumarDias(desde, 1)), pFin: inicioDia(sumarDias(hasta, 1)) }
}
// Fechas por defecto (igual que el sistema anterior): en día contable, antes del cierre es ayer→hoy; después, hoy→mañana
function fechasPorDefecto(cfg) {
  const hoy = hoyISO()
  if (!cfg.contable) return [hoy, hoy]
  return new Date().getHours() >= cfg.hora ? [hoy, sumarDias(hoy, 1)] : [sumarDias(hoy, -1), hoy]
}
const p2 = (x) => String(x).padStart(2, '0')
const textoFecha = (d) => `${p2(d.getDate())}/${p2(d.getMonth() + 1)}/${d.getFullYear()} ${p2(d.getHours())}:${p2(d.getMinutes())}:${p2(d.getSeconds())}`

function Grafico({ tipo, datos, opciones, alto = 300 }) {
  const ref = useRef(null)
  useEffect(() => {
    const g = new Chart(ref.current, { type: tipo, data: datos, options: { responsive: true, maintainAspectRatio: false, ...opciones } })
    return () => g.destroy()
  }, [tipo, datos, opciones])
  return (
    <div style={{ height: alto }}>
      <canvas ref={ref} />
    </div>
  )
}

function Tarjetita({ color, icono, titulo, valor, children }) {
  return (
    <div className={`rounded-xl bg-gradient-to-br ${color} p-6 text-white shadow-lg`}>
      <div className="text-sm font-medium opacity-90">
        {icono} {titulo}
      </div>
      <div className="my-1 text-3xl font-bold">{valor}</div>
      <div className="text-sm opacity-90">{children}</div>
    </div>
  )
}

function Cifra({ titulo, valor, nota, clase = 'text-gray-800', grande = true }) {
  return (
    <div className="rounded-lg bg-white p-4 shadow-sm">
      <div className="text-sm text-gray-600">{titulo}</div>
      <div className={`${grande ? 'text-2xl' : 'text-xl'} font-bold ${clase}`}>{valor}</div>
      <div className={`${grande ? 'text-sm' : 'text-xs'} text-gray-500`}>{nota}</div>
    </div>
  )
}

const PAGO = { CONTADO: ['Contado', 'bg-green-100 text-green-700'], CREDITO: ['Crédito', 'bg-purple-100 text-purple-700'], CUOTAS: ['Cuotas', 'bg-blue-100 text-blue-700'] }

export default function Reportes() {
  const s = useSesion()
  const m = s.moneda
  const [cfg, setCfg] = useState(leerConfig)
  const [verCfg, setVerCfg] = useState(false)
  const [desde, setDesde] = useState(() => fechasPorDefecto(leerConfig())[0])
  const [hasta, setHasta] = useState(() => fechasPorDefecto(leerConfig())[1])
  const [todas, setTodas] = useState(false) // todas las sucursales
  const [r, setR] = useState(null)
  const [error, setError] = useState('')
  const [cargando, setCargando] = useState(false)
  const [abierta, setAbierta] = useState(null)

  const cargar = useCallback(
    async (d = desde, h = hasta) => {
      if (d > h) return setError('La fecha inicio no puede ser mayor que la fecha fin')
      const { ini, fin, pIni, pFin } = rango(d, h, cfg)
      setCargando(true)
      try {
        setR(
          await rpc('resumen_periodo', {
            p_desde: ini.toISOString(),
            p_hasta: fin.toISOString(),
            p_sucursal: todas ? null : s.sucursalId,
            p_desfase_min: 0,
            p_pagos_desde: pIni ? pIni.toISOString() : null,
            p_pagos_hasta: pFin ? pFin.toISOString() : null,
          }),
        )
        setError('')
      } catch (e) {
        setError(e.message)
      } finally {
        setCargando(false)
      }
    },
    [desde, hasta, cfg, todas, s.sucursalId],
  )
  useEffect(() => {
    cargar()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [cfg, todas, s.sucursalId])

  // Botones Ayer / Hoy: en día contable el rango va de un día al siguiente (igual que antes)
  const dia = (n) => {
    const f = sumarDias(hoyISO(), n)
    const h = cfg.contable ? sumarDias(f, 1) : f
    setDesde(f)
    setHasta(h)
    cargar(f, h)
  }

  // Cifras con las mismas fórmulas del sistema anterior (resumen.html):
  //  - Inversión: costo de TODO lo vendido en el período (contado y crédito), aunque se oculte el crédito.
  //  - Ganancia neta: (contado − su inversión) + ganancia de los pagos recibidos.
  //  - Dinero en caja: contado + pagos (si se incluyen).
  //  - N° transacciones: productos (líneas) vendidos en el período.
  //  - Saldo pendiente: de las ventas a crédito del período, menos los pagos del período.
  const c = useMemo(() => {
    if (!r) return null
    const n = (x) => Number(x || 0)
    const contado = n(r.contado.total)
    const credito = cfg.credito ? n(r.credito.total) : 0
    const pagos = cfg.pagos ? n(r.pagos.total) : 0
    const costoContado = n(r.contado.costo)
    const costo = costoContado + n(r.credito.costo)
    const ganPagos = n(r.pagos.ganancia)
    const ganContado = contado - costoContado
    return {
      contado, credito, pagos, costo, ganPagos, ganContado,
      caja: contado + pagos,
      neta: ganContado + ganPagos,
      transacciones: n(r.lineas ?? n(r.contado.cantidad) + n(r.credito.cantidad)),
      ventas: n(r.contado.cantidad) + n(r.credito.cantidad),
      ingresos: contado + credito,
      saldo: n(r.saldo_pendiente.total),
      clientes: n(r.saldo_pendiente.clientes),
      saldoActual: r.saldo_actual ? n(r.saldo_actual.total) : null,
      gastos: n(r.gastos),
    }
  }, [r, cfg])

  const ventas = useMemo(() => (r?.ventas || []).filter((v) => cfg.credito || v.tipo_pago !== 'CREDITO'), [r, cfg.credito])
  const { ini, fin } = rango(desde, hasta, cfg)
  const finVisible = cfg.contable ? new Date(fin.getTime() - 1000) : new Date(fin.getTime() - 1000)

  const datosDia = useMemo(() => {
    const d = r?.por_dia || []
    const ds = [
      { label: `Ventas Contado (${m})`, data: d.map((x) => Number(x.contado)), borderColor: 'rgb(59,130,246)', backgroundColor: 'rgba(59,130,246,0.2)', fill: true, tension: 0.3 },
    ]
    if (cfg.pagos) ds.push({ label: `Pagos Recibidos (${m})`, data: d.map((x) => Number(x.pagos)), borderColor: 'rgb(34,197,94)', backgroundColor: 'rgba(34,197,94,0.15)', borderDash: [5, 5], fill: true, tension: 0.3 })
    if (cfg.credito) ds.push({ label: `Ventas Crédito (${m})`, data: d.map((x) => Number(x.credito)), borderColor: 'rgb(168,85,247)', backgroundColor: 'rgba(168,85,247,0.1)', tension: 0.3 })
    return { labels: d.map((x) => x.dia.slice(8, 10) + '/' + x.dia.slice(5, 7)), datasets: ds }
  }, [r, cfg, m])
  const opcDia = useMemo(
    () => ({ plugins: { legend: { position: 'top' } }, scales: { y: { beginAtZero: true, title: { display: true, text: `Ventas (${m})` } }, x: { title: { display: true, text: 'Fecha' } } } }),
    [m],
  )
  const datosTop = useMemo(() => {
    const t = (r?.top_productos || []).slice(0, 10)
    return {
      labels: t.map((x) => (x.producto.length > 28 ? x.producto.slice(0, 26) + '…' : x.producto)),
      datasets: [{ label: `Total vendido (${m})`, data: t.map((x) => Number(x.total)), backgroundColor: 'rgba(139,92,246,0.7)', borderRadius: 4 }],
    }
  }, [r, m])
  const opcTop = useMemo(() => ({ indexAxis: 'y', plugins: { legend: { display: false } }, scales: { x: { beginAtZero: true } } }), [])

  const etiquetaModo = cfg.contable
    ? `🕓 Día Contable (cierre ${String(cfg.hora).padStart(2, '0')}:00)`
    : '📅 Día Natural (00:00 - 23:59)'

  return (
    <Tarjeta
      titulo={
        <span>
          <span className="flex items-center gap-2">📊 Resumen de Ventas</span>
          <span className="mt-1 inline-block rounded-full border border-blue-300 bg-blue-100 px-3 py-0.5 text-sm font-semibold text-blue-800">{etiquetaModo}</span>
        </span>
      }
      acciones={
        <Boton variante="secundario" className="!border-0 !bg-gray-100" onClick={() => setVerCfg(true)}>
          ⚙️ Configurar
        </Boton>
      }
    >
      <div className="mb-6 rounded-lg bg-gray-50 p-4">
        <h3 className="mb-3 font-semibold text-gray-700">Filtro de Fechas</h3>
        <div className="grid grid-cols-1 items-end gap-4 md:grid-cols-5">
          <Campo etiqueta="Fecha Inicio">
            <InputFecha value={desde} onChange={(e) => setDesde(e.target.value)} />
          </Campo>
          <Campo etiqueta="Fecha Fin">
            <InputFecha value={hasta} onChange={(e) => setHasta(e.target.value)} />
          </Campo>
          <button className="rounded-lg bg-gray-200 px-4 py-2 text-gray-700 hover:bg-gray-300" onClick={() => dia(-1)}>📅 Ayer</button>
          <button className="rounded-lg bg-blue-500 px-4 py-2 text-white hover:bg-blue-600" onClick={() => dia(0)}>📅 Hoy</button>
          <button className="rounded-lg bg-blue-600 px-4 py-2 text-white hover:bg-blue-700 disabled:opacity-60" disabled={cargando} onClick={() => cargar()}>
            🔄 {cargando ? 'Cargando…' : 'Actualizar Resumen'}
          </button>
        </div>
        <div className="mt-2 text-sm text-gray-600">
          Mostrando datos del {textoFecha(ini)} al {textoFecha(finVisible)}
          {(!cfg.credito || !cfg.pagos || todas) && (
            <span className="ml-2 text-xs text-blue-700">
              ({[!cfg.credito && 'sin ventas a crédito', !cfg.pagos && 'sin pagos recibidos', todas && 'todas las sucursales'].filter(Boolean).join(', ')})
            </span>
          )}
        </div>
      </div>

      <Aviso>{error}</Aviso>
      {!c ? (
        <Cargando />
      ) : (
        <>
          <div className="mb-6 grid grid-cols-1 gap-4 sm:grid-cols-2 lg:grid-cols-4">
            <Tarjetita color="from-green-500 to-emerald-600" icono="💰" titulo="Dinero Real en Caja" valor={dinero(c.caja, m)}>
              <div>Contado: {dinero(c.contado, m)}</div>
              <div>Pagos: {dinero(c.pagos, m)}</div>
            </Tarjetita>
            <Tarjetita color="from-red-500 to-red-600" icono="📦" titulo="Inversión del Período" valor={dinero(c.costo, m)}>Costo de ventas del período</Tarjetita>
            <Tarjetita color="from-purple-500 to-purple-600" icono="📈" titulo="Ganancia Neta" valor={dinero(c.neta, m)}>Contado + Ganancia de pagos</Tarjetita>
            <Tarjetita color="from-blue-500 to-blue-600" icono="🛒" titulo="N° Transacciones" valor={c.transacciones}>
              Productos vendidos en {c.ventas} {c.ventas === 1 ? 'venta' : 'ventas'}
            </Tarjetita>
            <Tarjetita color="from-cyan-500 to-cyan-600" icono="💵" titulo="Ventas al Contado" valor={dinero(c.contado, m)}>
              {r.contado.cantidad} ventas{Number(r.contado.cuotas_total) > 0 && ` · cuotas ${dinero(r.contado.cuotas_total, m)}`}
            </Tarjetita>
            <Tarjetita color="from-orange-500 to-orange-600" icono="📝" titulo="Ventas a Crédito" valor={dinero(c.credito, m)}>
              {cfg.credito ? `${r.credito.cantidad} ventas · cuentas por cobrar` : 'No incluidas'}
            </Tarjetita>
            <Tarjetita color="from-lime-500 to-green-600" icono="💰" titulo="Pagos Recibidos" valor={dinero(c.pagos, m)}>
              {cfg.pagos ? `${r.pagos.cantidad} pagos en el período` : 'No incluidos'}
            </Tarjetita>
            <Tarjetita color="from-amber-500 to-amber-600" icono="📋" titulo="Saldo Pendiente Total" valor={dinero(c.saldo, m)}>
              {c.clientes} clientes con deuda (ventas del período)
              {c.saldoActual != null && <div className="mt-1 opacity-90">Total por cobrar hoy: {dinero(c.saldoActual, m)}</div>}
            </Tarjetita>
          </div>

          <div className="mb-8 grid grid-cols-1 gap-8 lg:grid-cols-2">
            <div>
              <h3 className="mb-4 text-lg font-semibold">Ventas Contado vs Pagos por Día</h3>
              <Grafico tipo="line" datos={datosDia} opciones={opcDia} />
            </div>
            <div>
              <h3 className="mb-4 text-lg font-semibold">Top 10 Productos Más Vendidos</h3>
              {r.top_productos.length ? <Grafico tipo="bar" datos={datosTop} opciones={opcTop} /> : <p className="py-24 text-center text-gray-500">Sin productos vendidos</p>}
            </div>
          </div>

          {ventas.length === 0 ? (
            <p className="py-10 text-center text-gray-500">No hay ventas en el período seleccionado</p>
          ) : (
            <div className="mb-8">
              <h3 className="mb-4 text-lg font-semibold">Ventas del Período (por Orden)</h3>
              <div className="overflow-x-auto rounded-lg border">
                <Tabla className="w-full" exportar="Resumen - ventas">
                  <thead className="bg-gray-50">
                    <tr>
                      <th className={claseTh}>Orden</th>
                      <th className={claseTh}>Fecha</th>
                      <th className={claseTh}>Cliente</th>
                      <th className={claseTh}>Vendedor</th>
                      <th className={claseTh}>Pago</th>
                      <th className={`${claseTh} text-right`}>Total</th>
                      <th className={`${claseTh} text-right`}>Inversión</th>
                      <th className={`${claseTh} text-right`}>Ganancia</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y">
                    {ventas.map((v) => (
                      <Fragment key={v.id}>
                        <tr className="cursor-pointer hover:bg-gray-50" onClick={() => setAbierta(abierta === v.id ? null : v.id)}>
                          <td className={`${claseTd} font-medium text-blue-600`}>{abierta === v.id ? '▾' : '▸'} {v.folio}</td>
                          <td className={claseTd}>{fechaHora(v.fecha)}</td>
                          <td className={claseTd}>{v.cliente}</td>
                          <td className={claseTd}>{v.vendedor}</td>
                          <td className={claseTd}>
                            <span className={`rounded-full px-2 py-0.5 text-xs font-semibold ${PAGO[v.tipo_pago]?.[1]}`}>
                              {PAGO[v.tipo_pago]?.[0]}{v.tipo_pago === 'CUOTAS' && ` ${v.cuotas}`}
                            </span>
                          </td>
                          <td className={`${claseTd} text-right font-semibold`}>{dinero(v.total, m)}</td>
                          <td className={`${claseTd} text-right text-red-600`}>{dinero(v.costo, m)}</td>
                          <td className={`${claseTd} text-right text-green-700`}>{dinero(v.total - v.costo, m)}</td>
                        </tr>
                        {abierta === v.id && <DetalleVenta venta={v} moneda={m} />}
                      </Fragment>
                    ))}
                  </tbody>
                  <tfoot className="bg-gray-50 font-semibold">
                    <tr>
                      <td className={claseTd} colSpan={5}>{ventas.length} ventas</td>
                      <td className={`${claseTd} text-right`}>{dinero(ventas.reduce((a, v) => a + Number(v.total), 0), m)}</td>
                      <td className={`${claseTd} text-right text-red-600`}>{dinero(ventas.reduce((a, v) => a + Number(v.costo), 0), m)}</td>
                      <td className={`${claseTd} text-right text-green-700`}>{dinero(ventas.reduce((a, v) => a + Number(v.total) - Number(v.costo), 0), m)}</td>
                    </tr>
                  </tfoot>
                </Tabla>
              </div>
            </div>
          )}

          {cfg.pagos && r.lista_pagos.length > 0 && (
            <div className="mb-8 rounded-lg border border-green-200 bg-green-50 p-4">
              <h3 className="mb-3 text-lg font-semibold text-green-800">💰 Pagos de crédito recibidos en el período</h3>
              <div className="overflow-x-auto">
                <Tabla className="w-full text-sm" exportar="Resumen - pagos">
                  <thead>
                    <tr className="text-left text-green-900">
                      <th className="px-2 py-1">Recibo</th>
                      <th className="px-2 py-1">Fecha</th>
                      <th className="px-2 py-1">Cliente</th>
                      <th className="px-2 py-1">Aplicado a</th>
                      <th className="px-2 py-1">Recibió</th>
                      <th className="px-2 py-1 text-right">Monto</th>
                      <th className="px-2 py-1 text-right">Ganancia</th>
                    </tr>
                  </thead>
                  <tbody>
                    {r.lista_pagos.map((p) => (
                      <tr key={p.folio} className="border-t border-green-200">
                        <td className="px-2 py-1 font-medium">{p.folio}</td>
                        <td className="px-2 py-1">{fechaHora(p.fecha)}</td>
                        <td className="px-2 py-1">{p.cliente}</td>
                        <td className="px-2 py-1 text-xs">{p.aplicado.map((a) => `${a.venta} (${dinero(a.monto, m)})`).join(', ')}</td>
                        <td className="px-2 py-1">{p.recibido_por}</td>
                        <td className="px-2 py-1 text-right font-semibold">{dinero(p.monto, m)}</td>
                        <td className="px-2 py-1 text-right text-purple-700">{dinero(p.ganancia, m)}</td>
                      </tr>
                    ))}
                  </tbody>
                </Tabla>
              </div>
            </div>
          )}

          <div className="rounded-xl border border-blue-200 bg-gradient-to-r from-blue-50 to-indigo-50 p-6">
            <h3 className="mb-4 text-lg font-semibold text-gray-800">📊 Resumen Financiero</h3>
            <div className="mb-4 rounded-lg border border-yellow-200 bg-yellow-50 p-4 text-sm text-yellow-800">
              <div className="mb-1 text-base font-medium">⚠️ IMPORTANTE</div>
              Los pagos se contabilizan con su fecha real de pago, no con la fecha de la venta.
              <div>• Inversión se contabiliza en fecha de venta</div>
              <div>• Pagos generan ganancia en fecha de pago</div>
              <div>• Dinero en caja refleja pagos reales recibidos</div>
            </div>
            <div className="mb-4 grid grid-cols-1 gap-4 sm:grid-cols-2 lg:grid-cols-4">
              <Cifra titulo="Ingresos Totales del Período" valor={dinero(c.ingresos, m)} nota="Ventas contado + crédito del período" />
              <Cifra titulo="Efectivo Recibido" valor={dinero(c.caja, m)} nota="Contado + Pagos con fecha real" />
              <Cifra titulo="Resultado del Período" valor={dinero(c.neta, m)} nota="Ganancia contado + ganancia pagos" clase="text-green-600" />
              <Cifra titulo="Cuentas por Cobrar" valor={dinero(c.saldo, m)} nota="De las ventas a crédito del período" clase="text-orange-600" />
            </div>
            <div className="grid grid-cols-1 gap-4 sm:grid-cols-3">
              <Cifra grande={false} titulo="Costo de Ventas del Período" valor={dinero(c.costo, m)} nota="Inversión de ventas del período" clase="text-red-600" />
              <Cifra grande={false} titulo="Ganancia de Pagos" valor={dinero(c.ganPagos, m)} nota="Generada por pagos recibidos" clase="text-purple-600" />
              {s.modulo('gastos') && s.puede('gastos.ver') && (
                <Cifra
                  grande={false}
                  titulo="Gastos Operativos del Período"
                  valor={dinero(c.gastos, m)}
                  nota={`Resultado después de gastos: ${dinero(c.neta - c.gastos, m)}`}
                  clase="text-pink-600"
                />
              )}
            </div>
          </div>
        </>
      )}

      <Modal abierto={verCfg} titulo="⚙️ Configuración del Resumen" onCerrar={() => setVerCfg(false)}>
        <ConfigDia
          cfg={cfg}
          todas={todas}
          variasSucursales={s.sucursales.length > 1}
          onGuardar={(n, t) => {
            if (n.contable !== cfg.contable || n.hora !== cfg.hora) {
              const [a, b] = fechasPorDefecto(n)
              setDesde(a)
              setHasta(b)
            }
            guardar(n)
            setTodas(t)
            setVerCfg(false)
          }}
        />
      </Modal>
    </Tarjeta>
  )

  function guardar(n) {
    localStorage.setItem('resumen_config', JSON.stringify(n))
    setCfg(n)
  }
}

function DetalleVenta({ venta, moneda }) {
  const [items, setItems] = useState(null)
  useEffect(() => {
    rpc('detalle_venta_reporte', { p_venta: venta.id }).then(setItems, () => setItems([]))
  }, [venta.id])
  return (
    <tr>
      <td colSpan={8} className="bg-blue-50/50 px-8 py-3">
        {!items ? (
          <span className="text-sm text-gray-500">Cargando…</span>
        ) : (
          <Tabla className="w-full text-sm">
            <thead>
              <tr className="text-left text-gray-600">
                <th className="py-1">Producto</th>
                <th className="py-1 text-right">Cantidad</th>
                <th className="py-1 text-right">Precio</th>
                <th className="py-1 text-right">Subtotal</th>
                <th className="py-1 text-right">Costo</th>
              </tr>
            </thead>
            <tbody>
              {items.map((it, i) => {
                const cant = Number(it.cantidad) - Number(it.cantidad_devuelta)
                return (
                  <tr key={i} className="border-t border-blue-100">
                    <td className="py-1">
                      {it.descripcion}
                      {Number(it.cantidad_devuelta) > 0 && <span className="ml-2 text-xs text-red-600">(devuelto {fmtCant(it.cantidad_devuelta)})</span>}
                    </td>
                    <td className="py-1 text-right">{fmtCant(cant)}</td>
                    <td className="py-1 text-right">{dinero(it.precio_final, moneda)}</td>
                    <td className="py-1 text-right">{dinero(cant * it.precio_final, moneda)}</td>
                    <td className="py-1 text-right text-red-600">{dinero(cant * (it.costo_unitario || 0), moneda)}</td>
                  </tr>
                )
              })}
            </tbody>
          </Tabla>
        )}
      </td>
    </tr>
  )
}

function ConfigDia({ cfg, todas, variasSucursales, onGuardar }) {
  const [f, setF] = useState(cfg)
  const [t, setT] = useState(todas)
  return (
    <div className="space-y-4">
      <div className="text-sm font-semibold text-gray-700">Tipo de día</div>
      <label className="flex items-start gap-3 rounded-lg border p-3">
        <input type="radio" checked={!f.contable} onChange={() => setF({ ...f, contable: false })} className="mt-1" />
        <span>
          <span className="font-medium">📅 Día natural</span>
          <span className="block text-sm text-gray-500">De 00:00 a 23:59 de cada día.</span>
        </span>
      </label>
      <label className="flex items-start gap-3 rounded-lg border p-3">
        <input type="radio" checked={f.contable} onChange={() => setF({ ...f, contable: true })} className="mt-1" />
        <span className="flex-1">
          <span className="font-medium">🕓 Día contable</span>
          <span className="block text-sm text-gray-500">
            De la hora de cierre de la fecha inicio a la hora de cierre de la fecha fin (por ejemplo, del 13 a las 16:00 al 14 a las 16:00).
          </span>
          {f.contable && (
            <Campo etiqueta="Hora de cierre" className="mt-2 w-40">
              <Select value={f.hora} onChange={(e) => setF({ ...f, hora: Number(e.target.value) })}>
                {Array.from({ length: 23 }, (_, i) => i + 1).map((h) => (
                  <option key={h} value={h}>{String(h).padStart(2, '0')}:00</option>
                ))}
              </Select>
            </Campo>
          )}
        </span>
      </label>
      <div className="border-t pt-4 text-sm font-semibold text-gray-700">Qué incluir</div>
      <label className="flex items-center gap-3 text-sm">
        <input type="checkbox" className="h-4 w-4" checked={f.credito} onChange={(e) => setF({ ...f, credito: e.target.checked })} /> Incluir ventas a crédito
      </label>
      <label className="flex items-center gap-3 text-sm">
        <input type="checkbox" className="h-4 w-4" checked={f.pagos} onChange={(e) => setF({ ...f, pagos: e.target.checked })} /> Incluir pagos recibidos
      </label>
      {variasSucursales && (
        <label className="flex items-center gap-3 text-sm">
          <input type="checkbox" className="h-4 w-4" checked={t} onChange={(e) => setT(e.target.checked)} /> Todas las sucursales
        </label>
      )}
      <p className="text-xs text-gray-500">Esta configuración se guarda en este dispositivo.</p>
      <div className="flex justify-end">
        <Boton onClick={() => onGuardar(f, t)}>Guardar</Boton>
      </div>
    </div>
  )
}
