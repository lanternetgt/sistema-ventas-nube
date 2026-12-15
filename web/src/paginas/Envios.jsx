import { Fragment, useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { useSesion } from '../lib/sesion'
import { rpc, supabase } from '../lib/supabase'
import { dinero, fecha, fechaHora, cantidad as fmtCant, numero } from '../lib/formato'
import { RANGOS, dma, finDia, hoyISO, inicioDia, sumarDias } from '../lib/fechas'
import { documentoEnvio, imprimir } from '../lib/recibos'
import { comprimirFoto, tamano } from '../lib/imagenes'
import Camara from '../componentes/Camara'
import { SelectorFormato } from './Ventas'
import { Aviso, Boton, Campo, InputFecha, Cargando, Input, Modal, Select, Tarjeta, claseTd, claseTh } from '../componentes/ui'
import Tabla from '../componentes/Tabla'

const ESTADOS = {
  PENDIENTE: { texto: 'Pendiente', icono: '🟡', clase: 'bg-yellow-100 text-yellow-800' },
  EN_CAMINO: { texto: 'En Camino', icono: '🚚', clase: 'bg-blue-100 text-blue-800' },
  ENTREGADO: { texto: 'Entregado', icono: '✅', clase: 'bg-green-100 text-green-800' },
  CANCELADO: { texto: 'Cancelado', icono: '❌', clase: 'bg-red-100 text-red-800' },
}
const hora = (f) => (f ? new Date(f).toTimeString().slice(0, 5) : '--:--')

function Estado({ e, chico }) {
  const x = ESTADOS[e] || {}
  return <span className={`rounded-full px-3 py-1 text-xs font-semibold ${x.clase}`}>{chico ? e : `${x.icono} ${x.texto}`}</span>
}

function useEnvios(desde, hasta, estado, soloMios = false) {
  const [lista, setLista] = useState(null)
  const [error, setError] = useState('')
  const cargar = useCallback(async () => {
    try {
      setLista(
        await rpc('lista_envios', {
          p_desde: desde ? inicioDia(desde).toISOString() : null,
          p_hasta: hasta ? finDia(hasta).toISOString() : null,
          p_estado: estado || null,
          p_solo_mios: soloMios,
        }),
      )
      setError('')
    } catch (e) {
      setError(e.message)
      setLista([])
    }
  }, [desde, hasta, estado, soloMios])
  useEffect(() => {
    cargar()
  }, [cargar])
  return { lista, error, cargar }
}

// ---------------------------------------------------------------------------
// Detalle (compartido): productos, datos de entrega y foto del comprobante
// ---------------------------------------------------------------------------
// Detalle del envío (igual al modal de "Envíos Asignados" del sistema anterior)
function DetalleEnvio({ envio: inicial, onCerrar, formato, setFormato, onCambio }) {
  const s = useSesion()
  const [envio, setEnvio] = useState(inicial)
  const [modo, setModo] = useState('detalle')
  const [error, setError] = useState('')
  const [trabajando, setTrabajando] = useState(false)
  useEffect(() => {
    setEnvio(inicial)
    setModo('detalle')
    setError('')
  }, [inicial])
  const foto = useFotoEntrega(envio?.foto_path)
  if (!envio) return null
  const iniciar = async () => {
    setTrabajando(true)
    setError('')
    try {
      await rpc('actualizar_envio', { p_envio: envio.id, p_estado: 'EN_CAMINO' })
      setEnvio({ ...envio, estado: 'EN_CAMINO', fecha_envio: new Date().toISOString(), repartidor: envio.repartidor || s.usuario?.nombre })
      onCambio?.()
    } catch (e) {
      setError(e.message)
    } finally {
      setTrabajando(false)
    }
  }
  const terminar = () => {
    onCambio?.()
    onCerrar()
  }
  if (modo === 'entregar')
    return (
      <Modal abierto titulo={`Envío ${envio.folio} — ${envio.cliente}`} onCerrar={() => !trabajando && onCerrar()}>
        <FormEntrega envio={envio} onVolver={() => setModo('detalle')} onListo={terminar} />
      </Modal>
    )
  if (modo === 'cancelar')
    return (
      <Modal abierto titulo={`Cancelar envío ${envio.folio}`} onCerrar={onCerrar}>
        <FormCancelar envio={envio} onVolver={() => setModo('detalle')} onListo={terminar} />
      </Modal>
    )
  const m = s.moneda
  const paraEnvio = envio.productos.filter((p) => !p.mostrador)
  const mostrador = envio.productos.filter((p) => p.mostrador)
  return (
    <Modal abierto titulo={<span>🚚 Detalle del Envío {envio.folio}</span>} onCerrar={onCerrar} ancho="max-w-4xl">
      <div className="space-y-5">
        <div className="grid grid-cols-1 gap-4 sm:grid-cols-2">
          <div className="rounded-xl bg-gray-50 p-4">
            <h3 className="mb-2 flex items-center gap-2 font-semibold text-gray-700">📋 Información</h3>
            <div className="space-y-1 text-sm">
              <div><strong>Venta:</strong> {envio.venta}</div>
              <div><strong>Cliente:</strong> {envio.cliente}</div>
              <div><strong>Teléfono:</strong> {envio.telefono || 'N/A'}</div>
              <div><strong>Email:</strong> {envio.email || 'N/A'}</div>
              <div><strong>Vehículo:</strong> {envio.vehiculo === 'AJENO' ? '🚚 Ajeno' : '🚗 Propio'} · <strong>Costo envío:</strong> {dinero(envio.costo_envio, m)}</div>
              <div><strong>Generó:</strong> {envio.creado_por}{envio.repartidor && <> · <strong>Repartidor:</strong> {envio.repartidor}</>}</div>
            </div>
          </div>
          <div className="rounded-xl bg-gray-50 p-4">
            <h3 className="mb-2 flex items-center gap-2 font-semibold text-gray-700">📊 Estado y Fechas</h3>
            <div className="space-y-1 text-sm">
              <div><strong>Estado:</strong> <span className="ml-1"><Estado e={envio.estado} /></span></div>
              <div><strong>Creación:</strong> {fechaHora(envio.created_at)}</div>
              <div><strong>Envío:</strong> {envio.fecha_envio ? fechaHora(envio.fecha_envio) : 'Pendiente'}</div>
              <div><strong>Entrega:</strong> {envio.fecha_entrega ? fechaHora(envio.fecha_entrega) : 'Pendiente'}</div>
              <div><strong>Firma Recibido:</strong> {envio.firma_recibido ? '✅ Sí' : '❌ No'}</div>
            </div>
          </div>
        </div>
        <div>
          <h3 className="mb-1 font-semibold text-gray-700">📍 Dirección de Entrega</h3>
          <div className="rounded-xl bg-gray-50 p-4 text-sm">{envio.direccion || 'No especificada'}</div>
        </div>
        {envio.observaciones && (
          <div>
            <h3 className="mb-1 font-semibold text-gray-700">📝 Observaciones</h3>
            <div className="whitespace-pre-line rounded-xl bg-gray-50 p-4 text-sm">{envio.observaciones}</div>
          </div>
        )}
        <div>
          <h3 className="mb-2 font-semibold text-gray-700">
            📦 Productos a Enviar <span className="text-xs font-normal text-gray-500">(No se muestran productos entregados en mostrador)</span>
          </h3>
          {paraEnvio.length ? (
            <TablaProductos items={paraEnvio} moneda={m} costo={envio.costo_envio} />
          ) : (
            <div className="rounded-xl bg-gray-50 py-6 text-center text-sm text-gray-500">Todos los productos se entregaron en mostrador</div>
          )}
          {mostrador.length > 0 && (
            <p className="mt-2 text-xs text-green-700">✅ Entregado en mostrador: {mostrador.map((x) => `${x.descripcion} (${fmtCant(x.cantidad)})`).join(', ')}</p>
          )}
        </div>
        {envio.estado === 'ENTREGADO' && (envio.foto_path || envio.observaciones_entrega) && (
          <div>
            <h3 className="mb-2 font-semibold text-gray-700">📸 Comprobante de Entrega</h3>
            <div className="rounded-xl bg-gray-50 p-4 text-sm">
              {envio.observaciones_entrega && <div className="mb-2">{envio.observaciones_entrega}</div>}
              {envio.foto_path && (foto ? <a href={foto} target="_blank" rel="noreferrer"><img src={foto} alt="Comprobante" className="mx-auto max-h-96 rounded-lg object-contain" /></a> : <div className="text-gray-500">Cargando foto…</div>)}
            </div>
          </div>
        )}
        {envio.estado === 'CANCELADO' && <Aviso>❌ Cancelado: {envio.motivo_cancelacion}</Aviso>}
        <div className="flex flex-col gap-2 border-t pt-4 sm:flex-row sm:items-center sm:justify-between">
          <div className="flex items-center gap-3">
            <SelectorFormato formato={formato} setFormato={setFormato} />
            <Boton variante="exito" onClick={() => imprimir(documentoEnvio(envio, m), s.negocio, formato)}>🖨️ Imprimir</Boton>
          </div>
          <div className="flex flex-col gap-2 sm:flex-row">
            {envio.estado === 'PENDIENTE' && s.puede('envios.entregar') && (
              <button disabled={trabajando} className="rounded-lg bg-gradient-to-r from-yellow-500 to-orange-500 px-4 py-3 font-medium text-white hover:shadow-lg disabled:opacity-60" onClick={iniciar}>
                🚚 {trabajando ? 'Iniciando…' : 'Iniciar Entrega'}
              </button>
            )}
            {envio.estado === 'EN_CAMINO' && s.puede('envios.entregar') && (
              <button className="rounded-lg bg-gradient-to-r from-green-500 to-emerald-600 px-4 py-3 font-medium text-white hover:shadow-lg" onClick={() => setModo('entregar')}>✅ Marcar entregado</button>
            )}
            {['PENDIENTE', 'EN_CAMINO'].includes(envio.estado) && s.puede('envios.gestionar') && (
              <button className="rounded-lg bg-gradient-to-r from-red-500 to-red-700 px-4 py-3 font-medium text-white hover:shadow-lg" onClick={() => setModo('cancelar')}>❌ Cancelar Envío</button>
            )}
          </div>
        </div>
        {error && <Aviso>{error}</Aviso>}
      </div>
    </Modal>
  )
}

function TablaProductos({ items, moneda, costo }) {
  const sub = items.reduce((a, x) => a + Number(x.subtotal), 0)
  return (
    <div className="overflow-x-auto rounded-xl border">
      <Tabla className="w-full min-w-[300px]">
        <thead className="bg-gray-100">
          <tr>
            <th className={claseTh}>Producto</th>
            <th className={claseTh}>Cantidad</th>
            <th className={claseTh}>Precio</th>
            <th className={claseTh}>Total</th>
          </tr>
        </thead>
        <tbody>
          {items.map((x, i) => (
            <tr key={i} className="border-b hover:bg-gray-50">
              <td className={claseTd}>
                <div className="font-medium">{x.descripcion}</div>
                {x.marca && <div className="text-xs text-gray-500">{x.marca}</div>}
              </td>
              <td className={claseTd}>{fmtCant(x.cantidad)}</td>
              <td className={claseTd}>{dinero(x.precio_final, moneda)}</td>
              <td className={`${claseTd} font-medium text-green-600`}>{dinero(x.subtotal, moneda)}</td>
            </tr>
          ))}
          {Number(costo) > 0 && (
            <tr className="border-b">
              <td colSpan={3} className={`${claseTd} text-right`}>Costo de envío:</td>
              <td className={claseTd}>{dinero(costo, moneda)}</td>
            </tr>
          )}
          <tr className="bg-gray-50">
            <td colSpan={3} className={`${claseTd} text-right font-bold`}>TOTAL:</td>
            <td className={`${claseTd} font-bold text-green-700`}>{dinero(sub + Number(costo || 0), moneda)}</td>
          </tr>
        </tbody>
      </Tabla>
    </div>
  )
}

function useFotoEntrega(ruta) {
  const [url, setUrl] = useState(null)
  useEffect(() => {
    setUrl(null)
    if (!ruta) return
    let vivo = true
    supabase.storage.from('entregas').createSignedUrl(ruta, 600).then(({ data }) => vivo && setUrl(data?.signedUrl || null))
    return () => {
      vivo = false
    }
  }, [ruta])
  return url
}

function VerFoto({ envio, onCerrar }) {
  const url = useFotoEntrega(envio?.foto_path)
  if (!envio) return null
  return (
    <Modal abierto titulo={`📸 Foto de entrega — ${envio.folio}`} onCerrar={onCerrar} ancho="max-w-2xl">
      {url ? <img src={url} alt="Comprobante" className="mx-auto max-h-[70vh] rounded-lg object-contain" /> : <Cargando texto="Cargando foto…" />}
      <div className="mt-2 text-sm text-gray-600">
        {envio.cliente} · entregado {fechaHora(envio.fecha_entrega)} · firma {envio.firma_recibido ? '✅' : '❌'}
        {envio.observaciones_entrega && <div>{envio.observaciones_entrega}</div>}
      </div>
    </Modal>
  )
}

function CancelarEnvio({ envio, onCerrar, onListo }) {
  if (!envio) return null
  return (
    <Modal abierto titulo={`Cancelar envío ${envio.folio}`} onCerrar={onCerrar}>
      <FormCancelar envio={envio} onVolver={onCerrar} onListo={onListo} />
    </Modal>
  )
}

function FormCancelar({ envio, onVolver, onListo }) {
  const [motivo, setMotivo] = useState('')
  const [error, setError] = useState('')
  const [trabajando, setTrabajando] = useState(false)
  useEffect(() => {
    setMotivo('')
    setError('')
  }, [envio])
  if (!envio) return null
  const ok = async () => {
    setTrabajando(true)
    try {
      await rpc('actualizar_envio', { p_envio: envio.id, p_estado: 'CANCELADO', p_motivo: motivo })
      onListo()
    } catch (e) {
      setError(e.message)
    } finally {
      setTrabajando(false)
    }
  }
  return (
      <div className="space-y-4">
        <p className="text-sm text-gray-600">Los productos de este envío quedarán disponibles para asignarlos a un nuevo envío.</p>
        <Campo etiqueta="Motivo de la cancelación *">
          <textarea className="w-full rounded-lg border border-gray-300 p-3" rows={3} value={motivo} onChange={(e) => setMotivo(e.target.value)} autoFocus />
        </Campo>
        <Aviso>{error}</Aviso>
        <div className="flex justify-end gap-2">
          <Boton variante="secundario" onClick={onVolver}>Volver</Boton>
          <Boton variante="peligro" disabled={!motivo.trim() || trabajando} onClick={ok}>Cancelar envío</Boton>
        </div>
      </div>
  )
}

// ---------------------------------------------------------------------------
// Crear Envío: "Generar y Gestionar Envíos"
// ---------------------------------------------------------------------------
export function CrearEnvio() {
  const s = useSesion()
  const [pestana, setPestana] = useState('nuevo')
  const [formato, setFormato] = useState(() => localStorage.getItem('formato_envio') || 'normal')
  const cambiarFormato = (f) => {
    localStorage.setItem('formato_envio', f)
    setFormato(f)
  }
  return (
    <Tarjeta titulo="Generar y Gestionar Envíos" icono="🚚">
      <div className="mb-6 flex gap-2 border-b">
        {[
          ['nuevo', '✨ Nuevo Envío'],
          ['historial', '📦 Historial de Envíos'],
        ].map(([k, t]) => (
          <button key={k} className={`-mb-px border-b-2 px-4 py-2 font-medium ${pestana === k ? 'border-blue-600 text-blue-600' : 'border-transparent text-gray-600 hover:text-gray-800'}`} onClick={() => setPestana(k)}>
            {t}
          </button>
        ))}
      </div>
      {pestana === 'nuevo' ? (
        <NuevoEnvio formato={formato} setFormato={cambiarFormato} />
      ) : (
        <HistorialEnvios formato={formato} setFormato={cambiarFormato} puedeCancelar={s.puede('envios.gestionar')} />
      )}
    </Tarjeta>
  )
}

// Estado de una venta según sus envíos (texto y colores del sistema anterior)
function estadoVenta(v) {
  const n = Number(v.num_items)
  const pend = Number(v.lineas_pendientes)
  const parc = Number(v.lineas_parciales)
  const comp = Number(v.lineas_completas)
  const activos = Number(v.envios_activos) + Number(v.envios_entregados)
  if (n > 0 && pend + parc === 0) return { clave: 'completo', texto: '✅ Envío completado', color: 'text-red-600', puede: false }
  if (Number(v.envios_cancelados) > 0 && activos === 0)
    return { clave: 'cancelado', texto: '❌ Envío cancelado - Disponible para reasignar', color: 'text-red-600', puede: true }
  if (comp > 0 || parc > 0) {
    const texto = parc > 0 ? `⚠️ Envío parcial (${parc} productos con cantidades parciales)` : `⚠️ Envío parcial (${comp}/${n} productos completos)`
    return { clave: 'parcial', texto, color: 'text-yellow-600', puede: true }
  }
  return { clave: 'libre', texto: '📦 Disponible para envío', color: 'text-green-600', puede: true }
}
const CLASE_VENTA = {
  completo: 'border-gray-300 bg-gray-100 cursor-not-allowed opacity-60',
  cancelado: 'border-red-300 bg-red-50 hover:border-red-400 hover:bg-red-100 cursor-pointer',
  parcial: 'border-yellow-300 bg-yellow-50 hover:border-yellow-400 hover:bg-yellow-100 cursor-pointer',
  libre: 'border-gray-200 hover:border-blue-300 hover:bg-blue-50 cursor-pointer',
}

// Estado de cada producto de la venta elegida
function estadoLinea(l) {
  const neto = Number(l.cantidad_vendida) - Number(l.cantidad_devuelta)
  const env = Number(l.cantidad_enviada)
  const most = Number(l.cantidad_mostrador)
  if (l.mostrador) return ['✅ Entregado en mostrador (0 disponibles para envío)', 'bg-green-100 text-green-800 border border-green-200']
  if (Number(l.disponible) <= 0) {
    if (most > 0 && env === 0) return ['✅ Entregado en mostrador', 'bg-green-100 text-green-800 border border-green-200']
    return [`📦 Enviado completamente (${fmtCant(env + most)}/${fmtCant(neto)})`, 'bg-blue-100 text-blue-800 border border-blue-200']
  }
  if (env + most > 0) return [`⚠️ Envío parcial (${fmtCant(env + most)}/${fmtCant(neto)}) - ${fmtCant(l.disponible)} pendientes`, 'bg-yellow-100 text-yellow-800 border border-yellow-200']
  return ['⏳ Pendiente de envío', 'bg-gray-100 text-gray-800 border border-gray-200']
}

function NuevoEnvio({ formato, setFormato }) {
  const s = useSesion()
  const m = s.moneda
  const [desde, setDesde] = useState(sumarDias(hoyISO(), -2))
  const [hasta, setHasta] = useState(hoyISO())
  const [ventas, setVentas] = useState(null)
  const [q, setQ] = useState('')
  const [venta, setVenta] = useState(null)
  const [lineas, setLineas] = useState([])
  const [datos, setDatos] = useState({ vehiculo: 'PROPIO', costo: '', direccion: '', telefono: '', observaciones: '' })
  const [error, setError] = useState('')
  const [aviso, setAviso] = useState('')
  const [ok, setOk] = useState(null)
  const [trabajando, setTrabajando] = useState(false)
  const [recarga, setRecarga] = useState(0)

  useEffect(() => {
    let vivo = true
    setVentas(null)
    rpc('ventas_para_envio', { p_desde: inicioDia(desde).toISOString(), p_hasta: finDia(hasta).toISOString(), p_sucursal: s.sucursalId })
      .then((r) => vivo && setVentas(r))
      .catch((e) => vivo && (setError(e.message), setVentas([])))
    return () => {
      vivo = false
    }
  }, [desde, hasta, s.sucursalId, recarga])

  const visibles = useMemo(() => {
    const t = (q || '').toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '').split(/\s+/).filter(Boolean)
    if (!t.length || !ventas) return ventas || []
    return ventas.filter((v) => {
      const x = `${v.folio} ${v.cliente} ${v.telefono || ''}`.toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '')
      return t.every((p) => x.includes(p))
    })
  }, [ventas, q])

  const elegir = async (v) => {
    const est = estadoVenta(v)
    if (!est.puede) return
    setError('')
    setAviso('')
    setOk(null)
    if (venta?.venta_id === v.venta_id) {
      setVenta(null)
      return setLineas([])
    }
    setVenta({ ...v, est })
    setDatos({ vehiculo: 'PROPIO', costo: '', direccion: v.direccion || '', telefono: v.telefono || '', observaciones: '' })
    try {
      const r = await rpc('venta_para_envio', { p_venta: v.venta_id })
      setLineas(r.map((x) => ({ ...x, seleccionado: false, mostrador: false, enviar: Number(x.disponible) > 0 ? String(Number(x.disponible)) : '0' })))
    } catch (e) {
      setError(e.message)
    }
  }

  const cerrarVenta = () => {
    setVenta(null)
    setLineas([])
    setError('')
    setAviso('')
  }
  const disponible = (l) => Number(l.disponible) > 0
  const yaEnviado = (l) => Number(l.cantidad_enviada) + Number(l.cantidad_mostrador) > 0
  const cambiar = (id, cambios) => setLineas((ls) => ls.map((l) => (l.venta_detalle_id === id ? { ...l, ...cambios } : l)))
  const marcarMostrador = (l) => {
    if (!l.mostrador && l.seleccionado) return setAviso('⚠️ Este producto está seleccionado para envío. Primero deselecciónelo para marcarlo como entregado en mostrador.')
    if (!l.mostrador && yaEnviado(l)) return setAviso('⚠️ Este producto ya fue enviado, no puede marcarse como entregado en mostrador')
    setAviso('')
    cambiar(l.venta_detalle_id, { mostrador: !l.mostrador, seleccionado: false, enviar: String(Number(l.disponible)) })
  }
  const seleccionables = lineas.filter((l) => disponible(l) && !l.mostrador)
  const todos = seleccionables.length > 0 && seleccionables.every((l) => l.seleccionado)
  const alternarTodos = () => setLineas((ls) => ls.map((l) => (disponible(l) && !l.mostrador ? { ...l, seleccionado: !todos } : l)))

  const elegidos = lineas.filter((l) => l.seleccionado && numero(l.enviar) > 0)
  const enMostrador = lineas.filter((l) => l.mostrador)
  const totalEnvio = elegidos.reduce((a, l) => a + numero(l.enviar) * Number(l.precio_final), 0) + (numero(datos.costo) || 0)

  const generar = async () => {
    setError('')
    for (const l of elegidos) {
      if (numero(l.enviar) > Number(l.disponible)) return setError(`De "${l.descripcion}" solo quedan ${fmtCant(l.disponible)} por enviar`)
    }
    if (!elegidos.length && !enMostrador.length) return setError('Selecciona al menos un producto para el envío')
    setTrabajando(true)
    try {
      const r = await rpc('crear_envio', {
        p: {
          venta_id: venta.venta_id,
          vehiculo: datos.vehiculo,
          costo_envio: numero(datos.costo) || 0,
          direccion_entrega: datos.direccion,
          telefono_contacto: datos.telefono,
          observaciones: datos.observaciones,
          items: [
            ...elegidos.map((l) => ({ venta_detalle_id: l.venta_detalle_id, cantidad: numero(l.enviar), mostrador: false })),
            ...enMostrador.map((l) => ({ venta_detalle_id: l.venta_detalle_id, cantidad: Number(l.disponible), mostrador: true })),
          ],
        },
      })
      const lista = await rpc('lista_envios', { p_desde: null, p_hasta: null, p_estado: null, p_solo_mios: false })
      setOk({ ...(lista.find((y) => y.id === r.id) || { folio: r.folio }), solo_mostrador: r.solo_mostrador })
      setVenta(null)
      setLineas([])
      setRecarga((x) => x + 1)
      window.scrollTo({ top: 0, behavior: 'smooth' })
    } catch (e) {
      setError(e.message)
    } finally {
      setTrabajando(false)
    }
  }

  return (
    <div>
      <div className="mb-6 rounded-lg bg-gray-50 p-4">
        <h3 className="mb-3 font-semibold text-gray-700">Filtros de Fecha para Ventas</h3>
        <div className="grid grid-cols-1 items-end gap-4 md:grid-cols-4">
          <Campo etiqueta="Fecha Inicio"><InputFecha value={desde} onChange={(e) => setDesde(e.target.value)} /></Campo>
          <Campo etiqueta="Fecha Fin"><InputFecha value={hasta} onChange={(e) => setHasta(e.target.value)} /></Campo>
          <Boton variante="gris" onClick={() => { const [a, b] = RANGOS['3dias'](); setDesde(a); setHasta(b) }}>⏱️ Últimos 3 días</Boton>
          <Input value={q} onChange={(e) => setQ(e.target.value)} placeholder="Buscar venta o cliente…" />
        </div>
      </div>

      {ok && (
        <div className="mb-4">
          <Aviso tipo="ok">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <span>
                ✅ {ok.solo_mostrador ? <>Registro <strong>{ok.folio}</strong>: productos entregados en mostrador.</> : <>Orden de envío <strong>{ok.folio}</strong> generada.</>}
              </span>
              {ok.productos && !ok.solo_mostrador && (
                <span className="flex items-center gap-3">
                  <SelectorFormato formato={formato} setFormato={setFormato} />
                  <Boton variante="exito" onClick={() => imprimir(documentoEnvio(ok, s.moneda), s.negocio, formato)}>🖨️ Imprimir nota de envío</Boton>
                </span>
              )}
            </div>
          </Aviso>
        </div>
      )}

      <h3 className="mb-4 text-lg font-semibold">1. Seleccionar Venta</h3>
      {!ventas ? (
        <Cargando />
      ) : visibles.length === 0 ? (
        <div className="py-4 text-center text-gray-500">No hay ventas disponibles para envío en el rango de fechas seleccionado</div>
      ) : (
        <div className="mb-8 grid grid-cols-1 gap-4 md:grid-cols-2 lg:grid-cols-3">
          {visibles.map((v) => {
            const est = estadoVenta(v)
            const sel = venta?.venta_id === v.venta_id
            return (
              <div
                key={v.venta_id}
                onClick={() => elegir(v)}
                title={est.puede ? 'Clic para preparar el envío' : 'Esta venta ya fue enviada por completo'}
                className={`rounded-lg border p-4 transition-all ${sel ? 'border-blue-500 bg-blue-50 ring-2 ring-blue-200' : CLASE_VENTA[est.clave]}`}
              >
                <div className="font-bold text-gray-800">{v.folio}</div>
                <div className="mt-1 text-sm text-gray-600">{v.cliente}</div>
                <div className="mt-1 text-sm text-gray-500">{fechaHora(v.fecha)}</div>
                <div className="mt-1 text-sm text-gray-500">
                  {v.num_items} productos • {dinero(v.total, m)}
                  {v.tipo_pago !== 'CONTADO' && <span className="ml-1 text-xs text-purple-600">({v.tipo_pago === 'CREDITO' ? 'Crédito' : 'Cuotas'})</span>}
                </div>
                <div className={`mt-2 text-sm font-medium ${est.color}`}>{est.texto}</div>
                {est.clave === 'parcial' && (
                  <div className="mt-1 text-xs text-yellow-700">
                    {Number(v.lineas_completas) > 0 && `${v.lineas_completas} completos • `}
                    {Number(v.lineas_parciales) > 0 && `${v.lineas_parciales} parciales • `}
                    {v.lineas_pendientes} pendientes
                  </div>
                )}
              </div>
            )
          })}
        </div>
      )}

      <Modal
        abierto={Boolean(venta)}
        titulo={venta ? <span>🚚 Preparar envío — {venta.folio} · <span className="font-normal text-gray-600">{venta.cliente}</span></span> : ''}
        onCerrar={() => !trabajando && cerrarVenta()}
        ancho="max-w-6xl"
      >
      {venta && (
        <div className="mb-8">
          <div className="mb-4 flex flex-wrap items-center justify-between gap-2">
            <h3 className="text-lg font-semibold">
              2. Seleccionar Productos para Envío - {venta.folio}
              {venta.est.clave === 'parcial' && <span className="ml-2 text-sm text-yellow-600">(Envío parcial)</span>}
              {venta.est.clave === 'cancelado' && <span className="ml-2 text-sm text-red-600">(Envío cancelado - Reasignando)</span>}
            </h3>
            <button onClick={alternarTodos} disabled={!seleccionables.length} className="rounded-lg bg-blue-500 px-4 py-2 text-sm text-white hover:bg-blue-600 disabled:bg-gray-400">
              {todos ? '❌ Deseleccionar Todos' : '✅ Seleccionar Todos'}
            </button>
          </div>
          <div className="overflow-x-auto">
            <Tabla className="w-full">
              <thead className="bg-gray-100">
                <tr>
                  {['Estado', 'Entregado en Mostrador', 'Seleccionar para Envío', 'Producto', 'Cantidad Vendida', 'Cantidad Disponible', 'Cantidad a Enviar', 'Precio', 'Total'].map((t) => (
                    <th key={t} className={claseTh}>{t}</th>
                  ))}
                </tr>
              </thead>
              <tbody>
                {lineas.map((l) => {
                  const [texto, clase] = estadoLinea(l)
                  const puede = disponible(l) && !l.mostrador
                  const cant = l.seleccionado ? numero(l.enviar) : 0
                  return (
                    <tr key={l.venta_detalle_id} className={`border-b hover:bg-gray-50 ${!puede ? 'opacity-70' : ''}`}>
                      <td className="px-4 py-3"><span className={`rounded-full px-2 py-1 text-xs font-medium ${clase}`}>{texto}</span></td>
                      <td className="px-4 py-3">
                        <input
                          type="checkbox"
                          className="h-5 w-5 accent-green-600"
                          checked={l.mostrador}
                          disabled={!disponible(l) || (yaEnviado(l) && !l.mostrador)}
                          title={yaEnviado(l) ? 'Ya fue enviado, no puede marcarse como entregado en mostrador' : l.mostrador ? 'Haz clic para desmarcar (antes de generar la orden)' : 'Marcar como entregado en mostrador'}
                          onChange={() => marcarMostrador(l)}
                        />
                      </td>
                      <td className="px-4 py-3">
                        <input type="checkbox" className="h-5 w-5 accent-blue-600" checked={l.seleccionado} disabled={!puede} onChange={() => cambiar(l.venta_detalle_id, { seleccionado: !l.seleccionado })} />
                      </td>
                      <td className="px-4 py-3">
                        <div className="font-medium">{l.descripcion}</div>
                        {l.marca && <div className="text-sm text-gray-500">{l.marca}</div>}
                      </td>
                      <td className="px-4 py-3">
                        {fmtCant(l.cantidad_vendida)}
                        {Number(l.cantidad_devuelta) > 0 && <div className="text-xs text-red-600">devuelto {fmtCant(l.cantidad_devuelta)}</div>}
                      </td>
                      <td className="px-4 py-3">
                        <span className={`font-medium ${l.mostrador || !disponible(l) ? 'text-red-600' : 'text-green-600'}`}>{l.mostrador ? 0 : fmtCant(l.disponible)}</span>
                      </td>
                      <td className="px-4 py-3">
                        <input
                          type="number"
                          min="0"
                          step="0.001"
                          max={l.disponible}
                          value={l.mostrador ? 0 : l.enviar}
                          disabled={!l.seleccionado || !puede}
                          onChange={(e) => cambiar(l.venta_detalle_id, { enviar: e.target.value })}
                          className="w-24 rounded border border-gray-300 px-2 py-1 disabled:bg-gray-100 [appearance:textfield] [&::-webkit-inner-spin-button]:appearance-none [&::-webkit-outer-spin-button]:appearance-none"
                        />
                      </td>
                      <td className="px-4 py-3">{dinero(l.precio_final, m)}</td>
                      <td className="px-4 py-3 font-medium text-green-600">{dinero(cant * Number(l.precio_final), m)}</td>
                    </tr>
                  )
                })}
              </tbody>
            </Tabla>
          </div>
          <div className="mt-4 rounded-lg bg-blue-50 p-4">
            <div className="font-medium text-blue-800">Productos seleccionados para envío: {elegidos.length} de {seleccionables.length + elegidos.filter((l) => !seleccionables.includes(l)).length}</div>
            <div className="mt-2 text-sm text-green-700">Productos marcados como "Entregado en Mostrador": {enMostrador.length}</div>
            <div className="mt-2 text-sm text-gray-700">Productos ya enviados completamente: {lineas.filter((l) => !disponible(l)).length}</div>
            {venta.est.clave === 'parcial' && <div className="mt-2 text-sm text-yellow-700">⚠️ Esta venta ya tiene un envío parcial. Solo puede enviar los productos pendientes.</div>}
            {venta.est.clave === 'cancelado' && <div className="mt-2 text-sm text-red-700">⚠️ Esta venta tenía un envío cancelado. Puede reasignar productos para un nuevo envío.</div>}
          </div>
          {aviso && <div className="mt-3"><Aviso tipo="alerta">{aviso}</Aviso></div>}
        </div>
      )}

      {venta && (
        <div className="mb-8">
          <h3 className="mb-4 text-lg font-semibold">3. Datos del Envío</h3>
          <div className="grid grid-cols-1 gap-6 md:grid-cols-2">
            <Campo etiqueta="Vehículo de Transporte">
              <Select value={datos.vehiculo} onChange={(e) => setDatos({ ...datos, vehiculo: e.target.value })}>
                <option value="PROPIO">Vehículo Propio</option>
                <option value="AJENO">Vehículo Ajeno</option>
              </Select>
            </Campo>
            <Campo etiqueta={`Costo de Envío (${m})`}>
              <Input type="number" min="0" step="0.01" value={datos.costo} onChange={(e) => setDatos({ ...datos, costo: e.target.value })} placeholder="0.00" />
            </Campo>
            <Campo etiqueta="Dirección de Entrega" className="md:col-span-2">
              <textarea className="w-full rounded-lg border border-gray-300 px-4 py-2 focus:ring-2 focus:ring-blue-500" rows={3} placeholder="Dirección para la entrega" value={datos.direccion} onChange={(e) => setDatos({ ...datos, direccion: e.target.value })} />
            </Campo>
            <Campo etiqueta="Teléfono de contacto">
              <Input value={datos.telefono} onChange={(e) => setDatos({ ...datos, telefono: e.target.value })} />
            </Campo>
            <Campo etiqueta="Observaciones" className="md:col-span-2">
              <textarea className="w-full rounded-lg border border-gray-300 px-4 py-2 focus:ring-2 focus:ring-blue-500" rows={2} placeholder="Instrucciones especiales para el repartidor" value={datos.observaciones} onChange={(e) => setDatos({ ...datos, observaciones: e.target.value })} />
            </Campo>
          </div>
        </div>
      )}

      {venta && elegidos.length > 0 && (
        <div className="mb-6 rounded-lg bg-gray-50 p-6">
          <h3 className="mb-4 text-lg font-semibold">Resumen del Envío</h3>
          <div className="grid grid-cols-1 gap-4 md:grid-cols-4">
            <div className="rounded-lg bg-white p-4">
              <div className="text-sm text-gray-500">Venta</div>
              <div className="text-xl font-bold">{venta.folio}</div>
              {venta.est.clave === 'parcial' && <div className="mt-1 text-sm text-yellow-600">(Envío parcial)</div>}
              {venta.est.clave === 'cancelado' && <div className="mt-1 text-sm text-red-600">(Reasignación)</div>}
            </div>
            <div className="rounded-lg bg-white p-4">
              <div className="text-sm text-gray-500">Productos a Enviar</div>
              <div className="text-xl font-bold">{elegidos.length}</div>
            </div>
            <div className="rounded-lg bg-white p-4">
              <div className="text-sm text-gray-500">Entregados en Mostrador</div>
              <div className="text-xl font-bold text-green-600">{enMostrador.length}</div>
            </div>
            <div className="rounded-lg bg-white p-4">
              <div className="text-sm text-gray-500">Total Envío</div>
              <div className="text-xl font-bold text-green-600">{dinero(totalEnvio, m)}</div>
            </div>
          </div>
        </div>
      )}

      <div className="sticky bottom-0 -mx-6 -mb-6 space-y-3 border-t bg-white/95 px-6 py-4 text-center backdrop-blur">
        <Aviso>{error}</Aviso>
        <button
          onClick={generar}
          disabled={(!elegidos.length && !enMostrador.length) || trabajando}
          className="rounded-lg bg-gradient-to-r from-green-500 to-emerald-600 px-8 py-3 font-medium text-white transition-all hover:from-green-600 hover:to-emerald-700 hover:shadow-lg disabled:cursor-not-allowed disabled:from-gray-400 disabled:to-gray-400 disabled:text-gray-200"
        >
          {trabajando ? '🔄 Generando...' : '🚚 Generar Orden de Envío'}
        </button>
      </div>
      </Modal>
      {!venta && <Aviso>{error}</Aviso>}

      <div className="mt-12">
        <HistorialEnvios formato={formato} setFormato={setFormato} puedeCancelar={s.puede('envios.gestionar')} recarga={recarga} titulo="Historial de Envíos Registrados" onCambio={() => setRecarga((x) => x + 1)} />
      </div>
    </div>
  )
}

function HistorialEnvios({ formato, setFormato, puedeCancelar, recarga = 0, titulo, onCambio }) {
  const s = useSesion()
  const [estado, setEstado] = useState('')
  const [rango, setRango] = useState(RANGOS['7dias']())
  const { lista, error, cargar } = useEnvios(rango[0], rango[1], estado)
  const [abierto, setAbierto] = useState(null)
  const [foto, setFoto] = useState(null)
  const [cancelar, setCancelar] = useState(null)
  useEffect(() => {
    if (recarga) cargar()
  }, [recarga, cargar])
  return (
    <div>
      <div className="mb-6 flex flex-wrap items-end justify-between gap-3">
        <h3 className="text-xl font-bold text-gray-800">{titulo || 'Historial de Envíos'}</h3>
        <div className="flex flex-wrap items-end gap-2">
          <InputFecha permitirVacio className="!w-40" value={rango[0]} onChange={(e) => setRango([e.target.value, rango[1]])} />
          <InputFecha permitirVacio className="!w-40" value={rango[1]} onChange={(e) => setRango([rango[0], e.target.value])} />
          <Select className="!w-48" value={estado} onChange={(e) => setEstado(e.target.value)}>
            <option value="">Todos los estados</option>
            <option value="PENDIENTE">Pendientes</option>
            <option value="EN_CAMINO">En Camino</option>
            <option value="ENTREGADO">Entregados</option>
            <option value="CANCELADO">Cancelados</option>
          </Select>
          <button className="rounded-lg bg-blue-500 px-4 py-2 text-white hover:bg-blue-600" onClick={cargar}>🔄 Actualizar</button>
        </div>
      </div>
      <Aviso>{error}</Aviso>
      {!lista ? (
        <div className="py-8 text-center">Cargando envíos...</div>
      ) : lista.length === 0 ? (
        <div className="py-8 text-center text-gray-500">No hay envíos registrados</div>
      ) : (
        <div className="overflow-x-auto">
          <Tabla className="w-full" exportar="Envíos">
            <thead className="bg-gray-100">
              <tr>
                {['ID Envío', 'Venta', 'Cliente', 'Estado', 'Hora Salida', 'Hora Entrega', 'Vehículo', 'Costo', 'Creación', 'Acciones'].map((t) => (
                  <th key={t} className={claseTh}>{t}</th>
                ))}
              </tr>
            </thead>
            <tbody>
              {lista.map((e) => (
                <Fragment key={e.id}>
                  <tr className="border-b hover:bg-gray-50">
                    <td className="px-4 py-3 font-medium">{e.folio}</td>
                    <td className="px-4 py-3">{e.venta}</td>
                    <td className="px-4 py-3">
                      <div className="font-medium">{e.cliente}</div>
                      {e.telefono && <div className="text-sm text-gray-500">{e.telefono}</div>}
                    </td>
                    <td className="px-4 py-3"><Estado e={e.estado} chico /></td>
                    <td className="px-4 py-3">{hora(e.fecha_envio)}</td>
                    <td className="px-4 py-3">{hora(e.fecha_entrega)}</td>
                    <td className="px-4 py-3">{e.vehiculo}</td>
                    <td className="px-4 py-3">{dinero(e.costo_envio, s.moneda)}</td>
                    <td className="px-4 py-3 text-sm">{fechaHora(e.created_at)}</td>
                    <td className="px-4 py-3">
                      <div className="flex flex-wrap gap-1">
                        <button className="rounded bg-blue-500 px-3 py-1 text-sm text-white hover:bg-blue-600" onClick={() => setAbierto(abierto === e.id ? null : e.id)}>
                          {abierto === e.id ? '▲ Contraer' : '▼ Ver'}
                        </button>
                        <button className="rounded bg-green-500 px-3 py-1 text-sm text-white hover:bg-green-600" onClick={() => imprimir(documentoEnvio(e, s.moneda), s.negocio, formato)}>🖨️ Imprimir</button>
                        {e.foto_path && <button className="rounded bg-purple-500 px-3 py-1 text-sm text-white hover:bg-purple-600" onClick={() => setFoto(e)}>📸 Foto</button>}
                        {puedeCancelar && ['PENDIENTE', 'EN_CAMINO'].includes(e.estado) && (
                          <button className="rounded bg-red-500 px-3 py-1 text-sm text-white hover:bg-red-600" onClick={() => setCancelar(e)}>🗑️ Anular</button>
                        )}
                      </div>
                    </td>
                  </tr>
                  {abierto === e.id && (
                    <tr>
                      <td colSpan={10} className="bg-gray-50 p-4">
                        <div className="rounded-lg border bg-white p-4">
                          <h4 className="mb-3 font-semibold text-gray-700">Detalle del Envío {e.folio}</h4>
                          <div className="mb-4 grid grid-cols-1 gap-4 text-sm md:grid-cols-2">
                            <div>
                              <div><strong>Cliente:</strong> {e.cliente}</div>
                              <div><strong>Teléfono:</strong> {e.telefono || 'N/A'}</div>
                              <div><strong>Dirección:</strong> {e.direccion || 'No especificada'}</div>
                              {e.observaciones && <div><strong>Observaciones:</strong> {e.observaciones}</div>}
                            </div>
                            <div>
                              <div><strong>Vehículo:</strong> {e.vehiculo === 'AJENO' ? 'Ajeno' : 'Propio'}</div>
                              <div><strong>Costo envío:</strong> {dinero(e.costo_envio, s.moneda)}</div>
                              <div><strong>Estado:</strong> <span className="ml-1"><Estado e={e.estado} chico /></span></div>
                              <div><strong>Generó:</strong> {e.creado_por}</div>
                              {e.estado === 'CANCELADO' && <div className="text-red-600"><strong>Motivo:</strong> {e.motivo_cancelacion}</div>}
                            </div>
                          </div>
                          <h5 className="mb-2 font-semibold text-gray-700">Productos:</h5>
                          <Tabla className="w-full text-sm">
                            <thead className="bg-gray-100">
                              <tr>
                                <th className="px-2 py-1 text-left">Producto</th>
                                <th className="px-2 py-1 text-left">Cantidad</th>
                                <th className="px-2 py-1 text-left">Precio</th>
                                <th className="px-2 py-1 text-left">Total</th>
                                <th className="px-2 py-1 text-left">Tipo</th>
                              </tr>
                            </thead>
                            <tbody>
                              {e.productos.map((x, i) => (
                                <tr key={i} className="border-b">
                                  <td className="px-2 py-1">
                                    <div className="font-medium">{x.descripcion}</div>
                                    {x.marca && <div className="text-xs text-gray-500">{x.marca}</div>}
                                  </td>
                                  <td className="px-2 py-1">{fmtCant(x.cantidad)}</td>
                                  <td className="px-2 py-1">{dinero(x.precio_final, s.moneda)}</td>
                                  <td className="px-2 py-1">{dinero(x.subtotal, s.moneda)}</td>
                                  <td className="px-2 py-1">
                                    {x.mostrador ? (
                                      <span className="rounded-full bg-green-100 px-2 py-1 text-xs font-medium text-green-800">✅ Entregado en Mostrador</span>
                                    ) : (
                                      <span className="rounded-full bg-blue-100 px-2 py-1 text-xs font-medium text-blue-800">📦 Para Envío</span>
                                    )}
                                  </td>
                                </tr>
                              ))}
                            </tbody>
                          </Tabla>
                          <div className="mt-2 text-right text-sm font-bold text-green-700">Total del envío: {dinero(e.total, s.moneda)}</div>
                        </div>
                      </td>
                    </tr>
                  )}
                </Fragment>
              ))}
            </tbody>
          </Tabla>
        </div>
      )}
      <div className="mt-3 flex justify-end"><SelectorFormato formato={formato} setFormato={setFormato} /></div>
      <VerFoto envio={foto} onCerrar={() => setFoto(null)} />
      <CancelarEnvio envio={cancelar} onCerrar={() => setCancelar(null)} onListo={() => { setCancelar(null); cargar(); onCambio?.() }} />
    </div>
  )
}

// Lo que sigue en cada envío (se ve en la tarjeta; se hace en el modal)
const PASO = {
  PENDIENTE: { texto: '🚚 Toca para iniciar la entrega', clase: 'bg-gradient-to-r from-yellow-500 to-orange-500 text-white' },
  EN_CAMINO: { texto: '✅ Toca para marcar entregado', clase: 'bg-gradient-to-r from-green-500 to-emerald-600 text-white' },
  ENTREGADO: { texto: '👁️ Ver comprobante', clase: 'bg-blue-50 text-blue-700' },
  CANCELADO: { texto: '👁️ Ver detalle', clase: 'bg-gray-100 text-gray-600' },
}

export function GestionEnvios() {
  const s = useSesion()
  const [atajo, setAtajo] = useState('hoy')
  const [rango, setRango] = useState(RANGOS.hoy())
  const [estado, setEstado] = useState('')
  const [soloMios, setSoloMios] = useState(false)
  const { lista, error, cargar } = useEnvios(rango[0], rango[1], estado, soloMios)
  const [ver, setVer] = useState(null)
  const [formato, setFormato] = useState(() => localStorage.getItem('formato_envio') || 'normal')
  const cambiarFormato = (f) => {
    localStorage.setItem('formato_envio', f)
    setFormato(f)
  }

  const usarAtajo = (k) => {
    setAtajo(k)
    setRango(RANGOS[k]())
  }

  return (
    <Tarjeta titulo="Envíos Asignados" icono="📦">
      <div className="mb-4 rounded-lg bg-gray-50 p-4">
        <div className="mb-2 text-sm font-medium text-gray-700">📅 Filtrar por Fecha</div>
        <div className="mb-3 flex flex-wrap gap-2">
          {[['hoy', 'Hoy'], ['3dias', 'Últimos 3 días'], ['7dias', 'Últimos 7 días'], ['mes', 'Mes actual'], ['todos', 'Todos']].map(([k, t]) => (
            <button key={k} onClick={() => usarAtajo(k)} className={`rounded-lg px-4 py-2 ${atajo === k ? 'bg-blue-600 text-white' : 'bg-gray-200 text-gray-700 hover:bg-gray-300'}`}>
              📅 {t}
            </button>
          ))}
        </div>
        <div className="grid grid-cols-1 gap-4 md:grid-cols-2">
          <Campo etiqueta="Fecha inicio"><InputFecha permitirVacio value={rango[0]} onChange={(e) => { setAtajo(''); setRango([e.target.value, rango[1]]) }} /></Campo>
          <Campo etiqueta="Fecha fin"><InputFecha permitirVacio value={rango[1]} onChange={(e) => { setAtajo(''); setRango([rango[0], e.target.value]) }} /></Campo>
        </div>
        {(rango[0] || rango[1]) && (
          <div className="mt-3 flex flex-wrap items-center justify-between gap-2">
            <div className="rounded-lg border bg-white px-3 py-2 text-sm text-gray-600">
              <span className="font-medium">Filtro aplicado:</span> {dma(rango[0]) || 'Desde inicio'} - {dma(rango[1]) || 'Hasta hoy'}
            </div>
            <button className="flex items-center gap-1 rounded-lg bg-red-100 px-4 py-2 text-red-700 hover:bg-red-200" onClick={() => usarAtajo('todos')}>✕ Limpiar Fechas</button>
          </div>
        )}
        <div className="mt-3 flex flex-wrap items-center gap-3 border-t pt-3">
          <span className="text-sm text-gray-700">Filtrar por Estado:</span>
          <Select className="!w-52" value={estado} onChange={(e) => setEstado(e.target.value)}>
            <option value="">📋 Todos los estados</option>
            <option value="PENDIENTE">🟡 Solo Pendientes</option>
            <option value="EN_CAMINO">🔵 Solo En Camino</option>
            <option value="ENTREGADO">✅ Solo Entregados</option>
            <option value="CANCELADO">❌ Solo Cancelados</option>
          </Select>
          <label className="flex items-center gap-2 text-sm">
            <input type="checkbox" checked={soloMios} onChange={(e) => setSoloMios(e.target.checked)} /> Solo mis envíos
          </label>
          <Boton onClick={cargar}>🔄 Actualizar</Boton>
          <span className="rounded-lg border bg-white px-3 py-2 text-sm text-gray-600">{lista?.length ?? 0} envío(s)</span>
        </div>
      </div>

      <Aviso>{error}</Aviso>
      {!lista ? (
        <Cargando />
      ) : lista.length === 0 ? (
        <div className="rounded-xl bg-gray-50 py-12 text-center text-gray-500">
          <div className="mb-4 text-5xl">📭</div>
          <div className="mb-2 text-lg font-medium">No hay envíos con los filtros aplicados</div>
          <div className="mb-4 text-sm text-gray-600">
            {estado ? `Estado: "${ESTADOS[estado]?.texto}" • ` : ''}
            {rango[0] || rango[1] ? `Fecha: ${dma(rango[0]) || 'Inicio'} a ${dma(rango[1]) || 'Fin'}` : ''}
          </div>
          <button onClick={cargar} className="rounded-lg bg-blue-500 px-4 py-2 text-white hover:bg-blue-600">Reintentar</button>
        </div>
      ) : (
        <div className="grid grid-cols-1 gap-4 md:grid-cols-2 lg:grid-cols-3">
          {lista.map((e) => (
            <div
              role="button"
              tabIndex={0}
              key={e.id}
              onClick={() => setVer(e)}
              onKeyDown={(k) => (k.key === 'Enter' || k.key === ' ') && setVer(e)}
              className={`rounded-xl border bg-white p-4 cursor-pointer text-left shadow-sm transition-all hover:-translate-y-0.5 hover:border-blue-300 hover:shadow-md ${e.estado === 'EN_CAMINO' ? 'border-l-4 border-l-blue-500' : e.estado === 'PENDIENTE' ? 'border-l-4 border-l-yellow-400' : ''}`}
            >
              <div className="flex items-start justify-between">
                <div>
                  <div className="text-lg font-bold">{e.folio}</div>
                  <div className="text-sm text-gray-500">Venta: {e.venta}</div>
                </div>
                <Estado e={e.estado} />
              </div>
              <div className="mt-3 text-lg font-medium">{e.cliente}</div>
              <div className="text-sm text-gray-600">
                📞 {e.telefono ? <a className="text-blue-600" href={`tel:${e.telefono}`} onClick={(x) => x.stopPropagation()}>{e.telefono}</a> : 'Sin teléfono'}
              </div>
              <div className="my-3 truncate rounded bg-gray-50 px-3 py-2 text-sm text-gray-700" title={e.direccion}>📍 {e.direccion || 'Sin dirección'}</div>
              <div className="space-y-1 text-sm">
                <div className="flex justify-between"><span className="text-gray-600">Vehículo:</span><span>{e.vehiculo === 'AJENO' ? '🚛 Ajeno' : '🚗 Propio'}</span></div>
                <div className="flex justify-between"><span className="text-gray-600">Costo envío:</span><span className="text-green-600">{dinero(e.costo_envio, s.moneda)}</span></div>
                <div className="flex justify-between"><span className="text-gray-600">Creación:</span><span>{fecha(e.created_at)}</span></div>
                {e.fecha_envio && <div className="flex justify-between"><span className="text-gray-600">Salida:</span><span>{hora(e.fecha_envio)}</span></div>}
                {e.fecha_entrega && <div className="flex justify-between"><span className="text-gray-600">Entrega:</span><span>{hora(e.fecha_entrega)}</span></div>}
              </div>
              <div className={`mt-4 rounded-lg py-2 text-center text-sm font-medium ${PASO[e.estado].clase}`}>{PASO[e.estado].texto}</div>
            </div>
          ))}
        </div>
      )}
      <DetalleEnvio envio={ver} onCerrar={() => setVer(null)} formato={formato} setFormato={cambiarFormato} onCambio={cargar} />
    </Tarjeta>
  )
}

function FormEntrega({ envio, onVolver, onListo }) {
  const s = useSesion()
  const [foto, setFoto] = useState(null) // { blob, url, kb, ancho, alto, original }
  const [camara, setCamara] = useState(false)
  const [procesando, setProcesando] = useState(false)
  const [firma, setFirma] = useState(false)
  const [obs, setObs] = useState('')
  const [error, setError] = useState('')
  const [aviso, setAviso] = useState('')
  const [paso, setPaso] = useState('') // texto del progreso al guardar
  const respaldoCamara = useRef(null)
  useEffect(() => {
    setFoto(null)
    setFirma(false)
    setObs('')
    setError('')
  }, [envio])
  useEffect(() => () => foto?.url && URL.revokeObjectURL(foto.url), [foto])
  if (!envio) return null

  const preparar = async (fuente, original) => {
    setError('')
    setProcesando(true)
    try {
      const r = await comprimirFoto(fuente)
      setFoto({ ...r, url: URL.createObjectURL(r.blob), original })
      setCamara(false)
    } catch (e) {
      setError(e.message)
    } finally {
      setProcesando(false)
    }
  }
  const elegirArchivo = (f) => {
    if (!f) return
    if (!f.type.startsWith('image/')) return setError('El archivo debe ser una imagen')
    if (f.size > 25 * 1024 * 1024) return setError('La foto es demasiado grande (máximo 25 MB antes de comprimir)')
    preparar(f, f.size)
  }
  const abrirCamara = () => {
    setError('')
    setAviso('')
    if (navigator.mediaDevices?.getUserMedia) setCamara(true)
    else respaldoCamara.current?.click()
  }

  const guardar = async () => {
    if (!foto) return setError('La foto del comprobante es obligatoria')
    if (!firma) return setError('Confirma que el cliente recibió los productos y firmó la conformidad')
    setError('')
    const ruta = `${s.negocio.id}/${new Date().toISOString().slice(0, 7)}/${envio.folio}-${Date.now()}.jpg`
    let subida = false
    try {
      setPaso(`Subiendo foto (${foto.kb} KB)…`)
      const { error: e1 } = await supabase.storage.from('entregas').upload(ruta, foto.blob, { contentType: 'image/jpeg', cacheControl: '31536000', upsert: false })
      if (e1) throw new Error(mensajeStorage(e1.message))
      subida = true
      setPaso('Guardando entrega…')
      await rpc('actualizar_envio', { p_envio: envio.id, p_estado: 'ENTREGADO', p_foto_path: ruta, p_firma: firma, p_observaciones: obs })
      onListo()
    } catch (e) {
      // si la entrega no se guardó, no dejamos la foto ocupando espacio
      if (subida) await supabase.storage.from('entregas').remove([ruta]).catch(() => {})
      setError(e.message)
    } finally {
      setPaso('')
    }
  }
  const trabajando = Boolean(paso) || procesando

  return (
    <div className="space-y-4">
      <h3 className="flex items-center gap-2 text-xl font-bold text-gray-800"><span className="text-green-500">✅</span> Confirmar Entrega</h3>
      <p className="text-sm text-gray-600">Sube evidencia fotográfica de la entrega · {envio.cliente}</p>
      <div className="rounded-xl border border-blue-200 bg-blue-50 p-4">
        <div className="mb-2 text-sm font-medium text-blue-800">📸 Instrucciones:</div>
        <ul className="list-disc space-y-1 pl-5 text-sm text-blue-700">
          <li>Toma una foto clara de los productos entregados</li>
          <li>Asegúrate que se vea el lugar de entrega</li>
          <li>La foto será el comprobante de entrega</li>
          <li>Se reduce automáticamente (≈200 KB) antes de subirla</li>
        </ul>
      </div>

      <div>
        <div className="mb-2 text-sm font-medium text-gray-700">Foto de evidencia *</div>
        {camara ? (
          <Camara
            onCaptura={(v) => preparar(v, null)}
            onCerrar={() => setCamara(false)}
            onError={(m) => {
              setCamara(false)
              setAviso(`${m} Se abrirá la cámara o galería del teléfono.`)
              respaldoCamara.current?.click()
            }}
          />
        ) : (
          <div className="flex flex-col gap-2 sm:flex-row">
            <button type="button" disabled={trabajando} onClick={abrirCamara} className="flex flex-1 items-center justify-center gap-2 rounded-lg bg-blue-500 px-4 py-3 font-medium text-white hover:bg-blue-600 disabled:opacity-60">
              📸 {foto ? 'Tomar otra' : 'Tomar Foto'}
            </button>
            <label className={`flex flex-1 cursor-pointer items-center justify-center gap-2 rounded-lg bg-gray-600 px-4 py-3 font-medium text-white hover:bg-gray-700 ${trabajando ? 'pointer-events-none opacity-60' : ''}`}>
              📁 Subir Foto
              <input type="file" accept="image/*" className="hidden" onChange={(e) => { elegirArchivo(e.target.files?.[0]); e.target.value = '' }} />
            </label>
          </div>
        )}
        {/* respaldo: en celulares sin acceso a la cámara desde la página abre la app de cámara */}
        <input ref={respaldoCamara} type="file" accept="image/*" capture="environment" className="hidden" onChange={(e) => { elegirArchivo(e.target.files?.[0]); e.target.value = '' }} />
        {aviso && <p className="mt-2 text-xs text-amber-700">{aviso}</p>}
      </div>

      {procesando && <div className="rounded-lg bg-blue-50 p-3 text-sm text-blue-700">⏳ Reduciendo la foto…</div>}
      {foto && !camara && (
        <div>
          <div className="mb-1 text-sm font-medium text-gray-700">Vista previa</div>
          <div className="relative">
            <img src={foto.url} alt="Vista previa" className="max-h-56 w-full rounded-xl border-2 border-gray-300 bg-gray-50 object-contain p-1" />
            <button onClick={() => setFoto(null)} disabled={trabajando} className="absolute right-3 top-3 rounded-full bg-red-500 px-2 py-1 text-white hover:bg-red-600" title="Eliminar foto">✕</button>
          </div>
          <p className="mt-1 text-xs text-green-700">
            ✔ Lista para subir: {foto.kb} KB · {foto.ancho}×{foto.alto} px{foto.original ? ` (original ${tamano(foto.original)})` : ''}
          </p>
        </div>
      )}

      <Campo etiqueta="Observaciones (opcional)">
        <textarea className="w-full rounded-lg border border-gray-300 px-4 py-2 text-sm" rows={2} placeholder="Ej: Cliente recibió personalmente, se dejó en recepción, etc." value={obs} onChange={(e) => setObs(e.target.value)} />
      </Campo>
      <label className="flex cursor-pointer items-center rounded-lg bg-gray-50 p-3 hover:bg-gray-100">
        <input type="checkbox" className="mr-3 h-5 w-5 accent-green-600" checked={firma} onChange={(e) => setFirma(e.target.checked)} />
        <span className="text-sm text-gray-700">✅ Confirmo que el cliente recibió los productos y firmó la conformidad</span>
      </label>
      <Aviso>{error}</Aviso>
      <div className="flex flex-col gap-2 border-t pt-4 sm:flex-row">
        <button onClick={onVolver} disabled={trabajando} className="flex-1 rounded-lg bg-gray-500 px-4 py-3 font-medium text-white hover:bg-gray-600 disabled:opacity-50">Volver</button>
        <button
          onClick={guardar}
          disabled={!foto || !firma || trabajando || camara}
          className="flex-1 rounded-lg bg-gradient-to-r from-green-500 to-emerald-600 px-4 py-3 font-medium text-white hover:from-green-600 hover:to-emerald-700 disabled:cursor-not-allowed disabled:from-gray-400 disabled:to-gray-400"
        >
          {paso || '✅ Confirmar Entrega'}
        </button>
      </div>
    </div>
  )
}

function mensajeStorage(m = '') {
  if (/bucket not found/i.test(m)) return 'No existe el espacio de fotos "entregas" en Supabase. Ejecuta ACTUALIZAR_0014.sql (o ACTUALIZAR_0009_0011.sql si no lo has hecho).'
  if (/row-level security|unauthorized|403/i.test(m)) return 'Tu usuario no tiene permiso para subir fotos de entrega (permiso "Entregar envíos").'
  if (/exceeded|too large|payload/i.test(m)) return 'La foto sigue siendo muy grande. Intenta tomarla de nuevo.'
  if (/mime/i.test(m)) return 'Formato de imagen no permitido. Usa JPG.'
  return `No se pudo subir la foto: ${m}`
}
