import { Fragment, useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { useNavigate, useSearchParams } from 'react-router-dom'
import { useSesion } from '../lib/sesion'
import { useCatalogo } from '../lib/catalogo'
import { rpc } from '../lib/supabase'
import { buscar } from '../lib/busqueda'
import { dinero, fecha, fechaHora, numero } from '../lib/formato'
import { documentoAbono, imprimirEstadoCuenta } from '../lib/recibos'
import { cargarDocumento } from '../lib/documentos'
import { SelectorFormato } from './Ventas'
import Autocompletar, { Resaltar } from '../componentes/Autocompletar'
import ModalRecibo from '../componentes/ModalRecibo'
import { Aviso, Boton, Campo, Cargando, Input, Modal, Select, Seccion, Tarjeta, claseTd, claseTh } from '../componentes/ui'
import Tabla from '../componentes/Tabla'

// ---------------------------------------------------------------------------
// Utilidades comunes
// ---------------------------------------------------------------------------
function useCuentas() {
  const [cuentas, setCuentas] = useState(null)
  const [error, setError] = useState('')
  const cargar = useCallback(async () => {
    try {
      setCuentas(await rpc('creditos_resumen', { p_q: null, p_estado: null }))
      setError('')
    } catch (e) {
      setError(e.message)
      setCuentas([])
    }
  }, [])
  useEffect(() => {
    cargar()
  }, [cargar])
  return { cuentas, error, cargar }
}

const num = (x) => (x == null ? null : Number(x))

function filtrar(cuentas, q) {
  if (!q.trim()) return cuentas
  return buscar(cuentas.map((c) => ({ ...c, _t: `${c.codigo} ${c.nombre} ${c.nit} ${c.telefono || ''}`.toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '') })), q, (c) => c._t, {
    limite: 500,
    nombre: (c) => c.nombre,
    exactos: (c) => [c.codigo, c.nit],
  })
}

const ESTILO_ESTADO = { ACTIVA: 'bg-green-100 text-green-700', SUSPENDIDA: 'bg-yellow-100 text-yellow-800', CERRADA: 'bg-gray-200 text-gray-600' }
function Insignia({ estado }) {
  return <span className={`rounded-full px-3 py-1 text-xs font-semibold ${ESTILO_ESTADO[estado] || 'bg-gray-100'}`}>{estado}</span>
}

function Fila({ etiqueta, valor, clase = '' }) {
  return (
    <div className="flex justify-between text-sm">
      <span className="text-gray-600">{etiqueta}</span>
      <span className={clase}>{valor}</span>
    </div>
  )
}

// Tarjeta de cliente (Registro de Pagos y Estado de Cuenta del sistema anterior)
function TarjetaCliente({ c, onClick, azul, moneda }) {
  return (
    <button
      onClick={onClick}
      className={`rounded-xl p-6 text-left shadow-md transition-all hover:-translate-y-0.5 hover:shadow-lg ${azul ? 'bg-blue-50' : 'border border-gray-100 bg-white'}`}
    >
      <div className="mb-3 flex items-start justify-between gap-2">
        <h3 className="font-bold text-gray-800">{c.nombre}</h3>
        <Insignia estado={c.estado} />
      </div>
      <p className="mb-3 text-sm text-gray-600">ID: {c.codigo}</p>
      <div className="space-y-1.5">
        <Fila etiqueta="Límite:" valor={num(c.limite) == null ? 'Sin límite' : dinero(c.limite, moneda)} />
        <Fila etiqueta="Deuda:" valor={dinero(c.saldo, moneda)} clase="text-red-600" />
        <Fila etiqueta="Disponible:" valor={num(c.disponible) == null ? '—' : dinero(c.disponible, moneda)} clase="text-green-600" />
        <Fila etiqueta="Ventas pendientes:" valor={c.ventas_pendientes} />
        {Number(c.ventas_vencidas) > 0 && <Fila etiqueta="Vencidas:" valor={`${c.ventas_vencidas} (${dinero(c.monto_vencido, moneda)})`} clase="font-semibold text-red-600" />}
      </div>
    </button>
  )
}

// ---------------------------------------------------------------------------
// 1. CUENTAS DE CRÉDITO
// ---------------------------------------------------------------------------
export function CuentasCredito() {
  const s = useSesion()
  const navegar = useNavigate()
  const { cuentas, error, cargar } = useCuentas()
  const [q, setQ] = useState('')
  const [estado, setEstado] = useState('')
  const [editar, setEditar] = useState(null)

  const stats = useMemo(() => {
    const l = cuentas || []
    const activas = l.filter((c) => c.estado === 'ACTIVA')
    const conLimite = l.filter((c) => num(c.limite) != null)
    const conSaldo = l.filter((c) => Number(c.saldo) > 0)
    const saldo = l.reduce((a, c) => a + Number(c.saldo), 0)
    return {
      activas: activas.length,
      total: l.length,
      limite: conLimite.reduce((a, c) => a + Number(c.limite), 0),
      disponible: conLimite.reduce((a, c) => a + Number(c.disponible), 0),
      saldo,
      promedio: conSaldo.length ? saldo / conSaldo.length : 0,
      susp: l.filter((c) => c.estado === 'SUSPENDIDA').length,
      cerr: l.filter((c) => c.estado === 'CERRADA').length,
      vencidas: l.filter((c) => Number(c.ventas_vencidas) > 0).length,
    }
  }, [cuentas])

  const filas = useMemo(() => filtrar((cuentas || []).filter((c) => !estado || c.estado === estado), q), [cuentas, q, estado])

  if (!cuentas) return <Tarjeta><Cargando texto="Cargando cuentas de crédito…" /></Tarjeta>

  return (
    <div className="space-y-6">
      <div className="grid grid-cols-1 gap-4 sm:grid-cols-2 lg:grid-cols-4">
        <Estadistica color="from-blue-500 to-blue-600" titulo="Cuentas Activas" valor={stats.activas} sub={`Total: ${stats.total}`} />
        <Estadistica color="from-green-500 to-green-600" titulo="Límite Total" valor={dinero(stats.limite, s.moneda)} sub={`Disponible: ${dinero(stats.disponible, s.moneda)}`} />
        <Estadistica color="from-purple-500 to-purple-600" titulo="Saldo Pendiente" valor={dinero(stats.saldo, s.moneda)} sub={`Promedio: ${dinero(stats.promedio, s.moneda)}`} />
        <Estadistica color="from-orange-500 to-orange-600" titulo="Cuentas Especiales" valor={stats.susp + stats.cerr} sub={`${stats.susp} susp / ${stats.cerr} cerr${stats.vencidas ? ` · ${stats.vencidas} con vencidas` : ''}`} />
      </div>

      <Tarjeta
        titulo={`Cuentas de Crédito (${filas.length})`}
        acciones={
          <div className="flex flex-wrap gap-2">
            <Select className="!w-auto" value={estado} onChange={(e) => setEstado(e.target.value)}>
              <option value="">Todos los estados</option>
              <option value="ACTIVA">Activas</option>
              <option value="SUSPENDIDA">Suspendidas</option>
              <option value="CERRADA">Cerradas</option>
            </Select>
            <Input className="!w-64" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Buscar cliente o ID..." />
            {s.puede('credito.gestionar') && (
              <button className="rounded-lg bg-blue-600 px-5 py-2 font-medium text-white hover:bg-blue-700" onClick={() => setEditar({ nueva: true })}>
                Nueva Cuenta
              </button>
            )}
          </div>
        }
      >
        <Aviso>{error}</Aviso>
        <div className="overflow-x-auto rounded-lg border">
          <Tabla className="w-full" exportar="Cuentas de crédito">
            <thead className="bg-gray-50 text-xs uppercase tracking-wider text-gray-500">
              <tr>
                <th className="px-6 py-3 text-left font-medium">Cliente</th>
                <th className="px-6 py-3 text-left font-medium">Límite / Saldo</th>
                <th className="px-6 py-3 text-left font-medium">Estado</th>
                <th className="px-6 py-3 text-left font-medium">Apertura</th>
                <th className="px-6 py-3 text-left font-medium">Uso</th>
                <th className="px-6 py-3 text-left font-medium">Acciones</th>
              </tr>
            </thead>
            <tbody className="divide-y">
              {filas.map((c) => {
                const uso = num(c.limite) ? Math.min(100, (Number(c.saldo) / Number(c.limite)) * 100) : null
                return (
                  <tr key={c.cuenta_id} className="hover:bg-gray-50">
                    <td className="px-6 py-4">
                      <div className="font-medium text-gray-900">{c.nombre}</div>
                      <div className="text-sm text-gray-500">ID: {c.codigo}</div>
                      {Number(c.ventas_vencidas) > 0 && <div className="text-xs font-semibold text-red-600">⚠ {c.ventas_vencidas} venta(s) vencida(s)</div>}
                    </td>
                    <td className="px-6 py-4 text-sm">
                      <div className="grid grid-cols-[auto_auto] gap-x-6">
                        <span className="font-medium">Límite:</span>
                        <span className="text-right text-blue-600">{num(c.limite) == null ? 'Sin límite' : dinero(c.limite, s.moneda)}</span>
                        <span className="font-medium">Saldo:</span>
                        <span className="text-right">{dinero(c.saldo, s.moneda)}</span>
                        <span className="font-medium">Disponible:</span>
                        <span className="text-right text-green-600">{num(c.disponible) == null ? '—' : dinero(c.disponible, s.moneda)}</span>
                      </div>
                    </td>
                    <td className="px-6 py-4"><Insignia estado={c.estado} /></td>
                    <td className="px-6 py-4 text-sm text-gray-600">{fecha(c.apertura)}</td>
                    <td className="px-6 py-4">
                      {uso == null ? (
                        <span className="text-xs text-gray-500">Sin límite</span>
                      ) : (
                        <div className="w-28">
                          <div className="h-1.5 rounded-full bg-gray-200">
                            <div className={`h-1.5 rounded-full ${uso > 80 ? 'bg-red-500' : uso > 40 ? 'bg-orange-500' : 'bg-green-500'}`} style={{ width: `${uso}%` }} />
                          </div>
                          <div className="mt-1 text-center text-xs text-gray-500">{uso.toFixed(1)}% utilizado</div>
                        </div>
                      )}
                    </td>
                    <td className="space-x-4 whitespace-nowrap px-6 py-4 text-sm">
                      {s.puede('credito.gestionar') && <button className="text-blue-600 hover:text-blue-800" onClick={() => setEditar(c)}>Editar</button>}
                      <button className="text-green-600 hover:text-green-800" onClick={() => navegar(`/credito/estado?cliente=${c.cliente_id}`)}>Estado</button>
                    </td>
                  </tr>
                )
              })}
              {!filas.length && (
                <tr><td colSpan={6} className="py-8 text-center text-gray-500">No hay cuentas de crédito{q ? ' que coincidan' : ''}.</td></tr>
              )}
            </tbody>
          </Tabla>
        </div>
      </Tarjeta>
      <EditarCuenta datos={editar} onCerrar={() => setEditar(null)} onListo={() => { setEditar(null); cargar() }} />
    </div>
  )
}

function Estadistica({ color, titulo, valor, sub }) {
  return (
    <div className={`rounded-2xl bg-gradient-to-r ${color} p-6 text-white shadow-lg`}>
      <div className="text-sm opacity-90">{titulo}</div>
      <div className="my-1 text-3xl font-bold">{valor}</div>
      <div className="text-xs opacity-90">{sub}</div>
    </div>
  )
}

function EditarCuenta({ datos, onCerrar, onListo }) {
  const s = useSesion()
  const cat = useCatalogo()
  const [f, setF] = useState(null)
  const [q, setQ] = useState('')
  const [error, setError] = useState('')
  useEffect(() => {
    setError('')
    setQ('')
    if (!datos) return setF(null)
    setF(
      datos.nueva
        ? { cliente: null, limite: String(s.negocio?.credito_limite_default || ''), dias: String(s.negocio?.credito_dias_default || 30), estado: 'ACTIVA', notas: '' }
        : { cliente: { id: datos.cliente_id, nombre: datos.nombre, codigo: datos.codigo }, limite: num(datos.limite) == null ? '' : String(datos.limite), dias: String(datos.dias_credito), estado: datos.estado, notas: datos.notas || '' },
    )
  }, [datos, s.negocio])
  const resultados = useMemo(
    () => buscar(cat.clientesActivos.filter((c) => !c.es_consumidor_final), q, (c) => c._texto, { limite: 8, nombre: (c) => c.nombre, exactos: (c) => [c.nit, c.codigo] }),
    [cat.clientesActivos, q],
  )
  if (!datos || !f) return null

  const guardar = async () => {
    setError('')
    try {
      if (!f.cliente) throw new Error('Selecciona el cliente')
      await rpc('guardar_cuenta_credito', {
        p_cliente: f.cliente.id,
        p_limite: f.limite.trim() === '' ? null : numero(f.limite),
        p_dias: Math.round(numero(f.dias)) || 30,
        p_estado: f.estado,
        p_notas: f.notas || null,
      })
      onListo()
    } catch (e) {
      setError(e.message)
    }
  }

  return (
    <Modal abierto titulo={datos.nueva ? 'Nueva cuenta de crédito' : `Editar cuenta — ${datos.nombre}`} onCerrar={onCerrar}>
      <div className="space-y-4">
        <Campo etiqueta="Cliente">
          {f.cliente ? (
            <div className="flex items-center justify-between rounded-lg border-2 border-green-300 bg-green-50 px-4 py-2">
              <span>{f.cliente.nombre} <span className="text-sm text-gray-500">({f.cliente.codigo})</span></span>
              {datos.nueva && <button className="text-sm text-red-500" onClick={() => setF({ ...f, cliente: null })}>✕</button>}
            </div>
          ) : (
            <Autocompletar
              valor={q}
              onCambio={setQ}
              resultados={resultados}
              onElegir={(c) => setF({ ...f, cliente: c })}
              placeholder="Buscar cliente por nombre, NIT o código"
              renderItem={(c) => (
                <div>
                  <Resaltar texto={c.nombre} q={q} /> <span className="text-xs text-gray-500">{c.codigo} · NIT {c.nit}</span>
                </div>
              )}
            />
          )}
        </Campo>
        <div className="grid grid-cols-2 gap-4">
          <Campo etiqueta={`Límite de crédito (${s.moneda})`} ayuda="Vacío = sin límite">
            <Input inputMode="decimal" value={f.limite} onChange={(e) => setF({ ...f, limite: e.target.value })} />
          </Campo>
          <Campo etiqueta="Días de crédito">
            <Input inputMode="numeric" value={f.dias} onChange={(e) => setF({ ...f, dias: e.target.value })} />
          </Campo>
        </div>
        <Campo etiqueta="Estado" ayuda="Suspendida o cerrada: no permite nuevas ventas al crédito (sí recibir pagos).">
          <Select value={f.estado} onChange={(e) => setF({ ...f, estado: e.target.value })}>
            <option value="ACTIVA">Activa</option>
            <option value="SUSPENDIDA">Suspendida</option>
            <option value="CERRADA">Cerrada</option>
          </Select>
        </Campo>
        <Campo etiqueta="Notas"><Input value={f.notas} onChange={(e) => setF({ ...f, notas: e.target.value })} /></Campo>
        {!datos.nueva && <p className="text-sm text-gray-600">Saldo actual: <b>{dinero(datos.saldo, s.moneda)}</b></p>}
        <Aviso>{error}</Aviso>
        <div className="flex justify-end gap-2">
          <Boton variante="secundario" onClick={onCerrar}>Cancelar</Boton>
          <Boton onClick={guardar}>Guardar</Boton>
        </div>
      </div>
    </Modal>
  )
}

// ---------------------------------------------------------------------------
// 2. REGISTRO DE PAGOS (abonos)
// ---------------------------------------------------------------------------
const METODOS = ['EFECTIVO', 'TRANSFERENCIA', 'DEPÓSITO', 'TARJETA', 'CHEQUE']

export function PagosCredito() {
  const s = useSesion()
  const [params, setParams] = useSearchParams()
  const { cuentas, error, cargar } = useCuentas()
  const [q, setQ] = useState('')
  const [recientes, setRecientes] = useState([])
  const [formato, setFormato] = useState(localStorage.getItem('formato_recibo') || 'normal')
  const [recibo, setRecibo] = useState(null) // reimpresión: se decide en el modal
  const [anular, setAnular] = useState(null)
  const clienteId = params.get('cliente')
  const seleccion = (cuentas || []).find((c) => c.cliente_id === clienteId)

  useEffect(() => localStorage.setItem('formato_recibo', formato), [formato])
  const cargarRecientes = useCallback(() => rpc('abonos_recientes', { p_limite: 10 }).then(setRecientes).catch(() => setRecientes([])), [])
  useEffect(() => { cargarRecientes() }, [cargarRecientes])

  const reimprimir = async (a) => {
    const ec = await rpc('estado_cuenta', { p_cliente: a.cliente_id, p_desde: null })
    const ab = ec.abonos.find((x) => x.id === a.id)
    setRecibo(documentoAbono(ab, ec.cliente, null, null, ab.recibido_por, s.moneda))
  }

  const filas = useMemo(() => filtrar(cuentas || [], q), [cuentas, q])

  return (
    <div className="space-y-6">
      <Tarjeta titulo="Registro de Pagos de Crédito" acciones={<SelectorFormato formato={formato} setFormato={setFormato} />}>
        {!seleccion ? (
          <>
            <input
              className="mb-6 w-full rounded-lg border border-gray-200 px-12 py-4 shadow-sm outline-none focus:ring-2 focus:ring-blue-500"
              value={q}
              onChange={(e) => setQ(e.target.value)}
              placeholder="Buscar cliente por nombre o ID..."
              autoFocus
            />
            <Aviso>{error}</Aviso>
            {!cuentas ? (
              <Cargando />
            ) : (
              <div className="grid grid-cols-1 gap-6 md:grid-cols-2 lg:grid-cols-3">
                {filas.map((c) => (
                  <TarjetaCliente key={c.cuenta_id} c={c} azul moneda={s.moneda} onClick={() => setParams({ cliente: c.cliente_id })} />
                ))}
                {!filas.length && <p className="col-span-full py-8 text-center text-gray-500">No hay clientes con cuenta de crédito.</p>}
              </div>
            )}
          </>
        ) : (
          <RegistrarPago
            cuenta={seleccion}
            formato={formato}
            setFormato={setFormato}
            onVolver={() => setParams({})}
            onListo={() => { cargar(); cargarRecientes() }}
          />
        )}
      </Tarjeta>

      <Tarjeta titulo="Últimos pagos registrados">
        <div className="overflow-x-auto">
          <Tabla className="w-full" exportar="Pagos de crédito">
            <thead className="bg-gray-100">
              <tr>
                <th className={claseTh}>Pago</th><th className={claseTh}>Fecha</th><th className={claseTh}>Cliente</th>
                <th className={claseTh}>Monto</th><th className={claseTh}>Forma</th><th className={claseTh}>Recibió</th><th className={claseTh}>Acciones</th>
              </tr>
            </thead>
            <tbody>
              {recientes.map((a) => (
                <tr key={a.id} className={`border-b ${a.estado === 'ANULADO' ? 'text-gray-400' : ''}`}>
                  <td className={`${claseTd} font-medium`}>{a.folio}{a.estado === 'ANULADO' && <span className="ml-1 rounded bg-red-100 px-1 text-xs text-red-600">ANULADO</span>}</td>
                  <td className={claseTd}>{fechaHora(a.fecha)}</td>
                  <td className={claseTd}>{a.cliente}</td>
                  <td className={`${claseTd} font-medium ${a.estado === 'ANULADO' ? '' : 'text-green-600'}`}>{dinero(a.monto, s.moneda)}</td>
                  <td className={claseTd}>{a.metodo_pago}{a.referencia ? ` · ${a.referencia}` : ''}</td>
                  <td className={claseTd}>{a.recibido_por}</td>
                  <td className="whitespace-nowrap px-4 py-2 text-sm">
                    <button className="mr-2 rounded bg-blue-500 px-2 py-1 text-white hover:bg-blue-600" title="Reimprimir recibo" onClick={() => reimprimir(a)}>🧾</button>
                    {a.estado !== 'ANULADO' && s.puede('credito.anular_abono') && (
                      <button className="rounded bg-red-500 px-2 py-1 text-white hover:bg-red-600" title="Anular pago" onClick={() => setAnular(a)}>🗑️</button>
                    )}
                  </td>
                </tr>
              ))}
              {!recientes.length && <tr><td colSpan={7} className="py-6 text-center text-gray-500">Aún no hay pagos registrados.</td></tr>}
            </tbody>
          </Tabla>
        </div>
        <p className="mt-3 text-sm text-gray-600">
          Total de últimos {recientes.length} pagos: <b>{dinero(recientes.filter((a) => a.estado !== 'ANULADO').reduce((x, a) => x + Number(a.monto), 0), s.moneda)}</b>
        </p>
      </Tarjeta>
      <AnularAbono abono={anular} onCerrar={() => setAnular(null)} onListo={() => { setAnular(null); cargar(); cargarRecientes() }} />
      <ModalRecibo doc={recibo} onCerrar={() => setRecibo(null)} formato={formato} setFormato={setFormato} />
    </div>
  )
}

function RegistrarPago({ cuenta, formato, setFormato, onVolver, onListo }) {
  const s = useSesion()
  const [recibo, setRecibo] = useState(null) // { doc, aviso }: se decide en el modal si imprimir
  const [ec, setEc] = useState(null)
  const [modo, setModo] = useState('general')
  const [marcadas, setMarcadas] = useState([])
  const [monto, setMonto] = useState('')
  const [metodo, setMetodo] = useState('EFECTIVO')
  const [referencia, setReferencia] = useState('')
  const [notas, setNotas] = useState('')
  const [error, setError] = useState('')
  const [guardando, setGuardando] = useState(false)

  const cargarEc = useCallback(() => rpc('estado_cuenta', { p_cliente: cuenta.cliente_id, p_desde: null }).then(setEc).catch((e) => setError(e.message)), [cuenta.cliente_id])
  useEffect(() => { cargarEc() }, [cargarEc])

  const pendientes = (ec?.ventas || []).filter((v) => v.estado === 'COMPLETADA' && Number(v.saldo_pendiente) > 0)
  const totalMarcado = pendientes.filter((v) => marcadas.includes(v.id)).reduce((a, v) => a + Number(v.saldo_pendiente), 0)
  const saldo = Number(ec?.cuenta?.saldo ?? cuenta.saldo)

  useEffect(() => {
    if (modo === 'especifico') setMonto(totalMarcado ? totalMarcado.toFixed(2) : '')
  }, [modo, totalMarcado])

  const registrar = async () => {
    setError('')
    const m = numero(monto)
    if (m <= 0) return setError('Escribe el monto del pago.')
    if (m > saldo + 0.001) return setError(`El pago no puede ser mayor que la deuda (${dinero(saldo, s.moneda)}).`)
    if (modo === 'especifico' && !marcadas.length) return setError('Marca las ventas a las que se aplicará el pago.')
    setGuardando(true)
    try {
      const r = await rpc('registrar_abono', {
        p_cliente: cuenta.cliente_id, p_monto: m, p_metodo: metodo, p_referencia: referencia || null, p_notas: notas || null,
        p_ventas: modo === 'especifico' ? marcadas : null, p_sucursal: s.sucursalId,
      })
      const doc = documentoAbono(
        { folio: r.folio, fecha: new Date().toISOString(), monto: m, metodo_pago: metodo, referencia, notas, aplicado: r.aplicado },
        ec.cliente, saldo, r.saldo_nuevo, s.usuario?.nombre, s.moneda,
      )
      // Como en ventas: el recibo se muestra en un modal y ahí se decide si imprimirlo
      setRecibo({ doc, aviso: `✅ Pago ${r.folio} registrado por ${dinero(m, s.moneda)}. Saldo nuevo: ${dinero(r.saldo_nuevo, s.moneda)}` })
      setMonto(''); setReferencia(''); setNotas(''); setMarcadas([])
      cargarEc()
      onListo()
    } catch (e) {
      setError(e.message)
    } finally {
      setGuardando(false)
    }
  }

  return (
    <div className="space-y-6">
      <button className="text-sm text-blue-600 hover:underline" onClick={onVolver}>← Volver a la lista de clientes</button>
      <div className="grid grid-cols-1 gap-4 md:grid-cols-4">
        <div className="rounded-xl bg-gray-50 p-4 md:col-span-1">
          <div className="text-lg font-bold">{cuenta.nombre}</div>
          <div className="text-sm text-gray-500">ID: {cuenta.codigo} · NIT {cuenta.nit}</div>
          {cuenta.telefono && <div className="text-sm text-gray-500">Tel. {cuenta.telefono}</div>}
          <div className="mt-2"><Insignia estado={cuenta.estado} /></div>
        </div>
        <Caja titulo="Límite de Crédito" valor={num(cuenta.limite) == null ? 'Sin límite' : dinero(cuenta.limite, s.moneda)} />
        <Caja titulo="Saldo Pendiente" valor={dinero(saldo, s.moneda)} clase="text-red-600" />
        <Caja titulo="Límite Disponible" valor={num(cuenta.limite) == null ? '—' : dinero(Number(cuenta.limite) - saldo, s.moneda)} clase="text-green-600" />
      </div>

      <div className="grid grid-cols-1 gap-8 lg:grid-cols-2">
        <div className="rounded-xl bg-gray-50 p-6">
          <h3 className="mb-4 text-lg font-semibold">Ventas pendientes ({pendientes.length})</h3>
          {!ec ? <Cargando /> : !pendientes.length ? (
            <p className="py-6 text-center text-gray-500">Este cliente no tiene ventas pendientes de pago.</p>
          ) : (
            <Tabla className="w-full bg-white">
              <thead><tr>
                {modo === 'especifico' && <th className={claseTh}></th>}
                <th className={claseTh}>Venta</th><th className={claseTh}>Fecha</th><th className={claseTh}>Vence</th><th className={claseTh}>Total</th><th className={claseTh}>Saldo</th>
              </tr></thead>
              <tbody>
                {pendientes.map((v) => (
                  <tr key={v.id} className={`border-b ${v.vencida ? 'bg-red-50' : ''}`}>
                    {modo === 'especifico' && (
                      <td className="px-4"><input type="checkbox" checked={marcadas.includes(v.id)} onChange={(e) => setMarcadas(e.target.checked ? [...marcadas, v.id] : marcadas.filter((x) => x !== v.id))} /></td>
                    )}
                    <td className={`${claseTd} font-medium`}>{v.folio}</td>
                    <td className={claseTd}>{fecha(v.fecha)}</td>
                    <td className={`${claseTd} ${v.vencida ? 'font-semibold text-red-600' : ''}`}>{fecha(v.fecha_vencimiento)}{v.vencida && ' (vencida)'}</td>
                    <td className={claseTd}>{dinero(v.total, s.moneda)}</td>
                    <td className={`${claseTd} font-medium text-red-600`}>{dinero(v.saldo_pendiente, s.moneda)}</td>
                  </tr>
                ))}
              </tbody>
            </Tabla>
          )}
        </div>

        <div className="rounded-xl bg-gray-50 p-6">
          <h3 className="mb-4 text-lg font-semibold">Registrar pago</h3>
          <div className="space-y-4">
            <div className="flex flex-col gap-3 sm:flex-row">
              {[
                ['general', 'Pago General (FIFO)', 'Se aplica a las ventas más antiguas primero'],
                ['especifico', 'Pago Específico', 'Elige a qué ventas aplicarlo'],
              ].map(([v, t, d]) => (
                <label key={v} className={`flex-1 cursor-pointer rounded-lg border-2 p-3 ${modo === v ? 'border-green-500 bg-green-50' : 'border-gray-300 bg-white'}`}>
                  <div className="flex items-center gap-2">
                    <input type="radio" className="h-4 w-4 accent-green-600" checked={modo === v} onChange={() => setModo(v)} />
                    <div><div className="font-medium">{t}</div><div className="text-xs text-gray-600">{d}</div></div>
                  </div>
                </label>
              ))}
            </div>
            <Campo etiqueta={`Monto (${s.moneda})`}>
              <div className="flex gap-2">
                <Input inputMode="decimal" value={monto} onChange={(e) => setMonto(e.target.value.replace(',', '.'))} placeholder="0.00" />
                <Boton variante="secundario" onClick={() => setMonto(saldo.toFixed(2))} disabled={!saldo}>Todo</Boton>
              </div>
            </Campo>
            <div className="grid grid-cols-2 gap-4">
              <Campo etiqueta="Forma de pago">
                <Select value={metodo} onChange={(e) => setMetodo(e.target.value)}>{METODOS.map((m) => <option key={m}>{m}</option>)}</Select>
              </Campo>
              <Campo etiqueta="Referencia / No. boleta"><Input value={referencia} onChange={(e) => setReferencia(e.target.value)} placeholder="Opcional" /></Campo>
            </div>
            <Campo etiqueta="Notas"><Input value={notas} onChange={(e) => setNotas(e.target.value)} placeholder="Opcional" /></Campo>
            <Aviso>{error}</Aviso>
            <button
              onClick={registrar}
              disabled={guardando || !saldo || !s.puede('credito.abonar')}
              className={`w-full rounded-lg py-3 font-medium transition-all ${guardando || !saldo ? 'cursor-not-allowed bg-gray-400 text-gray-200' : 'bg-gradient-to-r from-green-500 to-emerald-600 text-white hover:from-green-600 hover:to-emerald-700 hover:shadow-lg'}`}
            >
              {guardando ? '⏳ Procesando...' : `💰 Registrar Pago${numero(monto) > 0 ? ` (${dinero(numero(monto), s.moneda)})` : ''}`}
            </button>
          </div>
        </div>
      </div>
      <ModalRecibo doc={recibo?.doc} onCerrar={() => setRecibo(null)} formato={formato} setFormato={setFormato} aviso={recibo?.aviso} />
    </div>
  )
}

function Caja({ titulo, valor, clase = '' }) {
  return (
    <div className="rounded-xl bg-gray-50 p-4">
      <div className="text-sm text-gray-600">{titulo}</div>
      <div className={`text-2xl font-bold ${clase}`}>{valor}</div>
    </div>
  )
}

function AnularAbono({ abono, onCerrar, onListo }) {
  const s = useSesion()
  const [motivo, setMotivo] = useState('')
  const [error, setError] = useState('')
  useEffect(() => { setMotivo(''); setError('') }, [abono])
  if (!abono) return null
  const ok = async () => {
    try {
      await rpc('anular_abono', { p_abono: abono.id, p_motivo: motivo })
      onListo()
    } catch (e) {
      setError(e.message)
    }
  }
  return (
    <Modal abierto titulo={`Anular pago ${abono.folio}`} onCerrar={onCerrar} ancho="max-w-sm">
      <div className="space-y-4">
        <p className="text-sm text-gray-600">El monto de {dinero(abono.monto, s.moneda)} volverá a quedar pendiente en las ventas a las que se aplicó.</p>
        <Campo etiqueta="Motivo"><Input value={motivo} onChange={(e) => setMotivo(e.target.value)} autoFocus /></Campo>
        <Aviso>{error}</Aviso>
        <div className="flex justify-end gap-2">
          <Boton variante="secundario" onClick={onCerrar}>Cancelar</Boton>
          <Boton variante="peligro" onClick={ok} disabled={!motivo.trim()}>Anular pago</Boton>
        </div>
      </div>
    </Modal>
  )
}

// ---------------------------------------------------------------------------
// 3. ESTADO DE CUENTA
// ---------------------------------------------------------------------------
export function EstadoCuenta() {
  const s = useSesion()
  const cat = useCatalogo()
  const navegar = useNavigate()
  const [params, setParams] = useSearchParams()
  const { cuentas, error } = useCuentas()
  const [q, setQ] = useState('')
  const [ec, setEc] = useState(null)
  const [formato, setFormato] = useState(localStorage.getItem('formato_recibo') || 'normal')
  const [recibo, setRecibo] = useState(null) // reimpresión: se decide en el modal
  const clienteId = params.get('cliente')
  const [abiertas, setAbiertas] = useState({}) // venta → 'cargando' | documento
  const verProductos = async (id) => {
    if (abiertas[id]) return setAbiertas((a) => ({ ...a, [id]: null }))
    setAbiertas((a) => ({ ...a, [id]: 'cargando' }))
    try {
      const doc = await cargarDocumento('venta', id, cat.productoPorId)
      setAbiertas((a) => ({ ...a, [id]: doc }))
    } catch {
      setAbiertas((a) => ({ ...a, [id]: null }))
    }
  }

  useEffect(() => {
    setEc(null)
    if (clienteId) rpc('estado_cuenta', { p_cliente: clienteId, p_desde: null }).then(setEc).catch(() => setEc({ error: true }))
  }, [clienteId])

  const filas = useMemo(() => filtrar(cuentas || [], q), [cuentas, q])

  // Movimientos en orden con saldo corrido (ventas = cargo, abonos = abono; anulados no suman)
  const movimientos = useMemo(() => {
    if (!ec || ec.error) return []
    const m = [
      ...ec.ventas.map((v) => ({ fecha: v.fecha, documento: v.folio, detalle: v.estado === 'ANULADA' ? 'Venta al crédito (ANULADA)' : `Venta al crédito · ${v.items} producto(s)`, cargo: v.estado === 'ANULADA' ? 0 : Number(v.total) })),
      ...ec.abonos.map((a) => ({ fecha: a.fecha, documento: a.folio, detalle: a.estado === 'ANULADO' ? 'Pago (ANULADO)' : `Pago ${a.metodo_pago}${a.aplicado.length ? ` → ${a.aplicado.map((x) => x.venta).join(', ')}` : ''}`, abono: a.estado === 'ANULADO' ? 0 : Number(a.monto) })),
    ].sort((a, b) => new Date(a.fecha) - new Date(b.fecha))
    let saldo = 0
    // Las devoluciones parciales reducen el saldo sin ser pagos: se ajusta al final con el saldo real
    for (const x of m) { saldo += (x.cargo || 0) - (x.abono || 0); x.saldo = saldo }
    const real = Number(ec.cuenta?.saldo || 0)
    if (m.length && Math.abs(saldo - real) > 0.009) {
      m.push({ fecha: new Date().toISOString(), documento: '—', detalle: 'Ajustes por devoluciones', cargo: saldo < real ? real - saldo : 0, abono: saldo > real ? saldo - real : 0, saldo: real })
    }
    return m
  }, [ec])

  if (clienteId) {
    if (!ec) return <Tarjeta><Cargando texto="Cargando estado de cuenta…" /></Tarjeta>
    if (ec.error) return <Tarjeta><Aviso>No se pudo cargar el estado de cuenta.</Aviso></Tarjeta>
    const cu = ec.cuenta || {}
    const totalVenta = ec.ventas.filter((v) => v.estado !== 'ANULADA').reduce((a, v) => a + Number(v.total), 0)
    const totalAbonado = ec.abonos.filter((a) => a.estado !== 'ANULADO').reduce((a, x) => a + Number(x.monto), 0)
    return (
      <Tarjeta
        titulo={`Estado de Cuenta — ${ec.cliente.nombre}`}
        acciones={
          <div className="flex flex-wrap items-center gap-2">
            <SelectorFormato formato={formato} setFormato={setFormato} />
            <Boton variante="secundario" onClick={() => imprimirEstadoCuenta(ec, movimientos, s.negocio)}>🖨️ Imprimir estado</Boton>
            {s.puede('credito.abonar') && <Boton variante="exito" onClick={() => navegar(`/credito/pagos?cliente=${ec.cliente.id}`)}>💰 Registrar Pago</Boton>}
          </div>
        }
      >
        <button className="mb-4 text-sm text-blue-600 hover:underline" onClick={() => setParams({})}>← Volver a la lista</button>
        <p className="mb-4 text-sm text-gray-600">ID: {ec.cliente.codigo} · NIT {ec.cliente.nit}{ec.cliente.telefono ? ` · Tel. ${ec.cliente.telefono}` : ''}{ec.cliente.direccion ? ` · ${ec.cliente.direccion}` : ''}</p>
        <div className="mb-6 grid grid-cols-2 gap-4 md:grid-cols-5">
          <Caja titulo="Límite de Crédito" valor={cu.limite == null ? 'Sin límite' : dinero(cu.limite, s.moneda)} />
          <Caja titulo="Saldo Pendiente" valor={dinero(cu.saldo, s.moneda)} clase="text-red-600" />
          <Caja titulo="Límite Disponible" valor={cu.disponible == null ? '—' : dinero(cu.disponible, s.moneda)} clase="text-green-600" />
          <Caja titulo="Total Venta" valor={dinero(totalVenta, s.moneda)} />
          <Caja titulo="Total Abonado" valor={dinero(totalAbonado, s.moneda)} clase="text-green-600" />
        </div>

        <div className="mb-6 grid gap-4 lg:grid-cols-2">
          <div className="rounded-xl border bg-white p-4">
            <h3 className="mb-3 font-semibold text-gray-700">📈 Evolución de Saldo (últimos 6 meses)</h3>
            <GraficaSaldo movimientos={movimientos} moneda={s.moneda} />
          </div>
          <div className="rounded-xl border bg-white p-4">
            <h3 className="mb-3 font-semibold text-gray-700">📋 Resumen de Actividad</h3>
            <ResumenActividad ec={ec} moneda={s.moneda} />
          </div>
        </div>

        <Seccion titulo="Ventas al crédito">
          <div className="overflow-x-auto">
            <Tabla className="w-full" exportar="Estado de cuenta - ventas">
              <thead className="bg-gray-100"><tr>
                <th className={claseTh}>Venta</th><th className={claseTh}>Fecha</th><th className={claseTh}>Vence</th><th className={claseTh}>Total</th>
                <th className={claseTh}>Abonado</th><th className={claseTh}>Saldo</th><th className={claseTh}>Estado</th><th className={claseTh}></th>
              </tr></thead>
              <tbody>
                {[...ec.ventas].reverse().map((v) => {
                  const abierta = abiertas[v.id]
                  const est = v.estado === 'ANULADA' ? ['ANULADA', 'bg-gray-200 text-gray-600'] : Number(v.saldo_pendiente) <= 0 ? ['PAGADA', 'bg-green-100 text-green-700'] : v.vencida ? ['VENCIDA', 'bg-red-100 text-red-700'] : Number(v.abonado) > 0 ? ['PARCIAL', 'bg-yellow-100 text-yellow-800'] : ['PENDIENTE', 'bg-blue-100 text-blue-700']
                  return (
                    <Fragment key={v.id}>
                    <tr className="border-b">
                      <td className={`${claseTd} font-medium`}>
                        <button className="mr-1 text-gray-500 hover:text-blue-600" title="Ver productos" onClick={() => verProductos(v.id)}>{abierta ? '▲' : '▼'}</button>
                        {v.folio}
                      </td>
                      <td className={claseTd}>{fecha(v.fecha)}</td>
                      <td className={claseTd}>{fecha(v.fecha_vencimiento)}</td>
                      <td className={claseTd}>{dinero(v.total, s.moneda)}</td>
                      <td className={`${claseTd} text-green-600`}>{dinero(v.abonado, s.moneda)}</td>
                      <td className={`${claseTd} font-medium text-red-600`}>{dinero(v.saldo_pendiente, s.moneda)}</td>
                      <td className={claseTd}><span className={`rounded px-2 py-0.5 text-xs font-semibold ${est[1]}`}>{est[0]}</span></td>
                      <td className="px-4 py-2"><button className="rounded bg-blue-500 px-2 py-1 text-white hover:bg-blue-600" title="Recibo de la venta" onClick={async () => setRecibo(await cargarDocumento('venta', v.id, cat.productoPorId))}>🧾</button></td>
                    </tr>
                    {abierta && (
                      <tr className="border-b bg-gray-50">
                        <td colSpan={8} className="px-6 py-3">
                          {abierta === 'cargando' ? (
                            <span className="text-sm text-gray-500">Cargando productos…</span>
                          ) : (
                            <table className="w-full text-sm">
                              <thead><tr className="text-left text-xs uppercase text-gray-500"><th className="py-1">Producto</th><th>Cantidad</th><th>Precio</th><th>Subtotal</th></tr></thead>
                              <tbody>
                                {abierta.items.map((it, i) => (
                                  <tr key={i} className="border-t border-gray-200">
                                    <td className="py-1">{it.descripcion}{it.marca ? ` · ${it.marca}` : ''}{Number(it.cantidad_devuelta) > 0 && <span className="ml-1 text-xs text-amber-700">(devuelto {it.cantidad_devuelta})</span>}</td>
                                    <td>{it.cantidad}</td>
                                    <td>{dinero(it.precio_final ?? it.precio_unitario, s.moneda)}</td>
                                    <td>{dinero(it.subtotal, s.moneda)}</td>
                                  </tr>
                                ))}
                              </tbody>
                            </table>
                          )}
                        </td>
                      </tr>
                    )}
                    </Fragment>
                  )
                })}
                {!ec.ventas.length && <tr><td colSpan={8} className="py-6 text-center text-gray-500">Sin ventas al crédito.</td></tr>}
              </tbody>
            </Tabla>
          </div>
        </Seccion>

        <Seccion titulo="Historial de Pagos">
          <div className="overflow-x-auto">
            <Tabla className="w-full" exportar="Estado de cuenta - abonos">
              <thead className="bg-gray-100"><tr>
                <th className={claseTh}>Pago</th><th className={claseTh}>Fecha</th><th className={claseTh}>Monto</th><th className={claseTh}>Forma</th>
                <th className={claseTh}>Aplicado a</th><th className={claseTh}>Recibió</th><th className={claseTh}></th>
              </tr></thead>
              <tbody>
                {[...ec.abonos].reverse().map((a) => (
                  <tr key={a.id} className={`border-b ${a.estado === 'ANULADO' ? 'text-gray-400' : ''}`}>
                    <td className={`${claseTd} font-medium`}>{a.folio}{a.estado === 'ANULADO' && <span className="ml-1 rounded bg-red-100 px-1 text-xs text-red-600" title={a.motivo_anulacion}>ANULADO</span>}</td>
                    <td className={claseTd}>{fechaHora(a.fecha)}</td>
                    <td className={`${claseTd} font-medium ${a.estado === 'ANULADO' ? '' : 'text-green-600'}`}>{dinero(a.monto, s.moneda)}</td>
                    <td className={claseTd}>{a.metodo_pago}{a.referencia ? ` · ${a.referencia}` : ''}</td>
                    <td className={claseTd}>{a.aplicado.map((x) => `${x.venta} (${dinero(x.monto, s.moneda)})`).join(', ')}</td>
                    <td className={claseTd}>{a.recibido_por}</td>
                    <td className="px-4 py-2"><button className="rounded bg-blue-500 px-2 py-1 text-white hover:bg-blue-600" title="Reimprimir recibo" onClick={() => setRecibo(documentoAbono(a, ec.cliente, null, null, a.recibido_por, s.moneda))}>🧾</button></td>
                  </tr>
                ))}
                {!ec.abonos.length && <tr><td colSpan={7} className="py-6 text-center text-gray-500">Sin pagos registrados.</td></tr>}
              </tbody>
            </Tabla>
          </div>
        </Seccion>
        <ModalRecibo doc={recibo} onCerrar={() => setRecibo(null)} formato={formato} setFormato={setFormato} />
      </Tarjeta>
    )
  }

  return (
    <Tarjeta>
      <div className="mb-6">
        <h2 className="text-3xl font-bold text-gray-800">Estado de Cuenta</h2>
        <p className="text-gray-600">Detalle de créditos, abonos y saldos pendientes</p>
      </div>
      <input
        className="mb-6 w-full rounded-lg border border-gray-200 px-12 py-4 shadow-sm outline-none focus:ring-2 focus:ring-blue-500"
        value={q}
        onChange={(e) => setQ(e.target.value)}
        placeholder="Buscar cliente por nombre o ID..."
        autoFocus
      />
      <Aviso>{error}</Aviso>
      {!cuentas ? <Cargando /> : (
        <div className="grid grid-cols-1 gap-6 md:grid-cols-2 lg:grid-cols-3">
          {filas.map((c) => <TarjetaCliente key={c.cuenta_id} c={c} moneda={s.moneda} onClick={() => setParams({ cliente: c.cliente_id })} />)}
          {!filas.length && <p className="col-span-full py-8 text-center text-gray-500">No hay clientes con cuenta de crédito.</p>}
        </div>
      )}
    </Tarjeta>
  )
}


// Saldo pendiente al cierre de cada uno de los últimos 6 meses (como el sistema anterior)
function GraficaSaldo({ movimientos, moneda }) {
  const ref = useRef(null)
  const puntos = useMemo(() => {
    const hoy = new Date()
    return Array.from({ length: 6 }, (_, k) => {
      const i = 5 - k
      const ini = new Date(hoy.getFullYear(), hoy.getMonth() - i, 1)
      const fin = new Date(ini.getFullYear(), ini.getMonth() + 1, 0, 23, 59, 59)
      const hasta = movimientos.filter((m) => new Date(m.fecha) <= fin)
      const saldo = hasta.length ? hasta[hasta.length - 1].saldo : 0
      const et = ini.toLocaleDateString('es-GT', { month: 'short' }).replace('.', '')
      return { et: et.charAt(0).toUpperCase() + et.slice(1), saldo: Math.max(0, saldo) }
    })
  }, [movimientos])
  useEffect(() => {
    let grafica
    let vivo = true
    import('chart.js').then(({ Chart, LineController, LineElement, PointElement, CategoryScale, LinearScale, Tooltip, Filler }) => {
      if (!vivo || !ref.current) return
      Chart.register(LineController, LineElement, PointElement, CategoryScale, LinearScale, Tooltip, Filler)
      grafica = new Chart(ref.current, {
        type: 'line',
        data: {
          labels: puntos.map((p) => p.et),
          datasets: [{ label: 'Saldo pendiente', data: puntos.map((p) => p.saldo), borderColor: 'rgb(239, 68, 68)', backgroundColor: 'rgba(239, 68, 68, 0.1)', tension: 0.3, fill: true }],
        },
        options: {
          responsive: true,
          maintainAspectRatio: false,
          plugins: { legend: { display: false }, tooltip: { callbacks: { label: (c) => `Saldo: ${dinero(c.raw, moneda)}` } } },
          scales: { y: { beginAtZero: true, ticks: { callback: (v) => dinero(v, moneda) } } },
        },
      })
    })
    return () => {
      vivo = false
      grafica?.destroy()
    }
  }, [puntos, moneda])
  return (
    <div className="h-56">
      <canvas ref={ref} />
    </div>
  )
}

function ResumenActividad({ ec, moneda }) {
  const ventas = ec.ventas.filter((v) => v.estado !== 'ANULADA')
  const pendientes = ventas.filter((v) => Number(v.saldo_pendiente) > 0).length
  const conPlazo = ventas.filter((v) => v.fecha_vencimiento).map((v) => Math.ceil((new Date(`${String(v.fecha_vencimiento).slice(0, 10)}T12:00:00`) - new Date(v.fecha)) / 86400000)).filter((d) => d > 0)
  const promedio = conPlazo.length ? Math.round(conPlazo.reduce((a, d) => a + d, 0) / conPlazo.length) : 0
  const pagado = ec.abonos.filter((a) => a.estado !== 'ANULADO').reduce((a, x) => a + Number(x.monto), 0)
  const dato = (icono, color, titulo, valor) => (
    <div className="flex items-center gap-3 rounded-xl border border-gray-100 bg-gray-50 p-4">
      <div className={`flex h-10 w-10 items-center justify-center rounded-lg text-lg ${color}`}>{icono}</div>
      <div>
        <p className="text-xs font-bold text-gray-500">{titulo}</p>
        <p className="text-xl font-bold">{valor}</p>
      </div>
    </div>
  )
  return (
    <div className="grid grid-cols-2 gap-4">
      {dato('🕓', 'bg-orange-100', 'Ventas Pendientes', pendientes)}
      {dato('🧺', 'bg-purple-100', 'Total Transacciones', ventas.length)}
      {dato('📅', 'bg-blue-100', 'Promedio Días Crédito', `${promedio} días`)}
      {dato('💵', 'bg-green-100', 'Total Pagado', dinero(pagado, moneda))}
    </div>
  )
}
