import { useCallback, useEffect, useMemo, useState } from 'react'
import { useSesion } from '../lib/sesion'
import { rpc, supabase, convertirError } from '../lib/supabase'
import { buscar } from '../lib/busqueda'
import { dinero, numero } from '../lib/formato'
import { dma, hoyISO, inicioMes } from '../lib/fechas'
import Autocompletar, { Resaltar } from '../componentes/Autocompletar'
import { Aviso, Boton, Campo, InputFecha, Cargando, Input, Modal, Select, Tarjeta, claseTd, claseTh } from '../componentes/ui'
import Tabla from '../componentes/Tabla'

const METODOS = [['EFECTIVO', 'Efectivo'], ['TRANSFERENCIA', 'Transferencia'], ['CHEQUE', 'Cheque'], ['TARJETA', 'Tarjeta'], ['DEPOSITO', 'Depósito'], ['OTRO', 'Otro']]
const PERIODOS = [['UNICO', 'Único'], ['MENSUAL', 'Mensual'], ['TRIMESTRAL', 'Trimestral'], ['ANUAL', 'Anual']]
const TIPOS = ['OPERACION', 'ADMINISTRATIVO', 'PERSONAL', 'OTROS']
const sinTildes = (t) => (t || '').toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '')
const consulta = async (q) => {
  const { data, error } = await q
  if (error) throw convertirError(error)
  return data
}
const vacio = () => ({ categoria: null, concepto: '', monto: '', fecha: hoyISO(), metodo: 'EFECTIVO', periodicidad: 'UNICO', proveedor: '', nit: '', notas: '', deducible: false })

export default function Gastos() {
  const s = useSesion()
  const puedeEditar = s.puede('gastos.editar')
  const [pestana, setPestana] = useState(puedeEditar ? 'registrar' : 'lista')
  const [desde, setDesde] = useState(puedeEditar ? hoyISO() : inicioMes())
  const [hasta, setHasta] = useState(hoyISO())
  const [categorias, setCategorias] = useState([])
  const [gastos, setGastos] = useState(null)
  const [error, setError] = useState('')

  const cargar = useCallback(async () => {
    try {
      const [c, g] = await Promise.all([
        consulta(supabase.from('categorias_gasto').select('*').order('tipo').order('nombre')),
        consulta(
          supabase
            .from('gastos')
            .select('*, categorias_gasto(nombre, tipo), usuarios(nombre)')
            .gte('fecha', desde)
            .lte('fecha', hasta)
            .order('fecha', { ascending: false })
            .order('created_at', { ascending: false })
            .limit(2000),
        ),
      ])
      setCategorias(c)
      setGastos(g)
      setError('')
    } catch (e) {
      setError(e.message)
      setGastos([])
    }
  }, [desde, hasta])
  useEffect(() => {
    cargar()
  }, [cargar])

  const pestanas = [puedeEditar && ['registrar', 'Registrar Gasto'], ['lista', 'Lista de Gastos'], ['estadisticas', 'Estadísticas']].filter(Boolean)

  return (
    <Tarjeta>
      <div className="mb-6 flex gap-2 border-b">
        {pestanas.map(([k, t]) => (
          <button key={k} className={`-mb-px border-b-2 px-4 py-3 text-sm font-medium ${pestana === k ? 'border-blue-600 text-blue-600' : 'border-transparent text-gray-600 hover:text-gray-800'}`} onClick={() => setPestana(k)}>
            {t}
          </button>
        ))}
      </div>

      <div className="mb-6 grid grid-cols-1 items-end gap-4 rounded-lg bg-gray-50 p-4 md:grid-cols-3">
        <Campo etiqueta="Fecha Inicio"><InputFecha value={desde} onChange={(e) => setDesde(e.target.value)} /></Campo>
        <Campo etiqueta="Fecha Fin"><InputFecha value={hasta} onChange={(e) => setHasta(e.target.value)} /></Campo>
        <button className="rounded-lg bg-blue-600 px-4 py-2 text-white hover:bg-blue-700" onClick={cargar}>Actualizar</button>
      </div>
      <Aviso>{error}</Aviso>

      {pestana === 'registrar' && <Registrar categorias={categorias} gastos={gastos || []} onCambio={cargar} />}
      {pestana === 'lista' && <Lista gastos={gastos} onCambio={cargar} puedeEditar={puedeEditar} desde={desde} hasta={hasta} />}
      {pestana === 'estadisticas' && <Estadisticas desde={desde} hasta={hasta} />}
    </Tarjeta>
  )
}

function Registrar({ categorias, gastos, onCambio }) {
  const s = useSesion()
  const [f, setF] = useState(vacio)
  const [q, setQ] = useState('')
  const [nueva, setNueva] = useState(null)
  const [error, setError] = useState('')
  const [ok, setOk] = useState('')
  const [trabajando, setTrabajando] = useState(false)

  const activas = useMemo(() => categorias.filter((c) => c.activo).map((c) => ({ ...c, _t: sinTildes(`${c.nombre} ${c.descripcion || ''} ${c.tipo}`) })), [categorias])
  const resultados = useMemo(() => buscar(activas, q, (c) => c._t, { limite: 8, nombre: (c) => c.nombre }), [activas, q])
  const usoPorCategoria = useMemo(() => {
    const u = {}
    for (const g of gastos) {
      if (g.estado !== 'REGISTRADO') continue
      u[g.categoria_id] = u[g.categoria_id] || { n: 0, total: 0 }
      u[g.categoria_id].n++
      u[g.categoria_id].total += Number(g.monto)
    }
    return u
  }, [gastos])

  const elegir = (c) => {
    setF({ ...f, categoria: c, periodicidad: c.frecuencia })
    setQ('')
  }
  const guardar = async () => {
    setError('')
    setOk('')
    if (!f.categoria) return setError('Selecciona o crea una categoría')
    const monto = numero(f.monto)
    if (!(monto > 0)) return setError('Ingresa un monto válido')
    if (!f.fecha) return setError('Indica la fecha del gasto')
    setTrabajando(true)
    try {
      const [g] = await consulta(
        supabase
          .from('gastos')
          .insert({
            negocio_id: s.negocio.id,
            sucursal_id: s.sucursalId,
            categoria_id: f.categoria.id,
            concepto: f.concepto.trim() || null,
            monto,
            fecha: f.fecha,
            metodo_pago: f.metodo,
            periodicidad: f.periodicidad,
            proveedor: f.proveedor.trim() || null,
            nit_proveedor: f.nit.trim() || null,
            notas: f.notas.trim() || null,
            es_deducible: f.deducible,
          })
          .select('folio'),
      )
      setOk(`Gasto ${g.folio} registrado: ${f.categoria.nombre} por ${dinero(monto, s.moneda)}`)
      setF({ ...vacio(), fecha: f.fecha })
      onCambio()
    } catch (e) {
      setError(e.message)
    } finally {
      setTrabajando(false)
    }
  }

  return (
    <div className="grid grid-cols-1 gap-6 lg:grid-cols-2">
      <div>
        <h3 className="mb-4 text-xl font-bold text-gray-800">Registrar Nuevo Gasto</h3>
        <div className="space-y-4">
          <Campo etiqueta="Categoría *">
            {f.categoria ? (
              <div className="flex items-center justify-between rounded-lg border border-blue-300 bg-blue-50 px-4 py-2">
                <span>
                  <strong>{f.categoria.nombre}</strong> <span className="text-xs text-gray-500">{f.categoria.tipo}</span>
                </span>
                <button className="text-sm text-blue-600 hover:underline" onClick={() => setF({ ...f, categoria: null })}>Cambiar</button>
              </div>
            ) : (
              <Autocompletar
                valor={q}
                onCambio={setQ}
                resultados={resultados}
                onElegir={elegir}
                placeholder="Buscar o crear categoría..."
                renderItem={(c) => (
                  <div className="flex justify-between">
                    <Resaltar texto={c.nombre} q={q} />
                    <span className="text-xs text-gray-500">{c.tipo}</span>
                  </div>
                )}
                extra={q.trim() && !activas.some((c) => sinTildes(c.nombre) === sinTildes(q.trim())) ? (
                  <button className="w-full px-4 py-2 text-left text-sm text-green-700 hover:bg-green-50" onMouseDown={(e) => { e.preventDefault(); setNueva({ nombre: q.trim(), tipo: 'OPERACION', frecuencia: 'UNICO', es_fijo: false, descripcion: '' }) }}>
                    ➕ Crear categoría “{q.trim()}”
                  </button>
                ) : null}
              />
            )}
          </Campo>
          <Campo etiqueta="Descripción (opcional)">
            <textarea className="w-full rounded-lg border border-gray-300 p-3" rows={2} value={f.concepto} onChange={(e) => setF({ ...f, concepto: e.target.value })} />
          </Campo>
          <div className="grid grid-cols-2 gap-4">
            <Campo etiqueta={`Monto (${s.moneda}) *`}><Input type="number" min="0" step="0.01" value={f.monto} onChange={(e) => setF({ ...f, monto: e.target.value })} /></Campo>
            <Campo etiqueta="Fecha Gasto *"><InputFecha value={f.fecha} onChange={(e) => setF({ ...f, fecha: e.target.value })} /></Campo>
            <Campo etiqueta="Método de Pago">
              <Select value={f.metodo} onChange={(e) => setF({ ...f, metodo: e.target.value })}>{METODOS.map(([k, t]) => <option key={k} value={k}>{t}</option>)}</Select>
            </Campo>
            <Campo etiqueta="Periodicidad">
              <Select value={f.periodicidad} onChange={(e) => setF({ ...f, periodicidad: e.target.value })}>{PERIODOS.map(([k, t]) => <option key={k} value={k}>{t}</option>)}</Select>
            </Campo>
            <Campo etiqueta="Proveedor (opcional)"><Input value={f.proveedor} onChange={(e) => setF({ ...f, proveedor: e.target.value })} /></Campo>
            <Campo etiqueta="NIT Proveedor"><Input value={f.nit} onChange={(e) => setF({ ...f, nit: e.target.value })} /></Campo>
          </div>
          <Campo etiqueta="Notas (opcional)">
            <textarea className="w-full rounded-lg border border-gray-300 p-3" rows={2} value={f.notas} onChange={(e) => setF({ ...f, notas: e.target.value })} />
          </Campo>
          <label className="flex items-center gap-3 text-sm text-gray-700">
            <input type="checkbox" className="h-5 w-5" checked={f.deducible} onChange={(e) => setF({ ...f, deducible: e.target.checked })} /> Este gasto es deducible de impuestos
          </label>
          <Aviso>{error}</Aviso>
          <Aviso tipo="ok">{ok}</Aviso>
          <button className="w-full rounded-lg bg-green-600 py-3 font-medium text-white hover:bg-green-700 disabled:bg-gray-400" disabled={trabajando} onClick={guardar}>
            {trabajando ? 'Guardando…' : 'Registrar Gasto'}
          </button>
        </div>
      </div>

      <div>
        <div className="mb-4 flex items-center justify-between">
          <h3 className="text-xl font-bold text-gray-800">Categorías Disponibles</h3>
          <Boton variante="texto" onClick={() => setNueva({ nombre: '', tipo: 'OPERACION', frecuencia: 'UNICO', es_fijo: false, descripcion: '' })}>➕ Nueva</Boton>
        </div>
        <div className="max-h-[42rem] space-y-3 overflow-y-auto rounded-lg border p-4">
          {categorias.map((c) => {
            const u = usoPorCategoria[c.id] || { n: 0, total: 0 }
            return (
              <div key={c.id} className={`cursor-pointer rounded-lg border bg-white p-4 hover:border-blue-300 hover:shadow-sm ${!c.activo ? 'opacity-50' : ''}`} onClick={() => c.activo && elegir(c)}>
                <div className="flex items-start justify-between">
                  <div>
                    <div className="font-semibold text-gray-800">{c.nombre}</div>
                    {c.es_fijo && <span className="rounded bg-blue-100 px-2 text-xs text-blue-700">Fijo</span>}
                  </div>
                  <div className="flex items-center gap-2">
                    <span className="text-sm text-gray-500">{c.tipo}</span>
                    <button className="text-xs text-blue-600 hover:underline" onClick={(e) => { e.stopPropagation(); setNueva(c) }}>Editar</button>
                  </div>
                </div>
                {c.descripcion && <div className="mt-1 text-sm text-gray-600">{c.descripcion}</div>}
                <div className="mt-1 flex justify-between text-xs text-gray-500">
                  <span>Frecuencia: {c.frecuencia}</span>
                  <span>{u.n} gastos • {dinero(u.total, s.moneda)}</span>
                </div>
              </div>
            )
          })}
        </div>
      </div>
      <EditarCategoria datos={nueva} onCerrar={() => setNueva(null)} onListo={(c) => { setNueva(null); onCambio(); if (c?.activo) elegir(c) }} />
    </div>
  )
}

function EditarCategoria({ datos, onCerrar, onListo }) {
  const s = useSesion()
  const [f, setF] = useState(null)
  const [error, setError] = useState('')
  useEffect(() => {
    setF(datos ? { ...datos, descripcion: datos.descripcion || '', activo: datos.activo ?? true } : null)
    setError('')
  }, [datos])
  if (!f) return null
  const guardar = async () => {
    if (!f.nombre.trim()) return setError('Escribe el nombre')
    try {
      const fila = { nombre: f.nombre.trim(), tipo: f.tipo, frecuencia: f.frecuencia, es_fijo: f.es_fijo, descripcion: f.descripcion.trim() || null, activo: f.activo }
      const [c] = f.id
        ? await consulta(supabase.from('categorias_gasto').update(fila).eq('id', f.id).select())
        : await consulta(supabase.from('categorias_gasto').insert({ ...fila, negocio_id: s.negocio.id }).select())
      onListo(f.id ? null : c)
    } catch (e) {
      setError(e.message)
    }
  }
  return (
    <Modal abierto titulo={f.id ? `Editar categoría — ${datos.nombre}` : 'Nueva categoría de gasto'} onCerrar={onCerrar}>
      <div className="space-y-4">
        <Campo etiqueta="Nombre *"><Input value={f.nombre} onChange={(e) => setF({ ...f, nombre: e.target.value })} autoFocus /></Campo>
        <Campo etiqueta="Descripción"><Input value={f.descripcion} onChange={(e) => setF({ ...f, descripcion: e.target.value })} /></Campo>
        <div className="grid grid-cols-2 gap-4">
          <Campo etiqueta="Tipo"><Select value={f.tipo} onChange={(e) => setF({ ...f, tipo: e.target.value })}>{TIPOS.map((t) => <option key={t}>{t}</option>)}</Select></Campo>
          <Campo etiqueta="Frecuencia"><Select value={f.frecuencia} onChange={(e) => setF({ ...f, frecuencia: e.target.value })}>{PERIODOS.map(([k, t]) => <option key={k} value={k}>{t}</option>)}</Select></Campo>
        </div>
        <label className="flex items-center gap-2 text-sm"><input type="checkbox" checked={f.es_fijo} onChange={(e) => setF({ ...f, es_fijo: e.target.checked })} /> Gasto fijo</label>
        {f.id && <label className="flex items-center gap-2 text-sm"><input type="checkbox" checked={f.activo} onChange={(e) => setF({ ...f, activo: e.target.checked })} /> Activa</label>}
        <Aviso>{error}</Aviso>
        <div className="flex justify-end gap-2">
          <Boton variante="secundario" onClick={onCerrar}>Cancelar</Boton>
          <Boton onClick={guardar}>Guardar</Boton>
        </div>
      </div>
    </Modal>
  )
}

function Lista({ gastos, onCambio, puedeEditar, desde, hasta }) {
  const s = useSesion()
  const [q, setQ] = useState('')
  const [verAnulados, setVerAnulados] = useState(false)
  const [anular, setAnular] = useState(null)
  const [motivo, setMotivo] = useState('')
  const [error, setError] = useState('')
  const filas = useMemo(() => {
    const t = sinTildes(q).split(/\s+/).filter(Boolean)
    return (gastos || []).filter((g) => {
      if (!verAnulados && g.estado === 'ANULADO') return false
      const txt = sinTildes(`${g.folio} ${g.categorias_gasto?.nombre} ${g.concepto} ${g.proveedor} ${g.nit_proveedor} ${g.notas}`)
      return t.every((p) => txt.includes(p))
    })
  }, [gastos, q, verAnulados])
  const total = filas.filter((g) => g.estado === 'REGISTRADO').reduce((a, g) => a + Number(g.monto), 0)

  const confirmar = async () => {
    try {
      await consulta(supabase.from('gastos').update({ estado: 'ANULADO', motivo_anulacion: motivo }).eq('id', anular.id).select('id'))
      setAnular(null)
      setMotivo('')
      onCambio()
    } catch (e) {
      setError(e.message)
    }
  }
  const exportar = () => {
    const cab = ['Folio', 'Fecha', 'Categoría', 'Descripción', 'Monto', 'Método', 'Proveedor', 'NIT', 'Deducible', 'Estado', 'Registró']
    const lineas = filas.map((g) => [g.folio, g.fecha, g.categorias_gasto?.nombre, g.concepto, g.monto, g.metodo_pago, g.proveedor, g.nit_proveedor, g.es_deducible ? 'Sí' : 'No', g.estado, g.usuarios?.nombre])
    const csv = [cab, ...lineas].map((l) => l.map((x) => `"${String(x ?? '').replace(/"/g, '""')}"`).join(',')).join('\r\n')
    const a = document.createElement('a')
    a.href = URL.createObjectURL(new Blob(['﻿' + csv], { type: 'text/csv;charset=utf-8' }))
    a.download = `gastos_${desde}_${hasta}.csv`
    a.click()
  }

  if (!gastos) return <Cargando />
  return (
    <div>
      <div className="mb-4 flex flex-wrap items-center justify-between gap-3">
        <div className="flex flex-wrap items-center gap-3">
          <Input className="!w-72" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Buscar por categoría, descripción, proveedor…" />
          <label className="flex items-center gap-2 text-sm"><input type="checkbox" checked={verAnulados} onChange={(e) => setVerAnulados(e.target.checked)} /> Ver anulados</label>
        </div>
        <div className="flex items-center gap-3">
          <span className="text-sm text-gray-600">{filas.length} gasto(s) del {dma(desde)} al {dma(hasta)} · <strong>{dinero(total, s.moneda)}</strong></span>
          <Boton variante="secundario" onClick={exportar}>⬇️ Exportar CSV</Boton>
        </div>
      </div>
      <Aviso>{error}</Aviso>
      <div className="overflow-x-auto rounded-lg border">
        <Tabla className="w-full">
          <thead className="bg-gray-50">
            <tr>
              {['Folio', 'Fecha', 'Categoría', 'Descripción', 'Método', 'Proveedor', 'Monto', ''].map((t, i) => <th key={i} className={`${claseTh} ${t === 'Monto' ? 'text-right' : ''}`}>{t}</th>)}
            </tr>
          </thead>
          <tbody className="divide-y">
            {filas.length === 0 && <tr><td colSpan={8} className="py-8 text-center text-gray-500">No hay gastos en este período</td></tr>}
            {filas.map((g) => (
              <tr key={g.id} className={g.estado === 'ANULADO' ? 'bg-red-50 text-gray-400 line-through' : 'hover:bg-gray-50'}>
                <td className={`${claseTd} font-medium`}>{g.folio}</td>
                <td className={claseTd}>{dma(g.fecha)}</td>
                <td className={claseTd}>
                  {g.categorias_gasto?.nombre}
                  {g.es_deducible && <span className="ml-1 rounded bg-green-100 px-1 text-xs text-green-700 no-underline">Deducible</span>}
                </td>
                <td className={claseTd}>
                  {g.concepto}
                  {g.notas && <div className="text-xs text-gray-500">{g.notas}</div>}
                  {g.estado === 'ANULADO' && <div className="text-xs text-red-600 no-underline">Anulado: {g.motivo_anulacion}</div>}
                </td>
                <td className={claseTd}>{METODOS.find((m) => m[0] === g.metodo_pago)?.[1] || g.metodo_pago}</td>
                <td className={claseTd}>{g.proveedor}{g.nit_proveedor && <div className="text-xs text-gray-500">NIT {g.nit_proveedor}</div>}</td>
                <td className={`${claseTd} text-right font-semibold`}>{dinero(g.monto, s.moneda)}</td>
                <td className={claseTd}>
                  {puedeEditar && g.estado === 'REGISTRADO' && (
                    <button className="rounded bg-red-500 px-2 py-1 text-xs text-white hover:bg-red-600" onClick={() => { setAnular(g); setMotivo(''); setError('') }}>Anular</button>
                  )}
                </td>
              </tr>
            ))}
          </tbody>
        </Tabla>
      </div>
      <Modal abierto={Boolean(anular)} titulo={`Anular gasto ${anular?.folio || ''}`} onCerrar={() => setAnular(null)}>
        <div className="space-y-4">
          <p className="text-sm text-gray-600">{anular?.categorias_gasto?.nombre} · {dinero(anular?.monto, s.moneda)}. El gasto queda en el historial marcado como anulado.</p>
          <Campo etiqueta="Motivo *"><Input value={motivo} onChange={(e) => setMotivo(e.target.value)} autoFocus /></Campo>
          <Aviso>{error}</Aviso>
          <div className="flex justify-end gap-2">
            <Boton variante="secundario" onClick={() => setAnular(null)}>Volver</Boton>
            <Boton variante="peligro" disabled={!motivo.trim()} onClick={confirmar}>Anular</Boton>
          </div>
        </div>
      </Modal>
    </div>
  )
}

function Estadisticas({ desde, hasta }) {
  const s = useSesion()
  const m = s.moneda
  const [r, setR] = useState(null)
  const [error, setError] = useState('')
  useEffect(() => {
    setR(null)
    rpc('resumen_gastos', { p_desde: desde, p_hasta: hasta }).then(setR, (e) => setError(e.message))
  }, [desde, hasta])
  if (error) return <Aviso>{error}</Aviso>
  if (!r) return <Cargando />
  const max = Math.max(1, ...r.por_categoria.map((c) => Number(c.total)))
  const balance = Number(r.balance_neto)
  return (
    <div className="space-y-6">
      <div className="grid grid-cols-1 gap-4 sm:grid-cols-2 lg:grid-cols-4">
        <div className="rounded-xl bg-gradient-to-br from-green-500 to-emerald-600 p-6 text-white shadow-lg">
          <div className="text-sm opacity-90">💰 Ingresos Totales</div>
          <div className="my-1 text-3xl font-bold">{dinero(r.ingresos_totales, m)}</div>
          <div className="text-sm opacity-90">Contado {dinero(r.ventas_contado, m)} · Cobros {dinero(r.cobros_credito, m)}</div>
        </div>
        <div className="rounded-xl bg-gradient-to-br from-red-500 to-pink-600 p-6 text-white shadow-lg">
          <div className="text-sm opacity-90">💸 Total Gastos Reales</div>
          <div className="my-1 text-3xl font-bold">{dinero(r.total_gastos_reales, m)}</div>
          <div className="text-sm opacity-90">Operativos {dinero(r.gastos_operativos, m)} · Compras {dinero(r.compras_mercaderia, m)}</div>
        </div>
        <div className={`rounded-xl bg-gradient-to-br ${balance >= 0 ? 'from-blue-500 to-indigo-600' : 'from-orange-500 to-red-600'} p-6 text-white shadow-lg`}>
          <div className="text-sm opacity-90">📊 Balance Neto</div>
          <div className="my-1 text-3xl font-bold">{dinero(balance, m)}</div>
          <div className="text-sm opacity-90">Ingresos − gastos − compras</div>
        </div>
        <div className="rounded-xl bg-gradient-to-br from-purple-500 to-violet-600 p-6 text-white shadow-lg">
          <div className="text-sm opacity-90">📈 Margen Neto</div>
          <div className="my-1 text-3xl font-bold">{Number(r.margen_pct).toFixed(1)}%</div>
          <div className="text-sm opacity-90">Balance / ingresos</div>
        </div>
      </div>

      <div className="grid grid-cols-1 gap-6 lg:grid-cols-3">
        <div className="lg:col-span-2">
          <h3 className="mb-3 text-lg font-semibold">Gastos por Categoría</h3>
          {r.por_categoria.length === 0 ? (
            <p className="py-8 text-center text-gray-500">No hay gastos registrados en el período</p>
          ) : (
            <div className="space-y-3">
              {r.por_categoria.map((c) => (
                <div key={c.categoria}>
                  <div className="flex justify-between text-sm">
                    <span>{c.categoria} <span className="text-xs text-gray-500">({c.cantidad})</span></span>
                    <span className="font-semibold">{dinero(c.total, m)}</span>
                  </div>
                  <div className="mt-1 h-2 rounded-full bg-gray-200">
                    <div className="h-2 rounded-full bg-gradient-to-r from-red-400 to-pink-500" style={{ width: `${(Number(c.total) / max) * 100}%` }} />
                  </div>
                </div>
              ))}
            </div>
          )}
        </div>
        <div>
          <h3 className="mb-3 text-lg font-semibold">Por Tipo</h3>
          <Tabla className="w-full text-sm">
            <tbody className="divide-y">
              {r.por_tipo.map((t) => (
                <tr key={t.tipo}>
                  <td className="py-2">{t.tipo}</td>
                  <td className="py-2 text-right font-semibold">{dinero(t.total, m)}</td>
                  <td className="py-2 text-right text-gray-500">{Number(r.gastos_operativos) > 0 ? ((Number(t.total) / Number(r.gastos_operativos)) * 100).toFixed(0) : 0}%</td>
                </tr>
              ))}
            </tbody>
          </Tabla>
          <p className="mt-4 text-xs text-gray-500">Las compras de mercadería se toman de Ingresos (compras registradas en el período).</p>
        </div>
      </div>
    </div>
  )
}
