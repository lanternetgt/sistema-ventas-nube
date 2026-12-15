import { useEffect, useMemo, useRef, useState } from 'react'
import { ArcElement, BarController, BarElement, CategoryScale, Chart, DoughnutController, Legend, LinearScale, Tooltip } from 'chart.js'
import { useSesion } from '../lib/sesion'
import { rpc } from '../lib/supabase'
import { cantidad as fmtCant, dinero } from '../lib/formato'
import { RANGOS, finDia, hoyISO, inicioDia, sumarDias } from '../lib/fechas'
import { exportarTablaExcel } from '../lib/excel'
import { BotonExcel } from '../componentes/Tabla'
import { Aviso, Campo, InputFecha, Input, Modal, Tarjeta } from '../componentes/ui'

Chart.register(BarController, BarElement, DoughnutController, ArcElement, CategoryScale, LinearScale, Legend, Tooltip)

/*
 * Estadísticas por cliente y por producto (antes resumen_ventas.html).
 * La ganancia usa PEPS/FIFO global: el servidor reparte los lotes de ingreso
 * entre las ventas del período en orden de fecha (estadisticas_ventas).
 */

const COLORES = ['#3b82f6', '#10b981', '#f59e0b', '#ef4444', '#8b5cf6', '#ec4899', '#14b8a6', '#f97316', '#6366f1', '#84cc16']
const norm = (t) => String(t || '').normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase().trim()
const diaLocal = (iso) => hoyISO(new Date(iso))
const dmy = (iso) => diaLocal(iso).split('-').reverse().join('/')
const pct = (g, m) => (m > 0 ? (g / m) * 100 : null)

const RAPIDOS = [
  ['Hoy', RANGOS.hoy],
  ['7 días', RANGOS['7dias']],
  ['30 días', () => [sumarDias(hoyISO(), -29), hoyISO()]],
  ['Este mes', RANGOS.mes],
  ['Este año', () => [`${hoyISO().slice(0, 4)}-01-01`, hoyISO()]],
]

const COLS = {
  cliente: [
    ['nombre', 'Cliente'],
    ['codigo', 'Código'],
    ['telefono', 'Teléfono'],
    ['ventas', 'Compras', 'Ventas (folios) del cliente en el período'],
    ['monto', 'Monto Total'],
    ['ganancia', 'Ganancia FIFO'],
    ['margen', 'Margen'],
    ['ticket', 'Ticket prom.', 'Monto promedio por compra'],
    ['frecuencia', 'Frecuencia', 'Días promedio entre una compra y la siguiente'],
    ['ultima', 'Últ. compra'],
  ],
  producto: [
    ['nombre', 'Producto'],
    ['codigo', 'Código'],
    ['marca', 'Marca'],
    ['cantidad', 'Cant. Vendida'],
    ['monto', 'Total Venta'],
    ['ganancia', 'Ganancia FIFO'],
    ['margen', 'Margen'],
    ['precio', 'Precio prom.', 'Total vendido ÷ cantidad'],
    ['ventas', 'N° Ventas'],
    ['nclientes', 'Clientes', 'Clientes distintos que lo compraron'],
  ],
}

export default function Estadisticas() {
  const s = useSesion()
  const m = s.moneda
  const [desde, setDesde] = useState(hoyISO())
  const [hasta, setHasta] = useState(hoyISO())
  const [todas, setTodas] = useState(true)
  const [vista, setVista] = useState('cliente')
  const [q, setQ] = useState('')
  const [incluirGeneral, setIncluirGeneral] = useState(true)
  const [orden, setOrden] = useState({ k: 'monto', d: 'desc' })
  const [abierto, setAbierto] = useState(null)
  const [datos, setDatos] = useState(null)
  const [cargando, setCargando] = useState(false)
  const [error, setError] = useState('')
  const tabla = useRef(null)
  const varias = (s.sucursales || []).length > 1

  useEffect(() => {
    if (!desde || !hasta) return
    if (desde > hasta) return setError('La fecha inicio no puede ser mayor que la fecha fin')
    let vivo = true
    setCargando(true)
    setError('')
    rpc('estadisticas_ventas', {
      p_desde: inicioDia(desde).toISOString(),
      p_hasta: finDia(hasta).toISOString(),
      p_sucursal: varias && !todas ? s.sucursalId : null,
    })
      .then((r) => vivo && setDatos(r))
      .catch((e) => vivo && setError(e.message))
      .finally(() => vivo && setCargando(false))
    return () => { vivo = false }
  }, [desde, hasta, todas, varias, s.sucursalId])

  useEffect(() => {
    setOrden({ k: 'monto', d: 'desc' })
    setAbierto(null)
  }, [vista])

  // Líneas del período (con o sin el cliente general)
  const lineas = useMemo(() => {
    if (!datos) return []
    return datos.lineas.filter((l) => incluirGeneral || !datos.clientes[l.c]?.cf)
  }, [datos, incluirGeneral])

  const totales = useMemo(() => {
    const monto = lineas.reduce((a, l) => a + Number(l.tot), 0)
    const ganancia = lineas.reduce((a, l) => a + Number(l.tot) - Number(l.inv), 0)
    const ventas = new Set(lineas.map((l) => l.v)).size
    return { monto, ganancia, ventas, clientes: new Set(lineas.map((l) => l.c)).size, productos: new Set(lineas.map((l) => l.p)).size, ticket: ventas ? monto / ventas : 0 }
  }, [lineas])

  // ---------- Agrupar por cliente ----------
  const porCliente = useMemo(() => {
    if (!datos) return []
    const mapa = new Map()
    for (const l of lineas) {
      let c = mapa.get(l.c)
      if (!c) {
        const info = datos.clientes[l.c] || {}
        c = { id: l.c, nombre: info.n || '—', codigo: info.cod || '', telefono: info.tel || '', nit: info.nit || '', cf: info.cf, monto: 0, ganancia: 0, cantidad: 0, folios: new Map(), productos: {}, compras: [] }
        mapa.set(l.c, c)
      }
      const tot = Number(l.tot)
      const gan = tot - Number(l.inv)
      c.monto += tot
      c.ganancia += gan
      c.cantidad += Number(l.q)
      c.folios.set(l.v, l.t)
      const p = (c.productos[l.p] ||= { cantidad: 0, total: 0, ganancia: 0 })
      p.cantidad += Number(l.q)
      p.total += tot
      p.ganancia += gan
      c.compras.push(l)
    }
    return [...mapa.values()].map((c) => {
      const fechas = [...c.folios.values()].map((f) => new Date(f).getTime()).sort((a, b) => a - b)
      const frecuencia = fechas.length > 1 ? (fechas[fechas.length - 1] - fechas[0]) / 86400000 / (fechas.length - 1) : null
      return { ...c, ventas: fechas.length, margen: pct(c.ganancia, c.monto), ticket: c.monto / fechas.length, frecuencia, ultima: new Date(fechas[fechas.length - 1]).toISOString() }
    })
  }, [datos, lineas])

  // ---------- Agrupar por producto ----------
  const porProducto = useMemo(() => {
    if (!datos) return []
    const mapa = new Map()
    for (const l of lineas) {
      let p = mapa.get(l.p)
      if (!p) {
        const info = datos.productos[l.p] || {}
        p = { id: l.p, nombre: info.n || '—', codigo: info.cod || '', marca: info.m || '', cantidad: 0, monto: 0, ganancia: 0, folios: new Set(), clientes: {}, detalles: [] }
        mapa.set(l.p, p)
      }
      const tot = Number(l.tot)
      const gan = tot - Number(l.inv)
      p.cantidad += Number(l.q)
      p.monto += tot
      p.ganancia += gan
      p.folios.add(l.v)
      const c = (p.clientes[l.c] ||= { cantidad: 0, total: 0, ganancia: 0 })
      c.cantidad += Number(l.q)
      c.total += tot
      c.ganancia += gan
      p.detalles.push(l)
    }
    return [...mapa.values()].map((p) => ({ ...p, ventas: p.folios.size, nclientes: Object.keys(p.clientes).length, margen: pct(p.ganancia, p.monto), precio: p.cantidad ? p.monto / p.cantidad : 0 }))
  }, [datos, lineas])

  // ---------- Búsqueda y orden ----------
  const filas = useMemo(() => {
    const base = vista === 'cliente' ? porCliente : porProducto
    const t = norm(q)
    const filtradas = t
      ? base.filter((x) => (vista === 'cliente' ? [x.nombre, x.codigo, x.telefono, x.nit] : [x.nombre, x.codigo, x.marca]).some((v) => norm(v).includes(t)))
      : base
    const { k, d } = orden
    const signo = d === 'asc' ? 1 : -1
    return [...filtradas].sort((a, b) => {
      const va = a[k]
      const vb = b[k]
      if (va == null && vb == null) return 0
      if (va == null) return 1 // vacíos siempre al final
      if (vb == null) return -1
      if (typeof va === 'number' && typeof vb === 'number') return (va - vb) * signo
      return String(va).localeCompare(String(vb), 'es', { numeric: true, sensitivity: 'base' }) * signo
    })
  }, [vista, porCliente, porProducto, q, orden])

  const seleccion = abierto ? filas.find((x) => x.id === abierto) : null
  const ordenarPor = (k) => setOrden((o) => (o.k === k ? { k, d: o.d === 'asc' ? 'desc' : 'asc' } : { k, d: ['nombre', 'codigo', 'telefono', 'marca'].includes(k) ? 'asc' : 'desc' }))
  const nombreCliente = (id) => datos?.clientes[id]?.n || '—'
  const nombreProducto = (id) => datos?.productos[id]?.n || '—'

  const [exportando, setExportando] = useState('')
  const exportar = async () => {
    setExportando('Preparando…')
    try {
      const n = await exportarTablaExcel(tabla.current, vista === 'cliente' ? 'Estadisticas clientes' : 'Estadisticas productos', m)
      setExportando(`✔ ${n} fila(s) exportada(s)`)
    } catch (e) {
      setExportando(e.message)
    }
    setTimeout(() => setExportando(''), 3500)
  }

  const etiqueta = vista === 'cliente' ? 'clientes' : 'productos'
  return (
    <Tarjeta titulo="Estadísticas de Ventas" icono="🏆">
      <p className="-mt-3 mb-5 text-sm text-gray-500">Mejores clientes y productos destacados del período. La ganancia usa el costo PEPS/FIFO global de los ingresos.</p>

      {/* Totales */}
      <div className="mb-6 grid grid-cols-2 gap-3 lg:grid-cols-4">
        <Dato color="green" titulo="Total de Ventas" valor={dinero(totales.monto, m)} pie={`${totales.ventas} ventas · ticket ${dinero(totales.ticket, m)}`} />
        <Dato color="blue" titulo="Ganancia FIFO Global" valor={dinero(totales.ganancia, m)} pie={totales.monto ? `Margen ${pct(totales.ganancia, totales.monto).toFixed(1)}%` : '—'} />
        <Dato color="purple" titulo="Clientes" valor={totales.clientes} pie="compraron en el período" />
        <Dato color="amber" titulo="Productos" valor={totales.productos} pie="distintos vendidos" />
      </div>

      {/* Filtros */}
      <div className="mb-6 rounded-lg bg-gray-50 p-4">
        <div className="mb-4 flex flex-wrap items-center gap-4">
          <div className="inline-flex rounded-lg border bg-white p-1" role="tablist">
            {[['cliente', '👤 Clientes'], ['producto', '📦 Productos']].map(([v, t]) => (
              <button key={v} role="tab" aria-selected={vista === v} onClick={() => setVista(v)} className={`rounded-md px-4 py-1.5 text-sm font-medium transition-colors ${vista === v ? 'bg-blue-500 text-white shadow' : 'text-gray-600 hover:bg-gray-100'}`}>
                {t}
              </button>
            ))}
          </div>
          <div className="min-w-[14rem] flex-1">
            <Input value={q} onChange={(e) => setQ(e.target.value)} placeholder={vista === 'cliente' ? 'Buscar cliente por nombre, código, teléfono o NIT…' : 'Buscar producto por nombre, código o marca…'} />
          </div>
        </div>
        <div className="grid grid-cols-1 items-end gap-4 md:grid-cols-4">
          <Campo etiqueta="Fecha Inicio"><InputFecha value={desde} onChange={(e) => setDesde(e.target.value)} /></Campo>
          <Campo etiqueta="Fecha Fin"><InputFecha value={hasta} onChange={(e) => setHasta(e.target.value)} /></Campo>
          <div className="flex flex-wrap gap-1 md:col-span-2">
            {RAPIDOS.map(([t, f]) => {
              const [a, b] = f()
              const activo = a === desde && b === hasta
              return (
                <button key={t} onClick={() => { setDesde(a); setHasta(b) }} className={`rounded-lg border px-3 py-2 text-sm ${activo ? 'border-blue-500 bg-blue-50 text-blue-700' : 'bg-white text-gray-600 hover:bg-gray-100'}`}>
                  {t}
                </button>
              )
            })}
            <button onClick={() => { setDesde(hoyISO()); setHasta(hoyISO()); setQ('') }} className="rounded-lg bg-gray-500 px-3 py-2 text-sm text-white hover:bg-gray-600">🗑️ Limpiar Filtros</button>
          </div>
        </div>
        <div className="mt-3 flex flex-wrap items-center gap-x-6 gap-y-2 text-sm text-gray-600">
          <span>Mostrando {filas.length} {etiqueta}</span>
          <label className="flex items-center gap-2">
            <input type="checkbox" checked={incluirGeneral} onChange={(e) => setIncluirGeneral(e.target.checked)} /> Incluir ventas al cliente general (Consumidor final)
          </label>
          {varias && (
            <label className="flex items-center gap-2">
              <input type="checkbox" checked={todas} onChange={(e) => setTodas(e.target.checked)} /> Todas las sucursales
            </label>
          )}
        </div>
      </div>

      {error && <div className="mb-4"><Aviso>{error}</Aviso></div>}
      {cargando && !datos && <p className="py-8 text-center text-gray-500">⏳ Cargando datos…</p>}

      {datos && (
        <div className={cargando ? 'opacity-60 transition-opacity' : 'transition-opacity'}>
          {filas.length > 0 && <Graficas filas={filas} vista={vista} moneda={m} total={vista === 'cliente' ? totales.monto : totales.monto} />}

          <BotonExcel onClick={exportar} estado={exportando} />
          <div className="overflow-x-auto">
            <table ref={tabla} className="w-full text-sm" data-estadisticas={vista}>
              <thead className="bg-gray-100">
                <tr>
                  <th className="w-10 px-2 py-3 text-left font-medium text-gray-600">#</th>
                  {COLS[vista].map(([k, t, ayuda]) => (
                    <th key={k} title={ayuda} onClick={() => ordenarPor(k)} className="cursor-pointer select-none whitespace-nowrap px-3 py-3 text-left font-medium text-gray-600 hover:bg-gray-200">
                      {t}
                      <span className="ml-1 text-[0.7rem]">{orden.k === k ? (orden.d === 'asc' ? '▲' : '▼') : ''}</span>
                    </th>
                  ))}
                  <th className="px-3 py-3 text-left font-medium text-gray-600">Detalle</th>
                </tr>
              </thead>
              <tbody>
                {filas.map((x, i) => {
                  return (
                      <tr key={x.id} className={`cursor-pointer border-b ${abierto === x.id ? 'bg-blue-50' : 'hover:bg-gray-50'}`} onClick={() => setAbierto(x.id)}>
                        <td className="px-2 py-2.5 text-gray-400">{i < 3 && orden.k === 'monto' && orden.d === 'desc' && !q ? ['🥇', '🥈', '🥉'][i] : i + 1}</td>
                        {vista === 'cliente' ? (
                          <>
                            <td className="px-3 py-2.5 font-medium">{x.nombre}{x.cf && <> <span className="rounded bg-gray-100 px-1 text-xs text-gray-500">general</span></>}</td>
                            <td className="px-3 py-2.5">{x.codigo}</td>
                            <td className="px-3 py-2.5">{x.telefono || '-'}</td>
                            <td className="px-3 py-2.5">{x.ventas}</td>
                            <td className="px-3 py-2.5 font-medium text-green-600">{dinero(x.monto, m)}</td>
                            <td className="px-3 py-2.5 font-medium text-blue-600">{dinero(x.ganancia, m)}</td>
                            <td className="px-3 py-2.5">{x.margen == null ? '-' : `${x.margen.toFixed(1)}%`}</td>
                            <td className="px-3 py-2.5">{dinero(x.ticket, m)}</td>
                            <td className="px-3 py-2.5">{x.frecuencia == null ? '-' : `${x.frecuencia.toFixed(1)} días`}</td>
                            <td className="px-3 py-2.5">{dmy(x.ultima)}</td>
                          </>
                        ) : (
                          <>
                            <td className="px-3 py-2.5 font-medium">{x.nombre}</td>
                            <td className="px-3 py-2.5">{x.codigo}</td>
                            <td className="px-3 py-2.5">{x.marca || '-'}</td>
                            <td className="px-3 py-2.5">{fmtCant(x.cantidad)}</td>
                            <td className="px-3 py-2.5 font-medium text-green-600">{dinero(x.monto, m)}</td>
                            <td className="px-3 py-2.5 font-medium text-blue-600">{dinero(x.ganancia, m)}</td>
                            <td className="px-3 py-2.5">{x.margen == null ? '-' : `${x.margen.toFixed(1)}%`}</td>
                            <td className="px-3 py-2.5">{dinero(x.precio, m)}</td>
                            <td className="px-3 py-2.5">{x.ventas}</td>
                            <td className="px-3 py-2.5">{x.nclientes}</td>
                          </>
                        )}
                        <td className="px-3 py-2.5"><button className="whitespace-nowrap rounded-lg bg-blue-50 px-2.5 py-1 text-blue-600 hover:bg-blue-100">🔍 Ver</button></td>
                      </tr>
                  )
                })}
                {!filas.length && !cargando && (
                  <tr><td colSpan={COLS[vista].length + 2} className="py-6 text-center text-gray-500">No hay datos para el período seleccionado.</td></tr>
                )}
              </tbody>
            </table>
          </div>
        </div>
      )}
      {seleccion && (
        <ModalDetalle
          vista={vista}
          x={seleccion}
          pos={filas.indexOf(seleccion)}
          total={filas.length}
          m={m}
          totalPeriodo={totales.monto}
          nombreCliente={nombreCliente}
          nombreProducto={nombreProducto}
          onMover={(d) => setAbierto(filas[filas.indexOf(seleccion) + d]?.id ?? abierto)}
          onCerrar={() => setAbierto(null)}
        />
      )}
    </Tarjeta>
  )
}

function Dato({ color, titulo, valor, pie }) {
  const c = {
    green: 'from-green-50 to-green-100 border-green-200 text-green-800',
    blue: 'from-blue-50 to-blue-100 border-blue-200 text-blue-800',
    purple: 'from-purple-50 to-purple-100 border-purple-200 text-purple-800',
    amber: 'from-amber-50 to-amber-100 border-amber-200 text-amber-800',
  }[color]
  return (
    <div className={`rounded-lg border bg-gradient-to-r p-4 ${c}`}>
      <p className="text-sm font-medium opacity-80">{titulo}</p>
      <p className="text-2xl font-bold">{valor}</p>
      {pie && <p className="mt-1 text-xs opacity-70">{pie}</p>}
    </div>
  )
}

// Top 10 por monto (barras con ganancia) y participación en ventas (dona, con "Otros")
function Graficas({ filas, vista, moneda, total }) {
  const barra = useRef(null)
  const dona = useRef(null)
  useEffect(() => {
    const top = filas.slice(0, 10)
    const corto = (t) => (t.length > 20 ? `${t.slice(0, 20)}…` : t)
    const etiquetas = top.map((x) => corto(x.nombre))
    const fmt = (v) => dinero(v, moneda)
    const g1 = new Chart(barra.current, {
      type: 'bar',
      data: {
        labels: etiquetas,
        datasets: [
          { label: `Monto Total (${moneda})`, data: top.map((x) => x.monto), backgroundColor: 'rgba(59,130,246,0.6)', borderColor: 'rgba(59,130,246,1)', borderWidth: 1 },
          { label: `Ganancia FIFO (${moneda})`, data: top.map((x) => x.ganancia), backgroundColor: 'rgba(16,185,129,0.6)', borderColor: 'rgba(16,185,129,1)', borderWidth: 1 },
        ],
      },
      options: {
        responsive: true,
        maintainAspectRatio: false,
        plugins: { legend: { position: 'top' }, tooltip: { callbacks: { label: (c) => `${c.dataset.label}: ${fmt(c.raw)}` } } },
        scales: { y: { beginAtZero: true, ticks: { callback: fmt } } },
      },
    })
    const resto = total - top.reduce((a, x) => a + x.monto, 0)
    const conOtros = resto > 0.005 && filas.length > 10
    const g2 = new Chart(dona.current, {
      type: 'doughnut',
      data: {
        labels: [...etiquetas, ...(conOtros ? ['Otros'] : [])],
        datasets: [{ data: [...top.map((x) => x.monto), ...(conOtros ? [resto] : [])], backgroundColor: [...COLORES.slice(0, top.length), ...(conOtros ? ['#d1d5db'] : [])], borderWidth: 1 }],
      },
      options: {
        responsive: true,
        maintainAspectRatio: false,
        plugins: {
          legend: { position: 'right', labels: { boxWidth: 12 } },
          tooltip: { callbacks: { label: (c) => `${c.label}: ${fmt(c.raw)} (${total ? ((c.raw / total) * 100).toFixed(1) : 0}%)` } },
        },
      },
    })
    return () => {
      g1.destroy()
      g2.destroy()
    }
  }, [filas, vista, moneda, total])
  const quien = vista === 'cliente' ? 'Clientes' : 'Productos'
  return (
    <div className="mb-8 grid grid-cols-1 gap-6 md:grid-cols-2">
      <div className="rounded-lg bg-gray-50 p-4">
        <h4 className="mb-2 text-center text-sm font-semibold text-gray-600">Top 10 {quien} <span className="font-normal text-gray-400">(según el orden de la tabla)</span></h4>
        <div className="relative h-64"><canvas ref={barra} /></div>
      </div>
      <div className="rounded-lg bg-gray-50 p-4">
        <h4 className="mb-2 text-center text-sm font-semibold text-gray-600">Participación en Ventas (Top 10 {quien}{filas.length > 10 ? ' y Otros' : ''})</h4>
        <div className="relative h-64"><canvas ref={dona} /></div>
      </div>
    </div>
  )
}

const th = 'px-3 py-2 text-left text-xs font-semibold uppercase tracking-wide text-gray-500'
const td = 'px-3 py-2'
const Tipo = ({ tp }) => (
  <span className={`rounded-full px-2 py-0.5 text-xs font-semibold text-white ${tp === 'CREDITO' ? 'bg-amber-500' : tp === 'CUOTAS' ? 'bg-indigo-500' : 'bg-emerald-500'}`}>
    {tp === 'CREDITO' ? 'Crédito' : tp === 'CUOTAS' ? 'Cuotas' : 'Contado'}
  </span>
)

function Mini({ titulo, valor, color = 'text-gray-800', pie }) {
  return (
    <div className="rounded-xl border border-gray-100 bg-gray-50 px-4 py-3">
      <p className="text-xs font-medium text-gray-500">{titulo}</p>
      <p className={`text-lg font-bold ${color}`}>{valor}</p>
      {pie && <p className="text-xs text-gray-400">{pie}</p>}
    </div>
  )
}

// Ranking con barra de participación (productos del cliente o clientes del producto)
function Ranking({ titulo, filas, m, nombre }) {
  const max = Math.max(...filas.map(([, d]) => d.total), 0)
  const total = filas.reduce((a, [, d]) => a + d.total, 0)
  return (
    <section className="flex min-h-0 flex-col rounded-xl border">
      <h4 className="border-b bg-gray-50 px-4 py-2.5 font-semibold text-gray-700">{titulo} <span className="text-sm font-normal text-gray-400">({filas.length})</span></h4>
      <ol className="max-h-96 divide-y overflow-y-auto" data-ranking>
        {filas.map(([id, d], i) => (
          <li key={id} className="px-4 py-2.5">
            <div className="flex items-baseline justify-between gap-3 text-sm">
              <span className="min-w-0 truncate"><span className="mr-2 text-gray-400">{i + 1}.</span>{nombre(id)}</span>
              <span className="shrink-0 font-semibold text-green-600">{dinero(d.total, m)}</span>
            </div>
            <div className="mt-1.5 h-1.5 overflow-hidden rounded-full bg-gray-100">
              <div className="h-full rounded-full bg-gradient-to-r from-blue-400 to-indigo-500" style={{ width: `${max ? (d.total / max) * 100 : 0}%` }} />
            </div>
            <div className="mt-1 flex justify-between text-xs text-gray-500">
              <span>Cant. {fmtCant(d.cantidad)} · {total ? ((d.total / total) * 100).toFixed(1) : 0}%</span>
              <span className="text-blue-600">Ganancia {dinero(d.ganancia, m)}</span>
            </div>
          </li>
        ))}
        {!filas.length && <li className="px-4 py-6 text-center text-sm text-gray-500">Sin datos</li>}
      </ol>
    </section>
  )
}

function Movimientos({ titulo, lineas, m, columna, valor }) {
  return (
    <section className="flex min-h-0 flex-col rounded-xl border">
      <h4 className="border-b bg-gray-50 px-4 py-2.5 font-semibold text-gray-700">
        {titulo} <span className="text-sm font-normal text-gray-400">({lineas.length > 20 ? '20 más recientes' : lineas.length})</span>
      </h4>
      <div className="max-h-96 overflow-auto">
        <table className="w-full text-sm">
          <thead className="sticky top-0 bg-white shadow-sm">
            <tr>{['Fecha', 'Venta', columna, 'Cant.', 'Total', 'Ganancia'].map((e) => <th key={e} className={th}>{e}</th>)}</tr>
          </thead>
          <tbody className="divide-y">
            {lineas.slice(0, 20).map((l, i) => (
              <tr key={i} className="hover:bg-gray-50">
                <td className={`${td} whitespace-nowrap`}>{dmy(l.t)}</td>
                <td className={td}><div className="whitespace-nowrap">{l.f}</div><Tipo tp={l.tp} /></td>
                <td className={td}>{valor(l)}<div className="text-xs text-gray-400">{dinero(l.pu, m)} c/u</div></td>
                <td className={td}>{fmtCant(l.q)}</td>
                <td className={`${td} font-medium text-green-600`}>{dinero(l.tot, m)}</td>
                <td className={`${td} text-blue-600`}>{dinero(l.tot - l.inv, m)}</td>
              </tr>
            ))}
            {!lineas.length && <tr><td colSpan={6} className="py-6 text-center text-gray-500">Sin ventas</td></tr>}
          </tbody>
        </table>
      </div>
    </section>
  )
}

function ModalDetalle({ vista, x, pos, total, m, totalPeriodo, nombreCliente, nombreProducto, onMover, onCerrar }) {
  // Flechas del teclado: anterior / siguiente según el orden de la tabla
  useEffect(() => {
    const f = (e) => {
      if (e.target.closest?.('input, textarea, select')) return
      if (e.key === 'ArrowLeft') onMover(-1)
      if (e.key === 'ArrowRight') onMover(1)
    }
    window.addEventListener('keydown', f)
    return () => window.removeEventListener('keydown', f)
  }, [onMover])
  const esCliente = vista === 'cliente'
  const participacion = totalPeriodo ? (x.monto / totalPeriodo) * 100 : 0
  const titulo = (
    <span className="flex flex-wrap items-center gap-2">
      <span className="flex h-9 w-9 items-center justify-center rounded-xl bg-gradient-to-br from-rose-500 to-pink-600 text-lg text-white">{esCliente ? '👤' : '📦'}</span>
      <span>{x.nombre}</span>
      <span className="rounded-md bg-gray-100 px-2 py-0.5 text-sm font-medium text-gray-500">{x.codigo}</span>
    </span>
  )
  const boton = 'rounded-lg border bg-white px-3 py-1.5 text-sm text-gray-600 hover:bg-gray-50 disabled:cursor-not-allowed disabled:opacity-40'
  return (
    <Modal abierto titulo={titulo} onCerrar={onCerrar} ancho="max-w-6xl">
      <div data-modal-estadistica className="space-y-5">
        <div className="flex flex-wrap items-center justify-between gap-3 text-sm text-gray-500">
          <span>
            {esCliente
              ? [x.telefono && `📞 ${x.telefono}`, x.nit && `NIT ${x.nit}`].filter(Boolean).join(' · ') || 'Sin teléfono ni NIT'
              : x.marca ? `Marca ${x.marca}` : 'Sin marca'}
          </span>
          <span className="flex items-center gap-2">
            <button className={boton} disabled={pos <= 0} onClick={() => onMover(-1)} title="Anterior (←)">← Anterior</button>
            <span className="tabular-nums">{pos + 1} de {total}</span>
            <button className={boton} disabled={pos >= total - 1} onClick={() => onMover(1)} title="Siguiente (→)">Siguiente →</button>
          </span>
        </div>

        <div className="grid grid-cols-2 gap-3 md:grid-cols-3 lg:grid-cols-6">
          <Mini titulo={esCliente ? 'Monto comprado' : 'Total vendido'} valor={dinero(x.monto, m)} color="text-green-600" pie={`${participacion.toFixed(1)}% del período`} />
          <Mini titulo="Ganancia FIFO" valor={dinero(x.ganancia, m)} color="text-blue-600" pie={x.margen == null ? '' : `Margen ${x.margen.toFixed(1)}%`} />
          {esCliente ? (
            <>
              <Mini titulo="Compras" valor={x.ventas} pie={`${fmtCant(x.cantidad)} unidades`} />
              <Mini titulo="Ticket promedio" valor={dinero(x.ticket, m)} />
              <Mini titulo="Frecuencia" valor={x.frecuencia == null ? '—' : `${x.frecuencia.toFixed(1)} días`} pie="entre compras" />
              <Mini titulo="Última compra" valor={dmy(x.ultima)} />
            </>
          ) : (
            <>
              <Mini titulo="Cantidad vendida" valor={fmtCant(x.cantidad)} />
              <Mini titulo="Precio promedio" valor={dinero(x.precio, m)} />
              <Mini titulo="N° ventas" valor={x.ventas} />
              <Mini titulo="Clientes" valor={x.nclientes} pie="distintos" />
            </>
          )}
        </div>

        <div className="grid gap-5 lg:grid-cols-5">
          <div className="lg:col-span-2">
            <Ranking
              titulo={esCliente ? 'Productos más comprados' : 'Clientes que lo compraron'}
              filas={Object.entries(esCliente ? x.productos : x.clientes).sort((a, b) => b[1].total - a[1].total)}
              m={m}
              nombre={esCliente ? nombreProducto : nombreCliente}
            />
          </div>
          <div className="lg:col-span-3">
            <Movimientos
              titulo={esCliente ? 'Últimas compras' : 'Últimas ventas de este producto'}
              lineas={esCliente ? x.compras : x.detalles}
              m={m}
              columna={esCliente ? 'Producto' : 'Cliente'}
              valor={(l) => (esCliente ? nombreProducto(l.p) : nombreCliente(l.c))}
            />
          </div>
        </div>
        <p className="text-center text-xs text-gray-400">Usa ← → para pasar al anterior o siguiente · Esc para cerrar</p>
      </div>
    </Modal>
  )
}
