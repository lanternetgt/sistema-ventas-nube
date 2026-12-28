import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { useSesion } from '../lib/sesion'
import { useCatalogo } from '../lib/catalogo'
import { rpc, supabase } from '../lib/supabase'
import { cantidad as fmtCant, dinero, fechaHora, numero, redondear } from '../lib/formato'
import { imprimir } from '../lib/recibos'
import { cargarDocumento } from '../lib/documentos'
import BuscadorProducto from '../componentes/BuscadorProducto'
import ModalRecibo from '../componentes/ModalRecibo'
import ClienteVenta, { clienteDesdeRegistro, clienteVacio, datosClienteParaVenta } from '../componentes/BuscadorCliente'
import { useAutorizacion } from '../componentes/Autorizacion'
import { borrarBorrador, guardarBorrador, leerBorrador, ponerGuardia } from '../lib/salida'
import { Aviso, Boton, Campo, InputFecha, Input, Modal, Panel, Seccion, Select, Tarjeta, claseTd, claseTh } from '../componentes/ui'
import Tabla from '../componentes/Tabla'
import { agregarPendiente } from '../lib/pendientes'
import { avisar } from '../componentes/Avisos'

const METODOS = ['EFECTIVO', 'TARJETA', 'TRANSFERENCIA', 'DEPÓSITO', 'CHEQUE']
const hoyISO = () => new Date().toLocaleDateString('en-CA')

/**
 * Registro de Ventas / Cotizaciones con la misma distribución del sistema anterior:
 * "Agregar Producto al Carrito" | "Carrito de Compra", "Información del Cliente",
 * botón "Completar Orden" e "Historial de Ventas (por Orden)".
 * modo: 'venta' | 'cotizacion'
 */
export default function Ventas({ modo = 'venta' }) {
  const esCot = modo === 'cotizacion'
  const s = useSesion()
  const cat = useCatalogo()
  const autorizacion = useAutorizacion()
  const refBuscador = useRef(null)
  const refCantidad = useRef(null)

  // Venta en proceso que se dejó guardada en este navegador (se retoma sola)
  const usuarioId = s.usuario?.id
  const [borrador] = useState(() => leerBorrador(modo, usuarioId))
  const [recuperado, setRecuperado] = useState(!!borrador)
  const [salida, setSalida] = useState(null) // { continuar } mientras se pregunta

  const [carrito, setCarrito] = useState(() => borrador?.carrito || [])
  const [temp, setTemp] = useState({ producto: null, cantidad: '', precio: '' })
  const [cliente, setCliente] = useState(() => borrador?.cliente || clienteVacio())
  const [tipoPago, setTipoPago] = useState(() => borrador?.tipoPago || 'CONTADO')
  const [planId, setPlanId] = useState(() => borrador?.planId || '')
  const [metodo, setMetodo] = useState(() => borrador?.metodo || 'EFECTIVO')
  const [notas, setNotas] = useState(() => borrador?.notas || '')
  const [validez, setValidez] = useState(() => borrador?.validez ?? 15)
  const [editandoId, setEditandoId] = useState(() => borrador?.editandoId || null)

  // Cuando se envían ventas hechas sin conexión: actualizar historial y existencias
  useEffect(() => {
    const listo = () => {
      setRecarga((x) => x + 1)
      cat.refrescarTodo()
    }
    window.addEventListener('ventas-sincronizadas', listo)
    return () => window.removeEventListener('ventas-sincronizadas', listo)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  // Guardado automático: mientras haya productos en el carrito, se conserva en este navegador
  const descartado = useRef(false)
  useEffect(() => {
    if (descartado.current) return
    if (carrito.length) guardarBorrador(modo, usuarioId, { carrito, cliente, tipoPago, planId, metodo, notas, validez, editandoId })
    else borrarBorrador(modo, usuarioId)
  }, [modo, usuarioId, carrito, cliente, tipoPago, planId, metodo, notas, validez, editandoId])

  // Al cambiar de pestaña con productos en el carrito, preguntar qué hacer
  const hayCarrito = carrito.length > 0
  useEffect(() => {
    if (!hayCarrito) return
    const quitarGuardia = ponerGuardia((continuar) => setSalida({ continuar }))
    const alCerrar = (e) => {
      e.preventDefault()
      e.returnValue = ''
    }
    window.addEventListener('beforeunload', alCerrar)
    return () => {
      quitarGuardia()
      window.removeEventListener('beforeunload', alCerrar)
    }
  }, [hayCarrito])
  const [planes, setPlanes] = useState([])
  const [error, setError] = useState('')
  const [guardando, setGuardando] = useState(false)
  const [resultado, setResultado] = useState(null)
  const [formato, setFormato] = useState(localStorage.getItem('formato_recibo') || 'normal')
  const [recarga, setRecarga] = useState(0)

  useEffect(() => localStorage.setItem('formato_recibo', formato), [formato])
  useEffect(() => {
    supabase.from('planes_cuotas').select('id, cuotas, recargo_pct, descripcion').eq('activo', true).order('cuotas').then(({ data }) => setPlanes(data || []))
  }, [])

  const plan = planes.find((p) => p.id === planId)
  const recargoPct = tipoPago === 'CUOTAS' && plan ? Number(plan.recargo_pct) : 0
  const permiteNegativo = s.negocio?.permite_stock_negativo

  // ---------- Agregar producto ----------
  const stockTemp = temp.producto ? cat.stock[temp.producto.id] ?? 0 : 0
  const enCarritoTemp = temp.producto ? carrito.filter((c) => c.producto_id === temp.producto.id).reduce((a, c) => a + numero(c.cantidad), 0) : 0
  const avisoCantidad =
    !esCot && temp.producto && numero(temp.cantidad) > 0 && !permiteNegativo && numero(temp.cantidad) + enCarritoTemp > stockTemp
      ? `Stock insuficiente (disponible: ${fmtCant(stockTemp - enCarritoTemp)})`
      : ''

  const elegirProducto = (p) => {
    setTemp({ producto: p, cantidad: '', precio: String(p.precio_venta) })
    setTimeout(() => refCantidad.current?.focus(), 0)
  }

  const meterAlCarrito = (p, cant, precio) => {
    setCarrito((c) => {
      const i = c.findIndex((x) => x.producto_id === p.id && numero(x.precio) === numero(precio))
      if (i >= 0) {
        const n = [...c]
        n[i] = { ...n[i], cantidad: String(redondear(numero(n[i].cantidad) + numero(cant), 3)) }
        return n
      }
      return [...c, { producto_id: p.id, nombre: p.nombre, marca: p.marca, codigo: p.codigo, cantidad: String(cant), precio: String(precio) }]
    })
    setError('')
  }

  const agregar = () => {
    if (!temp.producto || numero(temp.cantidad) <= 0 || avisoCantidad) return
    meterAlCarrito(temp.producto, numero(temp.cantidad), numero(temp.precio))
    setTemp({ producto: null, cantidad: '', precio: '' })
    setTimeout(() => refBuscador.current?.focus(), 0)
  }

  // ---------- Carrito ----------
  const lineas = useMemo(
    () =>
      carrito.map((it) => {
        const prod = cat.productoPorId.get(it.producto_id)
        const cant = numero(it.cantidad)
        const precio = numero(it.precio)
        const final = redondear(precio * (1 + recargoPct / 100))
        return {
          ...it,
          cant,
          precioNum: precio,
          final,
          subtotal: redondear(cant * final),
          base: redondear(cant * precio),
          cambiado: prod && precio !== prod.precio_venta,
          bajoMinimo: precio === 0 || (prod?.precio_minimo != null && precio < prod.precio_minimo),
        }
      }),
    [carrito, cat.productoPorId, recargoPct],
  )
  const subtotal = redondear(lineas.reduce((a, l) => a + l.base, 0))
  const total = redondear(lineas.reduce((a, l) => a + l.subtotal, 0))
  const cambiarItem = (i, k, v) => setCarrito((c) => c.map((x, j) => (j === i ? { ...x, [k]: v } : x)))
  const quitar = (i) => setCarrito((c) => c.filter((_, j) => j !== i))

  const limpiar = () => {
    setRecuperado(false)
    setCarrito([])
    setCliente(clienteVacio())
    setTipoPago('CONTADO')
    setPlanId('')
    setMetodo('EFECTIVO')
    setNotas('')
    setValidez(15)
    setEditandoId(null)
    setError('')
  }

  // ---------- Guardar ----------
  const completar = async () => {
    setError('')
    if (!lineas.length) return setError('El carrito está vacío.')
    if (lineas.some((l) => l.cant <= 0)) return setError('Hay productos con cantidad cero.')
    if (tipoPago === 'CUOTAS' && !plan) return setError('Selecciona el número de cuotas.')
    // Como el sistema anterior: al crédito solo con un cliente que ya tiene cuenta de crédito abierta
    if (tipoPago === 'CREDITO' && (!cliente.id || cliente.esCF)) return setError('Para vender al crédito elige de la lista un cliente que tenga cuenta de crédito (se abre en Cuentas Crédito).')
    if (!esCot && !permiteNegativo) {
      const falta = lineas.find((l) => {
        const enCarrito = lineas.filter((x) => x.producto_id === l.producto_id).reduce((a, x) => a + x.cant, 0)
        return enCarrito > (cat.stock[l.producto_id] ?? 0)
      })
      if (falta) return setError(`No hay suficiente stock de "${falta.nombre}" (hay ${fmtCant(cat.stock[falta.producto_id] ?? 0)}).`)
    }

    const p = {
      sucursal_id: s.sucursalId,
      tipo_pago: tipoPago,
      plan_cuotas_id: tipoPago === 'CUOTAS' ? planId : null,
      metodo_pago: tipoPago === 'CREDITO' ? null : metodo,
      notas: notas || null,
      items: lineas.map((l) => ({ producto_id: l.producto_id, cantidad: l.cant, precio: l.precioNum })),
    }
    Object.assign(p, datosClienteParaVenta(cliente))
    if (esCot) {
      p.id = editandoId
      p.validez_dias = Number(validez) || 15
    } else {
      // Identificador único de esta venta: si se envía dos veces, el servidor no la duplica
      p.id_local = crypto.randomUUID ? crypto.randomUUID() : `${Date.now().toString(16)}-${Math.random().toString(16).slice(2)}`.padEnd(36, '0')
    }

    // Sin internet: guardar la venta en este equipo para enviarla al volver la conexión
    if (!esCot && navigator.onLine === false) return guardarSinConexion(p)

    // Crédito: confirmar con el límite, saldo y disponible del cliente (como el sistema anterior)
    if (!esCot && tipoPago === 'CREDITO' && !(await confirmarCredito())) return

    setGuardando(true)
    try {
      const r = esCot
        ? await rpc('guardar_cotizacion', { p })
        : await autorizacion.ejecutar('venta_precio', (pase) => rpc('registrar_venta', { p: { ...p, autorizacion_id: pase } }))
      setResultado(await cargarDocumento(modo, r.id, cat.productoPorId))
      limpiar()
      cat.refrescarTodo()
      setRecarga((x) => x + 1)
      avisar(`${esCot ? 'Cotización' : 'Venta'} ${r.folio} guardada`)
    } catch (e) {
      if (!esCot && e.sinConexion) guardarSinConexion(p)
      else if (!e.cancelado) setError(e.message)
    } finally {
      setGuardando(false)
    }
  }

  const [credito, setCredito] = useState(null) // { cuenta, nuevo, cargando, error }
  const respuestaCredito = useRef(null)
  const confirmarCredito = async () => {
    setCredito({ cargando: true })
    const info = { cuenta: null }
    const { data, error: err } = await supabase.from('cuentas_credito').select('limite, saldo, dias_credito, estado').eq('cliente_id', cliente.id).maybeSingle()
    if (err) info.error = 'No se pudo consultar la cuenta de crédito; se validará al guardar.'
    info.cuenta = data || null
    setCredito(info)
    return new Promise((res) => { respuestaCredito.current = res })
  }
  const cerrarCredito = (ok) => {
    setCredito(null)
    respuestaCredito.current?.(ok)
    respuestaCredito.current = null
  }

  const guardarSinConexion = (p) => {
    if (tipoPago !== 'CONTADO') {
      return setError('Sin conexión a internet solo se pueden registrar ventas al contado. Las ventas a crédito o en cuotas necesitan conexión.')
    }
    if (lineas.some((l) => l.cambiado)) {
      return setError('Sin conexión a internet no se pueden cambiar precios (requiere autorización). Usa los precios de lista o espera a tener conexión.')
    }
    const ahora = new Date().toISOString()
    agregarPendiente(s.usuario?.id, {
      p: { ...p, hecha_sin_conexion: ahora },
      total,
      resumen: lineas.map((l) => ({ nombre: l.nombre, cantidad: l.cant })),
    })
    // Recibo provisional (el folio se asigna cuando la venta llega al servidor)
    setResultado({
      tipo: 'venta',
      id: null,
      folio: 'PENDIENTE',
      fecha: ahora,
      estado: 'COMPLETADA',
      cliente: cliente.nombre.trim() ? { nombre: cliente.nombre.trim(), nit: cliente.nit || 'CF', telefono: cliente.telefono, direccion: cliente.direccion } : null,
      tipo_pago: 'CONTADO',
      cuotas: null,
      recargo: 0,
      total,
      vendedor: s.usuario?.nombre,
      notas: 'Venta registrada sin conexión. El folio se asigna al enviarla.',
      items: lineas.map((l) => {
        const prod = cat.productoPorId.get(l.producto_id)
        return {
          producto_id: l.producto_id,
          descripcion: l.nombre,
          marca: prod?.marca || null,
          codigo: prod?.codigo || null,
          precio_lista: prod?.precio_venta ?? l.precioNum,
          cantidad: l.cant,
          cantidad_devuelta: 0,
          precio_unitario: l.precioNum,
          precio_final: l.final,
          subtotal: l.subtotal,
        }
      }),
    })
    limpiar()
    avisar('Venta guardada sin conexión. Se enviará sola cuando vuelva el internet.', 'aviso', 7)
  }

  const editarCotizacion = async (id) => {
    try {
      const d = await cargarDocumento('cotizacion', id, cat.productoPorId)
      const c = cat.clientes.find((x) => x.id === d.cliente_id)
      setEditandoId(id)
      setCliente(c && !c.es_consumidor_final ? clienteDesdeRegistro(c) : clienteVacio())
      setTipoPago(d.tipo_pago)
      setPlanId(d.plan_cuotas_id || '')
      setNotas(d.notas || '')
      setValidez(d.validez_dias)
      setCarrito(d.items.map((it) => ({ producto_id: it.producto_id, nombre: it.descripcion, marca: cat.productoPorId.get(it.producto_id)?.marca, cantidad: String(it.cantidad), precio: String(it.precio_unitario) })))
      window.scrollTo({ top: 0, behavior: 'smooth' })
    } catch (e) {
      setError(e.message)
    }
  }

  // Atajos de teclado: F2 producto · F3 cliente · F4 completar · F8 limpiar
  const atajos = useRef({})
  atajos.current = { completar, limpiar, hayCarrito: carrito.length > 0, guardando }
  useEffect(() => {
    const tecla = (e) => {
      if (!['F2', 'F3', 'F4', 'F8'].includes(e.key)) return
      if (document.querySelector('.fixed.inset-0.z-50')) return // hay una ventana abierta (recibo, confirmación…)
      e.preventDefault()
      const a = atajos.current
      const enfocar = (sel) => {
        const el = document.querySelector(sel)
        if (el) {
          el.scrollIntoView({ block: 'center', behavior: 'smooth' })
          el.focus()
        }
      }
      if (e.key === 'F2') enfocar('input[placeholder^="Escriba el nombre o ID del producto"]')
      if (e.key === 'F3') enfocar('input[placeholder^="Escriba el nombre, NIT o teléfono del cliente"]')
      if (e.key === 'F4' && a.hayCarrito && !a.guardando) a.completar()
      if (e.key === 'F8' && a.hayCarrito && window.confirm('¿Vaciar el carrito?')) a.limpiar()
    }
    window.addEventListener('keydown', tecla)
    return () => window.removeEventListener('keydown', tecla)
  }, [])

  const tipos = [
    { v: 'CONTADO', t: 'Contado', d: 'Pago inmediato al completar la venta', on: 'border-green-500 bg-green-50', radio: 'accent-green-600' },
    ...(s.modulo('credito') && (esCot || s.puede('credito.vender'))
      ? [{ v: 'CREDITO', t: 'Crédito', d: 'Sujeto a límite de crédito disponible', on: 'border-purple-500 bg-purple-50', radio: 'accent-purple-600' }]
      : []),
    ...(s.modulo('cuotas') && planes.length ? [{ v: 'CUOTAS', t: 'Cuotas', d: 'Pago con tarjeta en cuotas (con recargo)', on: 'border-blue-500 bg-blue-50', radio: 'accent-blue-600' }] : []),
  ]

  const textoBoton = guardando
    ? '⏳ Procesando...'
    : esCot
      ? `📄 ${editandoId ? 'Actualizar' : 'Guardar'} Cotización (${dinero(total, s.moneda)})`
      : tipoPago === 'CREDITO'
        ? `💳 Completar Venta a Crédito (${dinero(total, s.moneda)})`
        : tipoPago === 'CUOTAS'
          ? `💳 Completar Venta en ${plan?.cuotas || ''} Cuotas (${dinero(total, s.moneda)})`
          : `✓ Completar Orden de Contado (${dinero(total, s.moneda)})`

  return (
    <Tarjeta titulo={esCot ? 'Registro de Cotizaciones' : 'Registro de Ventas'} icono={esCot ? '📄' : '🛒'}>
      {recuperado && carrito.length > 0 && (
        <div className="mb-6 flex flex-wrap items-center justify-between gap-3 rounded-lg border border-amber-200 bg-amber-50 px-4 py-3 text-sm text-amber-800">
          <span>
            🛒 Se retomó {esCot ? 'la cotización' : 'la venta'} en proceso que dejaste guardada
            {borrador?.guardado ? ` el ${fechaHora(borrador.guardado)}` : ''} ({carrito.length} producto{carrito.length === 1 ? '' : 's'}).
          </span>
          <span className="flex gap-2">
            <Boton variante="secundario" onClick={() => setRecuperado(false)}>Continuar</Boton>
            <Boton variante="peligro" onClick={limpiar}>Descartar</Boton>
          </span>
        </div>
      )}
      <div className="grid grid-cols-1 gap-8 md:grid-cols-2">
        <Panel titulo="Agregar Producto al Carrito">
          <div className="space-y-4">
            <Campo etiqueta="Nombre Producto">
              {temp.producto ? (
                <div className="flex items-center justify-between rounded-lg border-2 border-blue-300 bg-white px-4 py-2">
                  <div className="min-w-0">
                    <div className="truncate font-medium">{temp.producto.nombre}</div>
                    <div className="text-xs text-gray-500">
                      {temp.producto.codigo}
                      {temp.producto.marca ? ` · ${temp.producto.marca}` : ''} · Stock: {fmtCant(stockTemp)}
                    </div>
                  </div>
                  <button type="button" className="ml-2 text-red-500 hover:text-red-700" onClick={() => setTemp({ producto: null, cantidad: '', precio: '' })}>
                    ✕
                  </button>
                </div>
              ) : (
                <BuscadorProducto ref={refBuscador} onElegir={elegirProducto} onEscaneo={(p) => meterAlCarrito(p, 1, p.precio_venta)} autoFocus />
              )}
            </Campo>
            <Campo etiqueta="Cantidad" ayuda="Puede ingresar cantidades decimales (ej: 0.5, 1.25, 2.75)">
              <Input
                ref={refCantidad}
                inputMode="decimal"
                value={temp.cantidad}
                onChange={(e) => setTemp({ ...temp, cantidad: e.target.value.replace(',', '.') })}
                onKeyDown={(e) => e.key === 'Enter' && agregar()}
                placeholder="Ej: 1, 0.5, 2.75"
                className={avisoCantidad ? '!border-red-400' : ''}
              />
            </Campo>
            {avisoCantidad && <p className="-mt-2 text-sm text-red-600">{avisoCantidad}</p>}
            <Campo etiqueta={`Precio Venta (${s.moneda})`}>
              <Input
                inputMode="decimal"
                value={temp.precio}
                onChange={(e) => setTemp({ ...temp, precio: e.target.value.replace(',', '.') })}
                onKeyDown={(e) => e.key === 'Enter' && agregar()}
                placeholder="Ej: 25.50"
              />
            </Campo>
            {temp.producto && numero(temp.precio) !== temp.producto.precio_venta && temp.precio !== '' && !esCot && !s.puede('ventas.modificar_precio') && (
              <p className="-mt-2 text-sm text-amber-600">Precio diferente al de lista ({dinero(temp.producto.precio_venta, s.moneda)}): pedirá autorización.</p>
            )}
            <button
              type="button"
              onClick={agregar}
              disabled={!temp.producto || numero(temp.cantidad) <= 0 || Boolean(avisoCantidad)}
              className={`w-full rounded-lg py-2 font-medium transition-all ${
                !temp.producto || numero(temp.cantidad) <= 0 || avisoCantidad
                  ? 'cursor-not-allowed bg-gray-400 text-gray-200'
                  : 'bg-gradient-to-r from-blue-500 to-indigo-600 text-white hover:from-blue-600 hover:to-indigo-700 hover:shadow-lg'
              }`}
            >
              ➕ Agregar al Carrito
            </button>
          </div>
        </Panel>

        <Panel titulo={esCot ? 'Productos de la Cotización' : 'Carrito de Compra'}>
          {!lineas.length ? (
            <p className="py-8 text-center text-gray-500">El carrito está vacío</p>
          ) : (
            <>
              <div className="mb-4 overflow-x-auto">
                <Tabla className="w-full">
                  <thead className="bg-white">
                    <tr>
                      <th className={claseTh}>Producto</th>
                      <th className={claseTh}>Cantidad</th>
                      <th className={claseTh}>Precio</th>
                      <th className={claseTh}>Subtotal</th>
                      <th className={claseTh}>Acción</th>
                    </tr>
                  </thead>
                  <tbody>
                    {lineas.map((l, i) => (
                      <tr key={i} className="border-b align-top">
                        <td className={claseTd}>
                          {l.nombre}
                          {!esCot && l.bajoMinimo && <div className="text-xs text-red-600">Bajo el mínimo: requiere autorización</div>}
                        </td>
                        <td className={claseTd}>
                          <input className="w-20 rounded border border-gray-300 px-2 py-1" inputMode="decimal" value={l.cantidad} onChange={(e) => cambiarItem(i, 'cantidad', e.target.value.replace(',', '.'))} />
                        </td>
                        <td className={claseTd}>
                          <input className={`w-20 rounded border px-2 py-1 ${l.cambiado ? 'border-amber-400 bg-amber-50' : 'border-gray-300'}`} inputMode="decimal" value={l.precio} onChange={(e) => cambiarItem(i, 'precio', e.target.value.replace(',', '.'))} />
                          {recargoPct > 0 && <div className="text-xs text-gray-500">c/recargo {dinero(l.final, s.moneda)}</div>}
                        </td>
                        <td className={`${claseTd} font-medium text-green-600`}>{dinero(l.subtotal, s.moneda)}</td>
                        <td className="px-4 py-2">
                          <button type="button" className="text-red-500 hover:text-red-700" onClick={() => quitar(i)} title="Quitar">
                            🗑️
                          </button>
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </Tabla>
              </div>
              <div className="rounded-lg border-t bg-white p-4 text-right">
                {recargoPct > 0 && (
                  <div className="mb-1 text-sm text-gray-600">
                    Subtotal {dinero(subtotal, s.moneda)} + recargo {plan.cuotas} cuotas ({recargoPct}%) {dinero(total - subtotal, s.moneda)} · {plan.cuotas} cuotas de {dinero(total / plan.cuotas, s.moneda)}
                  </div>
                )}
                <span className="text-lg font-bold">Total: {dinero(total, s.moneda)}</span>
              </div>
            </>
          )}
        </Panel>
      </div>

      <Seccion titulo="Información del Cliente" className="px-0 md:px-6">
        <ClienteVenta valor={cliente} onCambio={setCliente}>
          <div>
            <span className="mb-2 block text-sm font-medium text-gray-700">{esCot ? 'Forma de pago cotizada' : 'Tipo de Venta'} *</span>
            <div className="flex flex-col gap-4 sm:flex-row">
              {tipos.map((t) => (
                <label key={t.v} className={`flex-1 cursor-pointer rounded-lg border-2 p-4 transition-all ${tipoPago === t.v ? t.on : 'border-gray-300 hover:border-gray-400'}`}>
                  <div className="flex items-center">
                    <input
                      type="radio"
                      className={`mr-3 h-5 w-5 ${t.radio}`}
                      checked={tipoPago === t.v}
                      onChange={() => {
                        setTipoPago(t.v)
                        setMetodo(t.v === 'CUOTAS' ? 'TARJETA' : metodo === 'TARJETA' ? 'EFECTIVO' : metodo)
                      }}
                    />
                    <div>
                      <div className="font-medium text-gray-800">{t.t}</div>
                      <div className="text-sm text-gray-600">{t.d}</div>
                    </div>
                  </div>
                </label>
              ))}
            </div>
          </div>
          {(tipoPago === 'CUOTAS' || (!esCot && tipoPago !== 'CREDITO') || esCot) && (
            <div className="grid grid-cols-1 gap-4 md:grid-cols-2">
              {tipoPago === 'CUOTAS' && (
                <Campo etiqueta="Número de cuotas *">
                  <Select value={planId} onChange={(e) => setPlanId(e.target.value)}>
                    <option value="">Selecciona…</option>
                    {planes.map((p) => (
                      <option key={p.id} value={p.id}>
                        {p.cuotas} cuotas (+{Number(p.recargo_pct)}%){p.descripcion ? ` · ${p.descripcion}` : ''}
                      </option>
                    ))}
                  </Select>
                </Campo>
              )}
              {!esCot && tipoPago !== 'CREDITO' && (
                <Campo etiqueta="Forma de pago">
                  <Select value={metodo} onChange={(e) => setMetodo(e.target.value)}>
                    {METODOS.map((m) => (
                      <option key={m}>{m}</option>
                    ))}
                  </Select>
                </Campo>
              )}
              {esCot && (
                <Campo etiqueta="Validez (días)">
                  <Input type="number" min="1" value={validez} onChange={(e) => setValidez(e.target.value)} />
                </Campo>
              )}
            </div>
          )}
        </ClienteVenta>
        <Campo etiqueta="Notas" className="mt-4">
          <Input value={notas} onChange={(e) => setNotas(e.target.value)} placeholder="Opcional" />
        </Campo>
        <div className="mt-4 text-sm text-gray-600">
          <strong>Instrucciones:</strong>
          <br />1. Escriba el nombre del cliente y seleccione de la lista para usar uno existente
          <br />2. Si el cliente no existe, se creará automáticamente con los datos proporcionados
          <br />3. Si no se ingresa NIT, se registrará como "CF"; sin nombre, como {cat.consumidorFinal?.nombre || 'Consumidor final'}
          {!esCot && <><br />4. Para venta a crédito, el cliente debe estar registrado y tener su cuenta de crédito abierta; si excede su límite, un encargado debe autorizar</>}
        </div>
      </Seccion>

      {error && <div className="mt-6"><Aviso>{error}</Aviso></div>}
      <div className="mt-6 flex flex-wrap justify-center gap-3">
        <button
          type="button"
          onClick={completar}
          disabled={!lineas.length || guardando}
          className={`rounded-lg px-8 py-3 font-medium transition-all ${
            !lineas.length || guardando
              ? 'cursor-not-allowed bg-gray-400 text-gray-200'
              : esCot
                ? 'bg-gradient-to-r from-teal-500 to-cyan-600 text-white hover:from-teal-600 hover:to-cyan-700 hover:shadow-lg'
                : tipoPago === 'CREDITO' || tipoPago === 'CUOTAS'
                  ? 'bg-gradient-to-r from-purple-500 to-indigo-600 text-white hover:from-purple-600 hover:to-indigo-700 hover:shadow-lg'
                  : 'bg-gradient-to-r from-green-500 to-emerald-600 text-white hover:from-green-600 hover:to-emerald-700 hover:shadow-lg'
          }`}
        >
          {textoBoton}
        </button>
        {(lineas.length > 0 || editandoId) && (
          <Boton variante="secundario" onClick={limpiar}>
            {editandoId ? 'Cancelar edición' : 'Limpiar'}
          </Boton>
        )}
      </div>
      <p className="mt-2 hidden text-center text-xs text-gray-400 md:block">
        Atajos: <kbd className="rounded border bg-gray-50 px-1">F2</kbd> producto · <kbd className="rounded border bg-gray-50 px-1">F3</kbd> cliente ·{' '}
        <kbd className="rounded border bg-gray-50 px-1">F4</kbd> completar · <kbd className="rounded border bg-gray-50 px-1">F8</kbd> vaciar carrito
      </p>

      {esCot || s.puede('ventas.ver') ? (
        <Historial esCot={esCot} recarga={recarga} formato={formato} setFormato={setFormato} onEditar={editarCotizacion} autorizacion={autorizacion} onCambio={() => cat.refrescarTodo()} />
      ) : (
        <p className="mt-8 text-center text-sm text-gray-400" data-sin-historial>El historial de ventas requiere el permiso "Ver ventas".</p>
      )}

      <ModalRecibo
        doc={resultado}
        onCerrar={() => setResultado(null)}
        formato={formato}
        setFormato={setFormato}
        textoCerrar={esCot ? 'Cerrar' : 'Nueva venta'}
        aviso={resultado && (esCot
          ? `✅ Cotización ${resultado.folio} guardada por ${dinero(resultado.total, s.moneda)}`
          : `✅ Venta ${resultado.folio} registrada${resultado.tipo_pago === 'CREDITO' ? ' al crédito' : ''} por ${dinero(resultado.total, s.moneda)}`)}
      />
      {autorizacion.modal}
      {credito && (
        <ModalCredito info={credito} total={total} cliente={cliente.nombre.trim()} moneda={s.moneda} onListo={cerrarCredito} />
      )}

      <Modal abierto={!!salida} titulo={esCot ? '📄 Tienes una cotización en proceso' : '🛒 Tienes una venta en proceso'} onCerrar={() => setSalida(null)}>
        <p className="text-gray-700">
          El carrito tiene <b>{carrito.length} producto{carrito.length === 1 ? '' : 's'}</b> por <b>{dinero(total, s.moneda)}</b>
          {cliente?.nombre ? <> para <b>{cliente.nombre}</b></> : null}. ¿Qué deseas hacer?
        </p>
        <div className="mt-5 flex flex-col gap-2">
          <Boton onClick={() => setSalida(null)}>↩️ Quedarme y continuar {esCot ? 'la cotización' : 'la venta'}</Boton>
          <Boton
            variante="exito"
            onClick={() => {
              const { continuar } = salida
              setSalida(null)
              continuar()
            }}
          >
            💾 Guardar y salir (la retomas al volver)
          </Boton>
          <Boton
            variante="peligro"
            onClick={() => {
              const { continuar } = salida
              descartado.current = true
              borrarBorrador(modo, usuarioId)
              setSalida(null)
              continuar()
            }}
          >
            🗑️ Descartar y salir (se pierden los datos)
          </Boton>
        </div>
        <p className="mt-4 text-xs text-gray-500">Lo guardado queda solo en este navegador y con tu usuario.</p>
      </Modal>
    </Tarjeta>
  )
}

export function SelectorFormato({ formato, setFormato }) {
  return (
    <label className="inline-flex cursor-pointer items-center gap-2 text-sm">
      <input type="checkbox" className="h-4 w-4" checked={formato === 'termica80'} onChange={(e) => setFormato(e.target.checked ? 'termica80' : 'normal')} />
      {formato === 'normal' ? '🖨️ Impresión Normal' : '🧾 Térmica 80mm'}
    </label>
  )
}

// "Historial de Ventas (por Orden)" con filtros, como el sistema anterior.
// Consulta al servidor solo el rango de fechas elegido (poco tráfico).
const POR_PAGINA = 100

function Historial({ esCot, recarga, formato, setFormato, onEditar, autorizacion, onCambio }) {
  const s = useSesion()
  const cat = useCatalogo()
  const [detalle, setDetalle] = useState(null)
  const [f, setF] = useState({ inicio: hoyISO(), fin: hoyISO(), texto: '', tipo: '', estado: '' })
  const [filas, setFilas] = useState([])
  const [total, setTotal] = useState(0) // cuántas hay en el servidor con estos filtros
  const [cargando, setCargando] = useState(false)
  const [accion, setAccion] = useState(null)
  const [motivo, setMotivo] = useState('')
  const [tipoConv, setTipoConv] = useState('CONTADO')
  const [error, setError] = useState('')
  const [trabajando, setTrabajando] = useState(false)

  // La búsqueda por cliente o folio se hace en el servidor (con una pequeña espera mientras se escribe)
  const [texto, setTexto] = useState('')
  useEffect(() => {
    const t = setTimeout(() => setTexto(f.texto.trim()), 350)
    return () => clearTimeout(t)
  }, [f.texto])

  // Consulta de una página del historial (bloques de POR_PAGINA, del más reciente al más antiguo)
  const consulta = useCallback(
    async (desde, hasta) => {
      const fin = new Date(`${f.fin}T00:00:00`)
      fin.setDate(fin.getDate() + 1)
      let q = supabase
        .from(esCot ? 'cotizaciones' : 'ventas')
        // Las líneas se cuentan con su id: «detalle(count)» lee la fila entera, y los costos de venta_detalle solo los ve quien tiene permiso
        .select(`id, folio, fecha, total, estado, tipo_pago, notas, clientes(nombre, nit), ${esCot ? 'cotizacion_detalle(id), ventas(id, folio, estado)' : 'venta_detalle(id), devoluciones(monto)'}`, { count: 'exact' })
        .gte('fecha', new Date(`${f.inicio}T00:00:00`).toISOString())
        .lt('fecha', fin.toISOString())
        .order('fecha', { ascending: false })
        .order('folio', { ascending: false })
        .range(desde, hasta)
      if (!esCot) q = q.eq('sucursal_id', s.sucursalId)
      if (f.tipo) q = q.eq('tipo_pago', f.tipo)
      if (f.estado) q = q.eq('estado', f.estado)
      if (texto) {
        // clientes cuyo nombre o NIT coinciden + folio que coincide
        const patron = `%${texto.replace(/[%_,()]/g, ' ')}%`
        const { data: cli } = await supabase.from('clientes').select('id').or(`nombre.ilike.${patron},nit.ilike.${patron},codigo.ilike.${patron}`).limit(200)
        const ids = (cli || []).map((c) => c.id)
        q = q.or(ids.length ? `folio.ilike.${patron},cliente_id.in.(${ids.join(',')})` : `folio.ilike.${patron}`)
      }
      return q
    },
    [esCot, f.inicio, f.fin, f.tipo, f.estado, texto, s.sucursalId],
  )

  const cargar = useCallback(async () => {
    if (!s.sucursalId) return
    setCargando(true)
    const { data, count, error: e } = await consulta(0, POR_PAGINA - 1)
    setFilas(e ? [] : data || [])
    setTotal(e ? 0 : count ?? (data || []).length)
    if (e) setError(e.message)
    setCargando(false)
  }, [consulta, s.sucursalId])

  useEffect(() => {
    cargar()
  }, [cargar, recarga])

  // Trae el siguiente bloque (o todo lo que falta, para exportar a Excel)
  const cargarMas = async (todo = false) => {
    setCargando(true)
    let lista = filas
    do {
      const { data, error: e } = await consulta(lista.length, lista.length + (todo ? 999 : POR_PAGINA - 1))
      if (e) {
        setError(e.message)
        break
      }
      lista = [...lista, ...(data || [])]
      if (!data?.length) break
    } while (todo && lista.length < total)
    setFilas(lista)
    setCargando(false)
  }

  const visibles = filas

  const [recibo, setRecibo] = useState(null)
  const reimprimir = async (id) => {
    try {
      setRecibo(await cargarDocumento(esCot ? 'cotizacion' : 'venta', id, cat.productoPorId))
    } catch (e) {
      setError(e.message)
    }
  }

  const ejecutar = async () => {
    setError('')
    setTrabajando(true)
    try {
      if (accion.tipo === 'anular' && !esCot) {
        await autorizacion.ejecutar('anular_venta', (pase) => rpc('anular_venta', { p_venta: accion.fila.id, p_motivo: motivo, p_autorizacion: pase }))
      } else if (accion.tipo === 'anular') {
        await rpc('anular_cotizacion', { p_cotizacion: accion.fila.id, p_motivo: motivo })
      } else {
        const r = await rpc('convertir_cotizacion', { p_cotizacion: accion.fila.id, p_tipo_pago: tipoConv })
        setRecibo(await cargarDocumento('venta', r.id, cat.productoPorId))
        avisar(`Cotización ${accion.fila.folio} convertida en la venta ${r.folio}. Queda en el historial como "Convertida".`, 'ok', 7)
      }
      setAccion(null)
      setMotivo('')
      cargar()
      onCambio()
    } catch (e) {
      if (!e.cancelado) setError(e.message)
    } finally {
      setTrabajando(false)
    }
  }

  const c = (k) => (e) => setF({ ...f, [k]: e.target.value })
  const etiquetaTipo = { CONTADO: '💰 Contado', CREDITO: '💳 Crédito', CUOTAS: '💳 Cuotas' }

  return (
    <Seccion titulo={esCot ? 'Historial de Cotizaciones' : 'Historial de Ventas (por Orden)'} acciones={<SelectorFormato formato={formato} setFormato={setFormato} />}>
      <div className="mb-4 rounded-lg bg-gray-50 p-4">
        <h4 className="mb-3 font-semibold text-gray-700">Filtros</h4>
        <div className="grid grid-cols-1 items-end gap-4 md:grid-cols-5">
          <Campo etiqueta="Fecha Inicio"><InputFecha value={f.inicio} onChange={c('inicio')} /></Campo>
          <Campo etiqueta="Fecha Fin"><InputFecha value={f.fin} onChange={c('fin')} /></Campo>
          <Campo etiqueta={esCot ? 'Cliente/Cotización' : 'Cliente/Venta'}><Input value={f.texto} onChange={c('texto')} placeholder="Buscar cliente o ID" /></Campo>
          {esCot ? (
            <Campo etiqueta="Estado">
              <Select value={f.estado} onChange={c('estado')}>
                <option value="">Todos</option>
                <option value="PENDIENTE">Pendientes</option>
                <option value="CONVERTIDA">Convertidas</option>
                <option value="ANULADA">Anuladas</option>
              </Select>
            </Campo>
          ) : (
            <Campo etiqueta="Tipo Venta">
              <Select value={f.tipo} onChange={c('tipo')}>
                <option value="">Todos los tipos</option>
                <option value="CONTADO">Contado</option>
                <option value="CREDITO">Crédito</option>
                <option value="CUOTAS">Cuotas</option>
              </Select>
            </Campo>
          )}
          <button
            type="button"
            className="rounded-lg bg-gray-500 px-4 py-2 text-white hover:bg-gray-600"
            onClick={() => setF({ inicio: hoyISO(), fin: hoyISO(), texto: '', tipo: '', estado: '' })}
          >
            🗑️ Limpiar Filtros
          </button>
        </div>
        <p className="mt-3 text-sm text-gray-600">
          {cargando ? 'Cargando…' : `Mostrando ${visibles.length}${total > visibles.length ? ` de ${total}` : ''} ${esCot ? 'cotizaciones' : 'órdenes'}`}
        </p>
      </div>
      {error && !accion && <div className="mb-3"><Aviso>{error}</Aviso></div>}
      <div className="overflow-x-auto">
        <Tabla className="w-full" exportar={esCot ? 'Cotizaciones' : 'Ventas'} prepararExportacion={() => total > filas.length && cargarMas(true)}>
          <thead className="bg-gray-100">
            <tr>
              <th className={claseTh}>{esCot ? 'No.' : 'ID Venta'}</th>
              <th className={claseTh}>Cliente</th>
              <th className={claseTh}>Fecha</th>
              <th className={claseTh}>Tipo</th>
              <th className={claseTh}># Items</th>
              <th className={claseTh}>Total</th>
              <th className={claseTh}>Acciones</th>
            </tr>
          </thead>
          <tbody>
            {visibles.map((x) => {
              const items = (x.venta_detalle || x.cotizacion_detalle || []).length
              const anulada = x.estado === 'ANULADA'
              return (
                <tr
                  key={x.id}
                  onClick={() => setDetalle(x.id)}
                  title="Ver el detalle de lo vendido"
                  className={`cursor-pointer border-b hover:bg-blue-50 ${anulada ? 'text-gray-400' : ''} ${x.estado === 'CONVERTIDA' ? 'bg-green-50/60' : ''}`}
                >
                  <td className={`${claseTd} font-medium`}>
                    {x.folio}
                    {anulada && <span className="ml-1 rounded bg-red-100 px-1 text-xs text-red-600">ANULADA</span>}
                    {x.estado === 'CONVERTIDA' && (
                      <span className="ml-1 whitespace-nowrap rounded bg-green-100 px-1 text-xs text-green-700" title="Esta cotización ya se convirtió en venta">
                        ✔ CONVERTIDA{x.ventas?.folio ? ` → ${x.ventas.folio}` : ''}
                        {x.ventas?.estado === 'ANULADA' && ' (venta anulada)'}
                      </span>
                    )}
                    {esCot && x.estado === 'PENDIENTE' && <span className="ml-1 rounded bg-yellow-100 px-1 text-xs text-yellow-800">PENDIENTE</span>}
                    {!esCot && origenCotizacion(x.notas) && (
                      <span className="ml-1 whitespace-nowrap rounded bg-teal-100 px-1 text-xs text-teal-700" title="Venta generada desde una cotización">
                        📄 {origenCotizacion(x.notas)}
                      </span>
                    )}
                  </td>
                  <td className={claseTd}>{x.clientes?.nombre}</td>
                  <td className={claseTd}>{fechaHora(x.fecha)}</td>
                  <td className={claseTd}>{etiquetaTipo[x.tipo_pago]}</td>
                  <td className={claseTd}>{items}</td>
                  <td className={`${claseTd} font-medium ${anulada ? '' : 'text-green-600'}`}>
                    {(() => {
                      // Lo devuelto ya no cuenta: total neto, con el original tachado debajo
                      const devuelto = (x.devoluciones || []).reduce((a, d) => a + Number(d.monto), 0)
                      if (!devuelto) return dinero(x.total, s.moneda)
                      return (
                        <span title={`Venta original ${dinero(x.total, s.moneda)} − devuelto ${dinero(devuelto, s.moneda)}`} data-total-neto>
                          {dinero(redondear(Number(x.total) - devuelto), s.moneda)}
                          <span className="block text-xs font-normal text-gray-400 line-through">{dinero(x.total, s.moneda)}</span>
                        </span>
                      )
                    })()}
                  </td>
                  <td className="whitespace-nowrap px-4 py-2 text-sm" onClick={(e) => e.stopPropagation()}>
                    <button className="mr-2 rounded bg-gray-100 px-2 py-1 text-gray-700 hover:bg-gray-200" onClick={() => setDetalle(x.id)} title="Ver detalle">
                      ▼ Ver
                    </button>
                    <button className="mr-2 rounded bg-blue-500 px-2 py-1 text-white hover:bg-blue-600" onClick={() => reimprimir(x.id)} title="Generar recibo">
                      🧾
                    </button>
                    {esCot && x.estado === 'PENDIENTE' && s.puede('cotizaciones.crear') && (
                      <button className="mr-2 rounded bg-yellow-500 px-2 py-1 text-white hover:bg-yellow-600" onClick={() => onEditar(x.id)} title="Editar">
                        ✏️
                      </button>
                    )}
                    {esCot && x.estado === 'PENDIENTE' && s.puede('cotizaciones.convertir') && (
                      <button className="mr-2 rounded bg-green-500 px-2 py-1 text-white hover:bg-green-600" onClick={() => { setTipoConv(x.tipo_pago); setAccion({ tipo: 'convertir', fila: x }) }} title="Convertir en venta">
                        🛒
                      </button>
                    )}
                    {!anulada && x.estado !== 'CONVERTIDA' && (!esCot || s.puede('cotizaciones.anular')) && (
                      <button className="rounded bg-red-500 px-2 py-1 text-white hover:bg-red-600" onClick={() => setAccion({ tipo: 'anular', fila: x })} title={esCot ? 'Anular cotización' : 'Anular toda la venta'}>
                        🗑️
                      </button>
                    )}
                  </td>
                </tr>
              )
            })}
            {!visibles.length && !cargando && (
              <tr>
                <td colSpan={7} className="py-6 text-center text-gray-500">No hay registros en este rango de fechas</td>
              </tr>
            )}
          </tbody>
        </Tabla>
      </div>
      {!cargando && total > filas.length && (
        <div className="mt-4 text-center">
          <Boton variante="secundario" onClick={() => cargarMas()}>
            Cargar más ({total - filas.length} restantes)
          </Boton>
        </div>
      )}

      <ModalRecibo doc={recibo} onCerrar={() => setRecibo(null)} formato={formato} setFormato={setFormato} />
      <DetalleDocumento
        id={detalle}
        esCot={esCot}
        onCerrar={() => setDetalle(null)}
        autorizacion={autorizacion}
        onReimprimir={(id) => { setDetalle(null); reimprimir(id) }}
        onEditar={(id) => { setDetalle(null); onEditar(id) }}
        onAccion={(tipo, fila) => { setDetalle(null); if (tipo === 'convertir') setTipoConv(fila.tipo_pago); setAccion({ tipo, fila }) }}
        onCambio={() => { cargar(); onCambio?.() }}
      />
      <Modal abierto={Boolean(accion)} titulo={accion?.tipo === 'convertir' ? `Convertir ${accion?.fila.folio} en venta` : `Anular ${accion?.fila.folio}`} onCerrar={() => { setAccion(null); setError('') }} ancho="max-w-sm">
        {accion && (
          <div className="space-y-4">
            {accion.tipo === 'anular' ? (
              <>
                {!esCot && <p className="text-sm text-gray-600">Los productos regresarán al inventario y, si fue al crédito, se descontará del saldo del cliente. La venta queda registrada como ANULADA.</p>}
                <Campo etiqueta="Motivo"><Input value={motivo} onChange={(e) => setMotivo(e.target.value)} autoFocus /></Campo>
              </>
            ) : (
              <>
                <p className="text-sm text-gray-600">Se registrará la venta con los precios cotizados y se descontará el stock.</p>
                <Campo etiqueta="Forma de pago">
                  <Select value={tipoConv} onChange={(e) => setTipoConv(e.target.value)}>
                    <option value="CONTADO">Contado</option>
                    {s.modulo('credito') && <option value="CREDITO">Crédito</option>}
                    {s.modulo('cuotas') && <option value="CUOTAS">Cuotas (plan de la cotización)</option>}
                  </Select>
                </Campo>
              </>
            )}
            <Aviso>{error}</Aviso>
            <div className="flex justify-end gap-2">
              <Boton variante="secundario" onClick={() => { setAccion(null); setError('') }}>Cancelar</Boton>
              <Boton variante={accion.tipo === 'anular' ? 'peligro' : 'exito'} onClick={ejecutar} disabled={trabajando || (accion.tipo === 'anular' && !motivo.trim())}>
                {accion.tipo === 'anular' ? 'Anular' : 'Convertir e imprimir'}
              </Boton>
            </div>
          </div>
        )}
      </Modal>
    </Seccion>
  )
}

// ---------------------------------------------------------------------------
// Detalle de una venta o cotización (al tocar la fila del historial)
// Equivale a "Detalle de la Orden" del sistema anterior; el 🗑️ por producto
// ahora es una devolución: regresa el producto al stock y queda registrada.
// ---------------------------------------------------------------------------
// "Cotización C0003 — ..." en las notas de la venta → "C0003"
function origenCotizacion(notas) {
  const m = /^Cotización (\S+)/.exec(notas || '')
  return m ? m[1] : null
}

const TIPO_PAGO = {
  CONTADO: ['💰 VENTA DE CONTADO', 'bg-green-100 text-green-800 border border-green-200'],
  CREDITO: ['💳 VENTA A CRÉDITO', 'bg-purple-100 text-purple-800 border border-purple-200'],
  CUOTAS: ['💳 VENTA EN CUOTAS', 'bg-blue-100 text-blue-800 border border-blue-200'],
}

function DetalleDocumento({ id, esCot, onCerrar, autorizacion, onReimprimir, onEditar, onAccion, onCambio }) {
  const s = useSesion()
  const cat = useCatalogo()
  const m = s.moneda
  const [doc, setDoc] = useState(null)
  const [devoluciones, setDevoluciones] = useState([])
  const [error, setError] = useState('')
  const [devolver, setDevolver] = useState(null) // { item, cantidad, motivo }
  const [trabajando, setTrabajando] = useState(false)
  const [recarga, setRecarga] = useState(0)

  useEffect(() => {
    setDoc(null)
    setError('')
    setDevolver(null)
    setDevoluciones([])
    if (!id) return
    let vivo = true
    cargarDocumento(esCot ? 'cotizacion' : 'venta', id, cat.productoPorId)
      .then((d) => vivo && setDoc(d))
      .catch((e) => vivo && setError(e.message))
    if (!esCot)
      supabase
        .from('devoluciones')
        .select('folio, monto, motivo, detalle, created_at')
        .eq('venta_id', id)
        .order('created_at')
        .then(({ data }) => vivo && setDevoluciones(data || []))
    return () => {
      vivo = false
    }
  }, [id, esCot, recarga, cat.productoPorId])

  if (!id) return null
  const tipo = doc ? TIPO_PAGO[doc.tipo_pago] || TIPO_PAGO.CONTADO : null
  const anulada = doc?.estado === 'ANULADA'
  // Lo devuelto ya no cuenta: unidades y montos netos (la venta conserva su total original)
  const totalCant = doc ? doc.items.reduce((a, x) => a + Number(x.cantidad) - Number(x.cantidad_devuelta || 0), 0) : 0
  const devuelto = doc ? redondear(doc.items.reduce((a, x) => a + Number(x.cantidad_devuelta || 0) * Number(x.precio_final), 0)) : 0
  const totalNeto = doc ? redondear(Number(doc.total) - devuelto) : 0
  const fila = doc ? { id: doc.id, folio: doc.folio, tipo_pago: doc.tipo_pago } : null

  const confirmarDevolucion = async () => {
    const cant = numero(devolver.cantidad)
    const max = devolver.item.cantidad - devolver.item.cantidad_devuelta
    if (!(cant > 0) || cant > max) return setError(`La cantidad a devolver debe estar entre 0 y ${fmtCant(max)}`)
    if (!devolver.motivo.trim()) return setError('Indica el motivo de la devolución')
    setTrabajando(true)
    setError('')
    try {
      const r = await autorizacion.ejecutar('devolucion', (pase) =>
        rpc('devolver_items', { p_venta: doc.id, p_items: [{ detalle_id: devolver.item.id, cantidad: cant }], p_motivo: devolver.motivo, p_autorizacion: pase }),
      )
      setDevolver(null)
      setRecarga((x) => x + 1)
      cat.refrescarStock()
      onCambio?.()
      alert(`Devolución ${r.folio} registrada: ${dinero(r.monto, m)}${doc.tipo_pago === 'CREDITO' ? ' (se descontó del saldo del cliente)' : ' a devolver al cliente'}.`)
    } catch (e) {
      if (!e.cancelado) setError(e.message)
    } finally {
      setTrabajando(false)
    }
  }

  return (
    <Modal abierto titulo={doc ? `Detalle de la ${esCot ? 'Cotización' : 'Orden'} — ${doc.folio}` : 'Cargando…'} onCerrar={onCerrar} ancho="max-w-5xl">
      {!doc ? (
        error ? <Aviso>{error}</Aviso> : <p className="py-8 text-center text-gray-500">Cargando…</p>
      ) : (
        <div className="space-y-4">
          <div className="flex flex-wrap items-start justify-between gap-3 border-l-4 border-green-500 bg-gray-50 p-4">
            <div className="space-y-1 text-sm">
              <div className="text-base font-semibold text-gray-800">
                {doc.cliente?.nombre} {doc.cliente?.nit && doc.cliente.nit !== 'CF' && <span className="text-sm font-normal text-gray-500">(NIT {doc.cliente.nit})</span>}
              </div>
              <div className="text-gray-600">{fechaHora(doc.fecha)} · Atendió: {doc.vendedor || '—'}</div>
              {doc.cliente?.telefono && <div className="text-gray-600">📞 {doc.cliente.telefono}</div>}
              {doc.cliente?.direccion && <div className="text-gray-600">📍 {doc.cliente.direccion}</div>}
            </div>
            <div className="flex flex-col items-end gap-2">
              <span className={`rounded-full px-3 py-1 text-sm font-medium ${tipo[1]}`}>
                {esCot ? `📄 COTIZACIÓN ${doc.tipo_pago === 'CONTADO' ? '' : `(${doc.tipo_pago})`}` : tipo[0]}
                {doc.tipo_pago === 'CUOTAS' && doc.cuotas ? ` · ${doc.cuotas} cuotas` : ''}
              </span>
              {anulada && <span className="rounded-full bg-red-100 px-3 py-1 text-sm font-semibold text-red-700">ANULADA</span>}
              {doc.estado === 'CONVERTIDA' && <span className="rounded-full bg-green-100 px-3 py-1 text-sm font-semibold text-green-700">CONVERTIDA EN VENTA</span>}
            </div>
          </div>
          {anulada && doc.motivo_anulacion && <Aviso>Motivo de anulación: {doc.motivo_anulacion}</Aviso>}
          {esCot && doc.estado === 'CONVERTIDA' && (
            <Aviso tipo="ok">
              ✔ Convertida en la venta <strong>{doc.venta?.folio || '—'}</strong>
              {doc.venta?.fecha && ` el ${fechaHora(doc.venta.fecha)}`}
              {doc.venta?.estado === 'ANULADA' && ' (esa venta fue anulada)'}. Ya no se puede editar.
            </Aviso>
          )}
          {esCot && doc.estado === 'PENDIENTE' && (
            <Aviso tipo="info">Cotización pendiente: puedes editarla (✏️) o convertirla en venta mientras no se haya convertido.</Aviso>
          )}
          {!esCot && doc.origen_cotizacion && <Aviso tipo="info">📄 Esta venta se generó desde la cotización <strong>{doc.origen_cotizacion}</strong>.</Aviso>}

          <div className="overflow-x-auto rounded-lg border">
            <Tabla className="w-full bg-white">
              <thead className="bg-gray-200">
                <tr>
                  <th className="px-4 py-2 text-left text-sm font-medium text-gray-600">Código</th>
                  <th className="px-4 py-2 text-left text-sm font-medium text-gray-600">Producto</th>
                  <th className="px-4 py-2 text-left text-sm font-medium text-gray-600">Marca</th>
                  <th className="px-4 py-2 text-left text-sm font-medium text-gray-600">Cantidad</th>
                  <th className="px-4 py-2 text-left text-sm font-medium text-gray-600">P. Venta</th>
                  <th className="px-4 py-2 text-left text-sm font-medium text-gray-600">Subtotal</th>
                  {!esCot && !anulada && <th className="px-4 py-2 text-left text-sm font-medium text-gray-600">Acción</th>}
                </tr>
              </thead>
              <tbody>
                {doc.items.map((it) => {
                  const restante = it.cantidad - it.cantidad_devuelta
                  return (
                    <tr key={it.id} className="border-b hover:bg-gray-50">
                      <td className="px-4 py-2 text-sm font-medium">{it.codigo || '—'}</td>
                      <td className="px-4 py-2 text-sm">{it.descripcion}</td>
                      <td className="px-4 py-2 text-sm">{it.marca || 'N/A'}</td>
                      <td className="px-4 py-2 text-sm">
                        {fmtCant(it.cantidad)}
                        {it.cantidad_devuelta > 0 && <div className="text-xs text-red-600">devuelto {fmtCant(it.cantidad_devuelta)}</div>}
                      </td>
                      <td className="px-4 py-2 text-sm">
                        {dinero(it.precio_final, m)}
                        {it.precio_lista != null && it.precio_final < it.precio_lista && (
                          <div className="text-xs text-gray-400 line-through">{dinero(it.precio_lista, m)}</div>
                        )}
                      </td>
                      <td className="px-4 py-2 text-sm font-medium text-green-600">
                        {it.cantidad_devuelta > 0 ? (
                          <>
                            {restante > 0 ? dinero(restante * it.precio_final, m) : <span className="text-gray-400">{dinero(0, m)}</span>}
                            <div className="text-xs font-normal text-gray-400 line-through">{dinero(it.subtotal, m)}</div>
                          </>
                        ) : dinero(it.subtotal, m)}
                      </td>
                      {!esCot && !anulada && (
                        <td className="px-4 py-2 text-sm">
                          {restante > 0 && (
                            <button
                              className="font-medium text-red-500 hover:text-red-700 hover:underline"
                              title="Devolver este producto (regresa al inventario)"
                              onClick={() => { setError(''); setDevolver({ item: it, cantidad: String(restante), motivo: '' }) }}
                            >
                              ↩️ Devolver
                            </button>
                          )}
                        </td>
                      )}
                    </tr>
                  )
                })}
              </tbody>
              <tfoot className="bg-gray-50 text-sm">
                <tr>
                  <td colSpan={3} className="px-4 py-2 text-right text-gray-600">{doc.items.length} producto(s) · {fmtCant(totalCant)} unidades</td>
                  <td colSpan={2} className="px-4 py-2 text-right font-semibold">Total:</td>
                  <td className="px-4 py-2 font-bold text-green-700" colSpan={!esCot && !anulada ? 2 : 1} data-total-neto>{dinero(totalNeto, m)}</td>
                </tr>
                {devuelto > 0 && (
                  <tr>
                    <td colSpan={7} className="px-4 py-1 text-right text-xs text-gray-500" data-devuelto>
                      Venta original {dinero(doc.total, m)} − devuelto {dinero(devuelto, m)}
                    </td>
                  </tr>
                )}
                {Number(doc.recargo) > 0 && (
                  <tr>
                    <td colSpan={7} className="px-4 py-1 text-right text-xs text-gray-500">Incluye recargo por {doc.cuotas} cuotas: {dinero(doc.recargo, m)}</td>
                  </tr>
                )}
                {!esCot && doc.tipo_pago === 'CREDITO' && (
                  <tr>
                    <td colSpan={7} className="px-4 py-1 text-right text-sm font-semibold text-purple-700">Saldo pendiente: {dinero(doc.saldo_pendiente, m)}</td>
                  </tr>
                )}
              </tfoot>
            </Tabla>
          </div>

          {devolver && (
            <div className="rounded-lg border border-red-200 bg-red-50 p-4">
              <div className="mb-3 font-semibold text-red-800">↩️ Devolver “{devolver.item.descripcion}”</div>
              <div className="grid grid-cols-1 gap-3 md:grid-cols-4">
                <Campo etiqueta={`Cantidad (máx. ${fmtCant(devolver.item.cantidad - devolver.item.cantidad_devuelta)})`}>
                  <Input inputMode="decimal" value={devolver.cantidad} onChange={(e) => setDevolver({ ...devolver, cantidad: e.target.value })} />
                </Campo>
                <Campo etiqueta="Motivo *" className="md:col-span-2">
                  <Input value={devolver.motivo} onChange={(e) => setDevolver({ ...devolver, motivo: e.target.value })} placeholder="Producto dañado, cambio, error de despacho…" autoFocus />
                </Campo>
                <div className="flex items-end gap-2">
                  <Boton variante="secundario" onClick={() => setDevolver(null)}>Cancelar</Boton>
                  <Boton variante="peligro" disabled={trabajando} onClick={confirmarDevolucion}>{trabajando ? 'Guardando…' : 'Devolver'}</Boton>
                </div>
              </div>
              <p className="mt-2 text-xs text-red-700">
                El producto regresa al inventario y queda en el kardex. {doc.tipo_pago === 'CREDITO' ? 'El monto se descuenta del saldo del cliente.' : 'Entrega al cliente el monto devuelto.'}
              </p>
            </div>
          )}
          <Aviso>{devolver ? error : doc && error}</Aviso>

          {devoluciones.length > 0 && (
            <div className="rounded-lg bg-amber-50 p-3 text-sm text-amber-900">
              <div className="mb-1 font-semibold">Devoluciones de esta venta</div>
              {devoluciones.map((d) => (
                <div key={d.folio}>
                  {d.folio} · {fechaHora(d.created_at)} · {dinero(d.monto, m)} — {d.detalle.map((x) => `${x.producto} (${fmtCant(x.cantidad)})`).join(', ')} · {d.motivo}
                </div>
              ))}
            </div>
          )}
          {doc.notas && <div className="rounded-lg bg-gray-50 p-3 text-sm"><strong>Notas:</strong> {doc.notas}</div>}

          <div className="flex flex-wrap justify-end gap-2 border-t pt-4">
            <Boton variante="primario" onClick={() => onReimprimir(doc.id)}>🧾 Recibo</Boton>
            {esCot && doc.estado === 'PENDIENTE' && s.puede('cotizaciones.crear') && <Boton variante="secundario" onClick={() => onEditar(doc.id)}>✏️ Editar</Boton>}
            {esCot && doc.estado === 'PENDIENTE' && s.puede('cotizaciones.convertir') && <Boton variante="exito" onClick={() => onAccion('convertir', fila)}>🛒 Convertir en venta</Boton>}
            {!anulada && doc.estado !== 'CONVERTIDA' && (!esCot || s.puede('cotizaciones.anular')) && (
              <Boton variante="peligro" onClick={() => onAccion('anular', fila)}>🗑️ {esCot ? 'Anular cotización' : 'Anular toda la venta'}</Boton>
            )}
          </div>
        </div>
      )}
    </Modal>
  )
}


// Confirmación de venta al crédito: límite, saldo, disponible y nuevo saldo
function ModalCredito({ info, total, cliente, moneda, onListo }) {
  const fila = (t, v, clase = '') => (
    <div className="flex justify-between py-1"><span className="text-gray-600">{t}</span><span className={`font-semibold ${clase}`}>{v}</span></div>
  )
  if (info.cargando) {
    return <Modal abierto titulo="💳 Venta al crédito" onCerrar={() => onListo(false)} ancho="max-w-md"><p className="text-sm text-gray-500">Consultando la cuenta de crédito…</p></Modal>
  }
  const c = info.cuenta
  if (!c && !info.error) {
    return (
      <Modal abierto titulo="💳 Venta al crédito" onCerrar={() => onListo(false)} ancho="max-w-md">
        <div className="space-y-3 text-sm" data-modal-credito>
          <p><strong>Cliente:</strong> {cliente}</p>
          <Aviso>Este cliente no tiene cuenta de crédito. Ábrela primero en Cuentas Crédito con su límite y vuelve a completar la venta.</Aviso>
          <div className="flex justify-end"><Boton variante="secundario" onClick={() => onListo(false)} autoFocus>Entendido</Boton></div>
        </div>
      </Modal>
    )
  }
  const limite = c ? (c.limite == null ? null : Number(c.limite)) : null
  const saldo = c ? Number(c.saldo) : 0
  const dias = c ? c.dias_credito : null
  const disponible = limite == null ? null : Math.max(limite - saldo, 0)
  const nuevo = saldo + total
  const excede = limite != null && nuevo > limite
  const inactiva = c && c.estado !== 'ACTIVA'
  return (
    <Modal abierto titulo="💳 Confirmar venta al crédito" onCerrar={() => onListo(false)} ancho="max-w-md">
      <div className="space-y-3 text-sm" data-modal-credito>
        <p><strong>Cliente:</strong> {cliente}</p>
        {info.error && <Aviso>{info.error}</Aviso>}
        <div className="rounded-lg border bg-gray-50 p-3">
          {fila('Límite de crédito', limite == null ? 'Sin límite' : dinero(limite, moneda))}
          {fila('Saldo actual', dinero(saldo, moneda), saldo > 0 ? 'text-red-600' : '')}
          {fila('Disponible', disponible == null ? 'Sin límite' : dinero(disponible, moneda), 'text-green-700')}
          <div className="my-1 border-t" />
          {fila('Esta venta', dinero(total, moneda))}
          {fila('Nuevo saldo', dinero(nuevo, moneda), excede ? 'text-red-600' : '')}
          {dias != null && fila('Vence en', `${dias} días`)}
        </div>
        {inactiva && <Aviso>La cuenta de crédito del cliente está {c.estado.toLowerCase()}. No se puede vender al crédito.</Aviso>}
        {excede && !inactiva && (
          <div className="rounded-lg border border-amber-300 bg-amber-50 p-3 text-amber-800">
            ⚠️ La venta excede el límite por {dinero(nuevo - limite, moneda)}. Si no tienes permiso para excederlo, se pedirá la autorización de un encargado.
          </div>
        )}
        <div className="flex justify-end gap-2 pt-1">
          <Boton variante="secundario" onClick={() => onListo(false)}>Cancelar</Boton>
          <Boton disabled={inactiva} onClick={() => onListo(true)} autoFocus>💳 Confirmar venta</Boton>
        </div>
      </div>
    </Modal>
  )
}
