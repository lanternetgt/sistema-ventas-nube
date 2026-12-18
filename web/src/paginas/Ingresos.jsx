import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { useSesion } from '../lib/sesion'
import { useCatalogo } from '../lib/catalogo'
import { rpc, supabase } from '../lib/supabase'
import { buscar, prepararTexto } from '../lib/busqueda'
import { cantidad as fmtCant, dinero, fechaHora, numero, redondear } from '../lib/formato'
import BuscadorProducto from '../componentes/BuscadorProducto'
import Autocompletar, { Resaltar } from '../componentes/Autocompletar'
import { Aviso, Boton, Campo, InputFecha, Input, Modal, Panel, Seccion, Tarjeta, claseTd, claseTh } from '../componentes/ui'
import Tabla from '../componentes/Tabla'
import { avisar } from '../componentes/Avisos'

const hoyISO = () => new Date().toLocaleDateString('en-CA')
const tempVacio = () => ({ producto: null, nuevoNombre: '', marca: '', barras: '', cantidad: '', costo: '', precio: '' })

// "Registro de Ingresos" con la distribución del sistema anterior:
// "Agregar Producto al Lote" | "Lote de Ingresos", proveedor e historial.
export default function Ingresos() {
  const s = useSesion()
  const cat = useCatalogo()
  const refBuscador = useRef(null)
  const refCantidad = useRef(null)
  const [temp, setTemp] = useState(tempVacio)
  const [lote, setLote] = useState([])
  const [proveedor, setProveedor] = useState(null)
  const [provTexto, setProvTexto] = useState('')
  const [documento, setDocumento] = useState('')
  const [notas, setNotas] = useState('')
  const [proveedores, setProveedores] = useState([])
  const [costoRef, setCostoRef] = useState(null)
  const [error, setError] = useState('')
  const [guardando, setGuardando] = useState(false)
  const [recarga, setRecarga] = useState(0)
  const puedeCrear = s.puede('compras.crear')
  const puedePrecio = s.puede('productos.precios')
  const verCostos = s.puede('inventario.ver_costos')

  useEffect(() => {
    supabase
      .from('proveedores')
      .select('id, codigo, nombre, nit, telefono')
      .eq('activo', true)
      .then(({ data }) => setProveedores((data || []).map((p) => ({ ...p, _texto: prepararTexto(p.codigo, p.nombre, p.nit, p.telefono) }))))
  }, [recarga])

  const resultadosProv = useMemo(() => buscar(proveedores, provTexto, (p) => p._texto, { nombre: (p) => p.nombre, limite: 8 }), [proveedores, provTexto])

  const elegir = (p) => {
    setTemp({ ...tempVacio(), producto: p, marca: p.marca || '', precio: String(p.precio_venta) })
    setCostoRef(null)
    if (verCostos) {
      supabase.from('productos').select('ultimo_costo, costo_promedio').eq('id', p.id).single().then(({ data }) => setCostoRef(data))
    }
    setTimeout(() => refCantidad.current?.focus(), 0)
  }
  const crear = (nombre) => {
    setTemp({ ...tempVacio(), nuevoNombre: nombre })
    setCostoRef(null)
  }

  const costo = numero(temp.costo)
  const precio = numero(temp.precio)
  const margen = costo > 0 && precio > 0 ? ((precio - costo) / precio) * 100 : null
  const esNuevo = !temp.producto && temp.nuevoNombre
  const listo = (temp.producto || temp.nuevoNombre.trim()) && numero(temp.cantidad) > 0 && (!esNuevo || precio > 0)

  const agregar = () => {
    if (!listo) return
    setLote((l) => [
      ...l,
      {
        producto_id: temp.producto?.id || null,
        nombre: temp.producto?.nombre || temp.nuevoNombre.trim(),
        marca: temp.marca,
        barras: temp.barras,
        cantidad: numero(temp.cantidad),
        costo,
        precio: temp.precio === '' ? null : precio,
        precioActual: temp.producto?.precio_venta ?? null,
      },
    ])
    setTemp(tempVacio())
    setCostoRef(null)
    setTimeout(() => refBuscador.current?.focus(), 0)
  }

  const total = redondear(lote.reduce((a, it) => a + it.cantidad * it.costo, 0))

  const registrar = async () => {
    setError('')
    const p = {
      sucursal_id: s.sucursalId,
      proveedor_id: proveedor?.id || null,
      proveedor_nombre: proveedor ? null : provTexto.trim() || null,
      numero_documento: documento || null,
      notas: notas || null,
      items: lote.map((it) => ({
        producto_id: it.producto_id,
        producto: it.producto_id ? undefined : { nombre: it.nombre, marca: it.marca || null, codigo_barras: it.barras || null },
        cantidad: it.cantidad,
        costo: it.costo,
        precio_venta: !it.producto_id ? it.precio : puedePrecio && it.precio != null && it.precio !== it.precioActual ? it.precio : null,
      })),
    }
    setGuardando(true)
    try {
      const r = await rpc('registrar_compra', { p })
      avisar(`Ingreso ${r.folio} registrado por ${dinero(r.total, s.moneda)}.`)
      setLote([])
      setProveedor(null)
      setProvTexto('')
      setDocumento('')
      setNotas('')
      cat.refrescarTodo()
      setRecarga((x) => x + 1)
    } catch (e) {
      setError(e.message)
    } finally {
      setGuardando(false)
    }
  }

  return (
    <Tarjeta titulo="Registro de Ingresos" icono="📦">
      {puedeCrear && (
        <>
          <div className="grid grid-cols-1 gap-8 md:grid-cols-2">
            <Panel titulo="Agregar Producto al Lote">
              <div className="space-y-4">
                <Campo etiqueta="Nombre Producto">
                  {temp.producto || temp.nuevoNombre ? (
                    <div className={`rounded-lg border-2 bg-white px-4 py-2 ${temp.producto ? 'border-blue-300' : 'border-green-300'}`}>
                      <div className="flex items-start justify-between gap-2">
                        {temp.producto ? (
                          <div className="min-w-0">
                            <div className="truncate font-medium">{temp.producto.nombre}</div>
                            <div className="text-xs text-gray-500">
                              {temp.producto.codigo} · Stock: {fmtCant(cat.stock[temp.producto.id] ?? 0)}
                              {costoRef && ` · Último costo ${dinero(costoRef.ultimo_costo, s.moneda)}`}
                            </div>
                          </div>
                        ) : (
                          <div className="flex-1">
                            <div className="mb-1 text-xs font-semibold text-green-700">PRODUCTO NUEVO</div>
                            <input className="w-full rounded border px-2 py-1" value={temp.nuevoNombre} onChange={(e) => setTemp({ ...temp, nuevoNombre: e.target.value })} />
                          </div>
                        )}
                        <button type="button" className="text-red-500 hover:text-red-700" onClick={() => setTemp(tempVacio())}>✕</button>
                      </div>
                    </div>
                  ) : (
                    <BuscadorProducto ref={refBuscador} onElegir={elegir} onCrear={crear} incluirInactivos autoFocus />
                  )}
                </Campo>
                {esNuevo && (
                  <div className="grid grid-cols-2 gap-4">
                    <Campo etiqueta="Marca"><Input value={temp.marca} onChange={(e) => setTemp({ ...temp, marca: e.target.value })} /></Campo>
                    <Campo etiqueta="Código de barras"><Input value={temp.barras} onChange={(e) => setTemp({ ...temp, barras: e.target.value })} placeholder="Opcional" /></Campo>
                  </div>
                )}
                <Campo etiqueta="Cantidad" ayuda="Usa punto (.) para decimales. Ejemplos: 0.5 = medio, 1.25 = uno y cuarto">
                  <Input ref={refCantidad} inputMode="decimal" value={temp.cantidad} onChange={(e) => setTemp({ ...temp, cantidad: e.target.value.replace(',', '.') })} placeholder="Ej: 1.5, 2.75, 0.5" />
                </Campo>
                <Campo etiqueta={`Precio Compra (${s.moneda})`}>
                  <Input inputMode="decimal" value={temp.costo} onChange={(e) => setTemp({ ...temp, costo: e.target.value.replace(',', '.') })} placeholder="Ej: 25.50" />
                </Campo>
                <Campo
                  etiqueta={`Precio Venta (${s.moneda})`}
                  ayuda={temp.producto && !puedePrecio ? 'No tienes permiso para cambiar precios; se mantiene el actual.' : undefined}
                >
                  <Input
                    inputMode="decimal"
                    value={temp.precio}
                    disabled={Boolean(temp.producto) && !puedePrecio}
                    onChange={(e) => setTemp({ ...temp, precio: e.target.value.replace(',', '.') })}
                    onKeyDown={(e) => e.key === 'Enter' && agregar()}
                    placeholder="Ej: 35.75"
                    className={temp.producto && temp.precio !== '' && precio !== temp.producto.precio_venta ? '!border-amber-400 !bg-amber-50' : ''}
                  />
                </Campo>
                {(margen != null || (temp.producto && precio !== temp.producto.precio_venta && temp.precio !== '')) && (
                  <p className={`-mt-2 text-sm ${margen != null && margen < 0 ? 'font-semibold text-red-600' : 'text-gray-600'}`}>
                    {margen != null && `Margen: ${margen.toFixed(1)}%. `}
                    {temp.producto && precio !== temp.producto.precio_venta && temp.precio !== '' && `Precio actual: ${dinero(temp.producto.precio_venta, s.moneda)} (se actualizará).`}
                    {margen != null && margen < 0 && ' ¡El precio de venta es menor que el costo!'}
                  </p>
                )}
                <button
                  type="button"
                  onClick={agregar}
                  disabled={!listo}
                  className={`w-full rounded-lg py-2 font-medium transition-all ${!listo ? 'cursor-not-allowed bg-gray-400 text-gray-200' : 'bg-gradient-to-r from-blue-500 to-indigo-600 text-white hover:from-blue-600 hover:to-indigo-700 hover:shadow-lg'}`}
                >
                  ➕ Agregar al Lote
                </button>
              </div>
            </Panel>

            <Panel titulo="Lote de Ingresos">
              {!lote.length ? (
                <p className="py-8 text-center text-gray-500">El lote está vacío</p>
              ) : (
                <>
                  <div className="mb-4 overflow-x-auto">
                    <Tabla className="w-full">
                      <thead className="bg-white">
                        <tr>
                          <th className={claseTh}>Producto</th>
                          <th className={claseTh}>Cant.</th>
                          <th className={claseTh}>P. Compra</th>
                          <th className={claseTh}>P. Venta</th>
                          <th className={claseTh}>Subtotal</th>
                          <th className={claseTh}></th>
                        </tr>
                      </thead>
                      <tbody>
                        {lote.map((it, i) => (
                          <tr key={i} className="border-b">
                            <td className={claseTd}>
                              {it.nombre}
                              {!it.producto_id && <span className="ml-1 rounded bg-green-100 px-1 text-xs text-green-700">nuevo</span>}
                            </td>
                            <td className={claseTd}>{fmtCant(it.cantidad)}</td>
                            <td className={claseTd}>{dinero(it.costo, s.moneda)}</td>
                            <td className={claseTd}>
                              {it.precio != null ? dinero(it.precio, s.moneda) : '—'}
                              {it.producto_id && it.precio != null && it.precio !== it.precioActual && puedePrecio && <div className="text-xs text-amber-600">antes {dinero(it.precioActual, s.moneda)}</div>}
                            </td>
                            <td className={`${claseTd} font-medium text-green-600`}>{dinero(it.cantidad * it.costo, s.moneda)}</td>
                            <td className="px-4 py-2">
                              <button className="text-red-500 hover:text-red-700" onClick={() => setLote((l) => l.filter((_, j) => j !== i))}>🗑️</button>
                            </td>
                          </tr>
                        ))}
                      </tbody>
                    </Tabla>
                  </div>
                  <div className="rounded-lg border-t bg-white p-4 text-right">
                    <span className="text-lg font-bold">Total: {dinero(total, s.moneda)}</span>
                  </div>
                </>
              )}
            </Panel>
          </div>

          <Seccion titulo="Información del Proveedor" className="md:px-6">
            <div className="grid grid-cols-1 gap-4 md:grid-cols-3">
              <Campo etiqueta="Proveedor">
                {proveedor ? (
                  <div className="flex items-center justify-between rounded-lg border-2 border-green-300 bg-green-50 px-4 py-2">
                    <span>{proveedor.nombre}</span>
                    <button className="text-sm text-red-500" onClick={() => { setProveedor(null); setProvTexto('') }}>✕</button>
                  </div>
                ) : (
                  <Autocompletar
                    valor={provTexto}
                    onCambio={setProvTexto}
                    resultados={resultadosProv}
                    onElegir={setProveedor}
                    placeholder="Escriba el nombre (si no existe, se crea)"
                    renderItem={(p) => (
                      <div>
                        <Resaltar texto={p.nombre} q={provTexto} />
                        {p.nit && <span className="text-xs text-gray-500"> · NIT {p.nit}</span>}
                      </div>
                    )}
                  />
                )}
              </Campo>
              <Campo etiqueta="No. de factura del proveedor"><Input value={documento} onChange={(e) => setDocumento(e.target.value)} /></Campo>
              <Campo etiqueta="Notas"><Input value={notas} onChange={(e) => setNotas(e.target.value)} placeholder="Opcional" /></Campo>
            </div>
          </Seccion>

          <div className="mt-6 space-y-3">
            <Aviso>{error}</Aviso>
          </div>
          <div className="mt-6 flex justify-center gap-3">
            <button
              type="button"
              onClick={registrar}
              disabled={!lote.length || guardando}
              className={`rounded-lg px-8 py-3 font-medium transition-all ${!lote.length || guardando ? 'cursor-not-allowed bg-gray-400 text-gray-200' : 'bg-gradient-to-r from-blue-500 to-indigo-600 text-white hover:from-blue-600 hover:to-indigo-700 hover:shadow-lg'}`}
            >
              {guardando ? '⏳ Procesando...' : `✓ Registrar Ingreso (${dinero(total, s.moneda)})`}
            </button>
            {lote.length > 0 && <Boton variante="secundario" onClick={() => setLote([])}>Limpiar</Boton>}
          </div>
        </>
      )}
      <Historial recarga={recarga} onCambio={() => { setRecarga((x) => x + 1); cat.refrescarTodo() }} />
    </Tarjeta>
  )
}

function Historial({ recarga, onCambio }) {
  const s = useSesion()
  const [f, setF] = useState({ inicio: hoyISO(), fin: hoyISO(), texto: '' })
  const [filas, setFilas] = useState([])
  const [abierto, setAbierto] = useState(null) // id del ingreso en el modal
  const [anular, setAnular] = useState(null)

  const cargar = useCallback(async () => {
    const fin = new Date(`${f.fin}T00:00:00`)
    fin.setDate(fin.getDate() + 1)
    const { data } = await supabase
      .from('compras')
      .select('id, folio, fecha, total, estado, numero_documento, motivo_anulacion, proveedores(nombre), sucursales(nombre), compra_detalle(cantidad)')
      .gte('fecha', new Date(`${f.inicio}T00:00:00`).toISOString())
      .lt('fecha', fin.toISOString())
      .order('fecha', { ascending: false })
      .limit(300)
    setFilas(
      (data || []).map((x) => ({
        ...x,
        items: (x.compra_detalle || []).length,
        unidades: (x.compra_detalle || []).reduce((a, d) => a + Number(d.cantidad || 0), 0),
      })),
    )
  }, [f.inicio, f.fin])
  useEffect(() => { cargar() }, [cargar, recarga])

  const visibles = f.texto.trim()
    ? filas.filter((x) => `${x.folio} ${x.proveedores?.nombre || ''} ${x.numero_documento || ''}`.toLowerCase().includes(f.texto.trim().toLowerCase()))
    : filas
  const totales = useMemo(() => {
    const vigentes = visibles.filter((x) => x.estado !== 'ANULADA')
    return {
      total: vigentes.reduce((a, x) => a + Number(x.total), 0),
      items: vigentes.reduce((a, x) => a + x.items, 0),
      unidades: vigentes.reduce((a, x) => a + x.unidades, 0),
    }
  }, [visibles])
  const pos = visibles.findIndex((x) => x.id === abierto)

  return (
    <Seccion titulo="Historial de Ingresos (por Lote)">
      <div className="mb-4 rounded-lg bg-gray-50 p-4">
        <h4 className="mb-3 font-semibold text-gray-700">Filtros</h4>
        <div className="grid grid-cols-1 items-end gap-4 md:grid-cols-4">
          <Campo etiqueta="Fecha Inicio"><InputFecha value={f.inicio} onChange={(e) => setF({ ...f, inicio: e.target.value })} /></Campo>
          <Campo etiqueta="Fecha Fin"><InputFecha value={f.fin} onChange={(e) => setF({ ...f, fin: e.target.value })} /></Campo>
          <Campo etiqueta="Proveedor/Lote"><Input value={f.texto} onChange={(e) => setF({ ...f, texto: e.target.value })} placeholder="Buscar proveedor, lote o factura" /></Campo>
          <button className="rounded-lg bg-gray-500 px-4 py-2 text-white hover:bg-gray-600" onClick={() => setF({ inicio: hoyISO(), fin: hoyISO(), texto: '' })}>🗑️ Limpiar Filtros</button>
        </div>
        <p className="mt-3 text-sm text-gray-600">
          Mostrando {visibles.length} lotes · {totales.items} productos · {fmtCant(totales.unidades)} unidades · <b>{dinero(totales.total, s.moneda)}</b>
          {visibles.some((x) => x.estado === 'ANULADA') && <span className="text-gray-400"> (sin contar anulados)</span>}
        </p>
      </div>
      <div className="overflow-x-auto">
        <Tabla className="w-full" exportar="Ingresos">
          <thead className="bg-gray-100">
            <tr>
              <th className={claseTh}>ID Lote</th>
              <th className={claseTh}>Fecha</th>
              <th className={claseTh}>Proveedor</th>
              <th className={claseTh}>Factura</th>
              <th className={claseTh}>Sucursal</th>
              <th className={claseTh}># Items</th>
              <th className={claseTh}>Total Cantidad</th>
              <th className={claseTh}>Total</th>
              <th className={claseTh}>Acciones</th>
            </tr>
          </thead>
          <tbody>
            {visibles.map((r) => (
              <tr key={r.id} className={`cursor-pointer border-b hover:bg-gray-50 ${r.estado === 'ANULADA' ? 'text-gray-400' : ''} ${abierto === r.id ? 'bg-blue-50' : ''}`} onClick={() => setAbierto(r.id)}>
                <td className={`${claseTd} font-medium`}>
                  {r.folio}
                  {r.estado === 'ANULADA' && <span className="ml-1 rounded bg-red-100 px-1 text-xs text-red-600" title={r.motivo_anulacion}>ANULADO</span>}
                </td>
                <td className={claseTd}>{fechaHora(r.fecha)}</td>
                <td className={claseTd}>{r.proveedores?.nombre || '—'}</td>
                <td className={claseTd}>{r.numero_documento || '—'}</td>
                <td className={claseTd}>{r.sucursales?.nombre}</td>
                <td className={claseTd}>{r.items}</td>
                <td className={claseTd}>{fmtCant(r.unidades)}</td>
                <td className={`${claseTd} font-medium`}>{dinero(r.total, s.moneda)}</td>
                <td className="whitespace-nowrap px-4 py-2" onClick={(e) => e.stopPropagation()}>
                  <button className="mr-2 rounded-lg bg-blue-50 px-2.5 py-1 text-blue-600 hover:bg-blue-100" onClick={() => setAbierto(r.id)}>🔍 Ver</button>
                  {r.estado !== 'ANULADA' && s.puede('compras.anular') && (
                    <button className="rounded bg-red-500 px-2 py-1 text-white hover:bg-red-600" onClick={() => setAnular(r)} title="Anular lote">🗑️</button>
                  )}
                </td>
              </tr>
            ))}
            {!visibles.length && <tr><td colSpan={9} className="py-6 text-center text-gray-500">No hay ingresos en este rango de fechas</td></tr>}
          </tbody>
        </Tabla>
      </div>
      {pos >= 0 && (
        <DetalleIngreso
          fila={visibles[pos]}
          pos={pos}
          total={visibles.length}
          onMover={(d) => visibles[pos + d] && setAbierto(visibles[pos + d].id)}
          onCerrar={() => setAbierto(null)}
          onAnular={() => setAnular(visibles[pos])}
          onCambio={() => { cargar(); onCambio() }}
        />
      )}
      <AnularIngreso fila={anular} onCerrar={() => setAnular(null)} onListo={() => { setAnular(null); cargar(); onCambio() }} />
    </Seccion>
  )
}

function Dato({ titulo, valor, pie, color = 'text-gray-800' }) {
  return (
    <div className="rounded-xl border border-gray-100 bg-gray-50 px-4 py-3">
      <p className="text-xs font-medium text-gray-500">{titulo}</p>
      <p className={`text-lg font-bold ${color}`}>{valor}</p>
      {pie && <p className="text-xs text-gray-400">{pie}</p>}
    </div>
  )
}

// Detalle de un ingreso en un modal (antes era una fila expandible), con corrección
function DetalleIngreso({ fila, pos, total, onMover, onCerrar, onAnular, onCambio }) {
  const s = useSesion()
  const m = s.moneda
  const [cab, setCab] = useState(null)
  const [lineas, setLineas] = useState(null)
  const [estado, setEstado] = useState(null) // { editable, motivo, vence, minutos, lineas: {id: bloqueo} }
  const [anularLinea, setAnularLinea] = useState(null)
  const [editando, setEditando] = useState(false)
  const [version, setVersion] = useState(0)
  const [ahora, setAhora] = useState(Date.now())

  useEffect(() => {
    let vivo = true
    setLineas(null)
    Promise.all([
      supabase.from('compras').select('id, folio, fecha, total, estado, numero_documento, notas, motivo_anulacion, anulada_en, anulada_por, proveedor_id, proveedores(nombre, nit, telefono), sucursales(nombre), usuarios(nombre)').eq('id', fila.id).maybeSingle(),
      supabase.from('compra_detalle').select('id, linea, producto_id, cantidad, costo_unitario, subtotal, precio_venta_anterior, precio_venta_nuevo, productos(codigo, nombre, marca, precio_venta)').eq('compra_id', fila.id).order('linea'),
      s.puede('compras.editar') && fila.estado !== 'ANULADA' ? rpc('estado_edicion_compra', { p_compra: fila.id }).catch(() => null) : Promise.resolve(null),
    ]).then(async ([c, d, est]) => {
      if (!vivo) return
      let anulo = null
      if (c.data?.anulada_por) {
        const { data } = await supabase.from('usuarios').select('nombre').eq('id', c.data.anulada_por).maybeSingle()
        anulo = data?.nombre
      }
      if (!vivo) return
      setCab(c.data ? { ...c.data, anulo } : null)
      setLineas(d.data || [])
      setEstado(est)
    })
    return () => { vivo = false }
  }, [fila.id, fila.estado, fila.total, version])
  useEffect(() => { setEditando(false) }, [fila.id])
  // Reloj para la cuenta regresiva del plazo de corrección
  useEffect(() => {
    const t = setInterval(() => setAhora(Date.now()), 30000)
    return () => clearInterval(t)
  }, [])

  // ← → para pasar al ingreso anterior o siguiente (no mientras se edita)
  useEffect(() => {
    const tecla = (e) => {
      if (editando || anularLinea || e.target.closest?.('input, textarea, select')) return
      if (e.key === 'ArrowLeft') onMover(-1)
      if (e.key === 'ArrowRight') onMover(1)
    }
    window.addEventListener('keydown', tecla)
    return () => window.removeEventListener('keydown', tecla)
  }, [onMover, anularLinea, editando])

  const c = cab || fila
  const anulado = c.estado === 'ANULADA'
  const filasDet = (lineas || []).map((d) => {
    const pventa = Number(d.precio_venta_nuevo ?? d.productos?.precio_venta ?? 0)
    const costo = Number(d.costo_unitario)
    return { ...d, pventa, margen: pventa > 0 ? ((pventa - costo) / pventa) * 100 : null, valorVenta: pventa * Number(d.cantidad) }
  })
  const unidades = filasDet.reduce((a, d) => a + Number(d.cantidad), 0)
  const valorVenta = filasDet.reduce((a, d) => a + d.valorVenta, 0)
  const ganancia = valorVenta - Number(c.total)
  const puedeAnular = !anulado && s.puede('compras.anular')
  const minutosRestantes = estado?.editable ? Math.max(0, Math.ceil((new Date(estado.vence).getTime() - ahora) / 60000)) : 0
  const puedeEditar = estado?.editable && minutosRestantes > 0
  const boton = 'rounded-lg border bg-white px-3 py-1.5 text-sm text-gray-600 hover:bg-gray-50 disabled:cursor-not-allowed disabled:opacity-40'
  const titulo = (
    <span className="flex flex-wrap items-center gap-2">
      <span className="flex h-9 w-9 items-center justify-center rounded-xl bg-gradient-to-br from-emerald-500 to-teal-600 text-lg text-white">📦</span>
      <span>Ingreso {c.folio}</span>
      <span className={`rounded-full px-2 py-0.5 text-xs font-semibold ${anulado ? 'bg-red-100 text-red-700' : 'bg-green-100 text-green-700'}`}>{anulado ? 'ANULADO' : 'REGISTRADO'}</span>
      {editando && <span className="rounded-full bg-amber-100 px-2 py-0.5 text-xs font-semibold text-amber-800">✏️ CORRIGIENDO</span>}
    </span>
  )

  return (
    <Modal abierto titulo={titulo} onCerrar={onCerrar} ancho="max-w-6xl">
      {editando ? (
        <EditarIngreso
          c={c}
          lineas={filasDet}
          bloqueos={estado?.lineas || {}}
          minutosRestantes={minutosRestantes}
          onCancelar={() => setEditando(false)}
          onListo={(r) => {
            avisar(`Ingreso ${r.folio} corregido. Nuevo total: ${dinero(r.total, m)}`)
            setEditando(false)
            setVersion((v) => v + 1)
            onCambio()
          }}
        />
      ) : (
        <div className="space-y-5" data-detalle-ingreso>
          <div className="flex flex-wrap items-start justify-between gap-3">
            <dl className="grid grid-cols-2 gap-x-6 gap-y-1 text-sm sm:grid-cols-3">
              <div><dt className="text-xs text-gray-500">Fecha</dt><dd className="font-medium">{fechaHora(c.fecha)}</dd></div>
              <div><dt className="text-xs text-gray-500">Proveedor</dt><dd className="font-medium">{c.proveedores?.nombre || '—'}{c.proveedores?.nit ? <span className="text-gray-400"> · NIT {c.proveedores.nit}</span> : ''}</dd></div>
              <div><dt className="text-xs text-gray-500">Factura</dt><dd className="font-medium">{c.numero_documento || '—'}</dd></div>
              <div><dt className="text-xs text-gray-500">Sucursal</dt><dd className="font-medium">{c.sucursales?.nombre || '—'}</dd></div>
              <div><dt className="text-xs text-gray-500">Registró</dt><dd className="font-medium">{c.usuarios?.nombre || '—'}</dd></div>
              {c.proveedores?.telefono && <div><dt className="text-xs text-gray-500">Tel. proveedor</dt><dd className="font-medium">{c.proveedores.telefono}</dd></div>}
            </dl>
            <span className="flex items-center gap-2 text-sm text-gray-500">
              <button className={boton} disabled={pos <= 0} onClick={() => onMover(-1)} title="Anterior (←)">← Anterior</button>
              <span className="tabular-nums">{pos + 1} de {total}</span>
              <button className={boton} disabled={pos >= total - 1} onClick={() => onMover(1)} title="Siguiente (→)">Siguiente →</button>
            </span>
          </div>

          {c.notas && <p className="rounded-lg bg-gray-50 px-3 py-2 text-sm text-gray-700"><b>Notas:</b> {c.notas}</p>}
          {anulado && (
            <div className="rounded-lg border border-red-200 bg-red-50 px-3 py-2 text-sm text-red-700">
              <b>Anulado</b>{c.anulada_en ? ` el ${fechaHora(c.anulada_en)}` : ''}{c.anulo ? ` por ${c.anulo}` : ''}{c.motivo_anulacion ? ` · Motivo: ${c.motivo_anulacion}` : ''}
            </div>
          )}
          {estado && !anulado && (
            puedeEditar ? (
              <div className="flex flex-wrap items-center justify-between gap-2 rounded-lg border border-amber-200 bg-amber-50 px-3 py-2 text-sm text-amber-900" data-plazo-edicion>
                <span>✏️ Puedes corregir este ingreso hasta las <b>{new Date(estado.vence).toLocaleTimeString('es-GT', { hour: '2-digit', minute: '2-digit' })}</b> (quedan {minutosRestantes} min). Los productos con ventas o movimientos posteriores no se pueden cambiar.</span>
                <Boton onClick={() => setEditando(true)}>✏️ Editar</Boton>
              </div>
            ) : (
              <p className="text-xs text-gray-400" data-plazo-edicion>✏️ {estado.motivo || 'Ya pasó el tiempo para corregirlo'}</p>
            )
          )}

          <div className="grid grid-cols-2 gap-3 md:grid-cols-5">
            <Dato titulo="Productos" valor={lineas ? filasDet.length : '…'} />
            <Dato titulo="Unidades" valor={lineas ? fmtCant(unidades) : '…'} />
            <Dato titulo="Total del ingreso" valor={dinero(c.total, m)} color="text-gray-900" />
            <Dato titulo="Valor a precio de venta" valor={lineas ? dinero(valorVenta, m) : '…'} color="text-green-600" />
            <Dato
              titulo="Ganancia estimada"
              valor={lineas ? dinero(ganancia, m) : '…'}
              color={ganancia >= 0 ? 'text-blue-600' : 'text-red-600'}
              pie={valorVenta > 0 ? `Margen ${((ganancia / valorVenta) * 100).toFixed(1)}%` : ''}
            />
          </div>

          <div className="overflow-x-auto rounded-xl border">
            {lineas === null ? (
              <p className="p-6 text-center text-sm text-gray-500">Cargando productos…</p>
            ) : (
              <Tabla className="w-full text-sm" exportar={`Ingreso ${c.folio}`}>
                <thead className="bg-gray-100">
                  <tr>
                    <th className={claseTh}>#</th>
                    <th className={claseTh}>ID Producto</th>
                    <th className={claseTh}>Producto</th>
                    <th className={claseTh}>Marca</th>
                    <th className={claseTh}>Cantidad</th>
                    <th className={claseTh}>P. Compra</th>
                    <th className={claseTh}>P. Venta</th>
                    <th className={claseTh}>Margen</th>
                    <th className={claseTh}>Total</th>
                    <th className={claseTh}>Acción</th>
                  </tr>
                </thead>
                <tbody>
                  {filasDet.map((d, i) => (
                    <tr key={d.id} className="border-b hover:bg-gray-50">
                      <td className={`${claseTd} text-gray-400`}>{i + 1}</td>
                      <td className={claseTd}>{d.productos?.codigo}</td>
                      <td className={`${claseTd} font-medium`}>{d.productos?.nombre}</td>
                      <td className={claseTd}>{d.productos?.marca || '—'}</td>
                      <td className={claseTd}>{fmtCant(d.cantidad)}</td>
                      <td className={claseTd}>{dinero(d.costo_unitario, m)}</td>
                      <td className={claseTd}>
                        {dinero(d.pventa, m)}
                        {d.precio_venta_nuevo != null && Number(d.precio_venta_anterior) !== Number(d.precio_venta_nuevo) && (
                          <span className="block text-xs text-amber-700" title="Precio cambiado con este ingreso">antes {dinero(d.precio_venta_anterior, m)}</span>
                        )}
                      </td>
                      <td className={`${claseTd} ${d.margen != null && d.margen < 0 ? 'text-red-600' : ''}`}>{d.margen == null ? '—' : `${d.margen.toFixed(1)}%`}</td>
                      <td className={`${claseTd} font-medium`}>{dinero(d.subtotal, m)}</td>
                      <td className="px-4 py-2">
                        {puedeAnular && (
                          <button className="rounded bg-red-100 px-2 py-1 text-xs text-red-700 hover:bg-red-200" title="Anular solo esta línea" onClick={() => setAnularLinea({ fila: c, linea: d })}>🗑️</button>
                        )}
                      </td>
                    </tr>
                  ))}
                  {!filasDet.length && <tr><td colSpan={10} className="py-6 text-center text-gray-500">Sin productos</td></tr>}
                </tbody>
              </Tabla>
            )}
          </div>

          <div className="flex flex-wrap items-center justify-between gap-2">
            <p className="text-xs text-gray-400">P. Venta: el precio que dejó este ingreso o, si no lo cambió, el precio actual del producto. Usa ← → para pasar de un ingreso a otro.</p>
            <div className="flex gap-2">
              {puedeAnular && <Boton variante="peligro" onClick={onAnular}>🗑️ Anular ingreso</Boton>}
              <Boton variante="secundario" onClick={onCerrar}>Cerrar</Boton>
            </div>
          </div>
        </div>
      )}
      <AnularLinea
        datos={anularLinea}
        onCerrar={() => setAnularLinea(null)}
        onListo={(r) => {
          setAnularLinea(null)
          avisar(r.ingreso_anulado ? `Era la última línea: el ingreso ${r.folio} quedó anulado` : `Línea de ${r.producto} anulada. Nuevo total de ${r.folio}: ${dinero(r.total, m)}`)
          setVersion((v) => v + 1)
          onCambio()
        }}
      />
    </Modal>
  )
}

// Corrección de un ingreso: encabezado, líneas (si no están bloqueadas), quitar y agregar productos
function EditarIngreso({ c, lineas, bloqueos, minutosRestantes, onCancelar, onListo }) {
  const s = useSesion()
  const m = s.moneda
  const puedePrecio = s.puede('productos.precios')
  const [doc, setDoc] = useState(c.numero_documento || '')
  const [notas, setNotas] = useState(c.notas || '')
  const [proveedor, setProveedor] = useState(c.proveedor_id ? { id: c.proveedor_id, nombre: c.proveedores?.nombre } : null)
  const [provTexto, setProvTexto] = useState('')
  const [proveedores, setProveedores] = useState([])
  const [cambios, setCambios] = useState({}) // id → { cantidad, costo, precio }
  const [quitar, setQuitar] = useState(() => new Set())
  const [nuevas, setNuevas] = useState([])   // { clave, producto | nuevoNombre, cantidad, costo, precio }
  const [motivo, setMotivo] = useState('')
  const [error, setError] = useState('')
  const [guardando, setGuardando] = useState(false)
  const refBuscador = useRef(null)

  useEffect(() => {
    supabase.from('proveedores').select('id, codigo, nombre, nit, telefono').eq('activo', true)
      .then(({ data }) => setProveedores((data || []).map((p) => ({ ...p, _texto: prepararTexto(p.codigo, p.nombre, p.nit, p.telefono) }))))
  }, [])
  const resultadosProv = useMemo(() => buscar(proveedores, provTexto, (p) => p._texto, { nombre: (p) => p.nombre, limite: 8 }), [proveedores, provTexto])

  const val = (d, campo) => cambios[d.id]?.[campo] ?? (campo === 'cantidad' ? String(Number(d.cantidad)) : campo === 'costo' ? String(Number(d.costo_unitario)) : String(d.pventa))
  const poner = (id, campo, v) => setCambios((x) => ({ ...x, [id]: { ...x[id], [campo]: v } }))
  const alternarQuitar = (id) => setQuitar((q) => { const n = new Set(q); n.has(id) ? n.delete(id) : n.add(id); return n })
  const agregar = (p) => setNuevas((x) => [...x, { clave: Math.random(), producto: p, cantidad: '', costo: '', precio: String(p.precio_venta ?? '') }])
  const crear = (nombre) => setNuevas((x) => [...x, { clave: Math.random(), nuevoNombre: nombre, cantidad: '', costo: '', precio: '' }])
  const ponerNueva = (clave, campo, v) => setNuevas((x) => x.map((n) => (n.clave === clave ? { ...n, [campo]: v } : n)))

  // Resumen de lo que va a cambiar
  const resumen = []
  const lineasPayload = []
  for (const d of lineas) {
    if (quitar.has(d.id)) { resumen.push(`🗑️ Quitar ${d.productos?.nombre} (${fmtCant(d.cantidad)} u.)`); continue }
    const cant = numero(val(d, 'cantidad'))
    const costo = numero(val(d, 'costo'))
    const precio = numero(val(d, 'precio'))
    const ent = { id: d.id }
    const partes = []
    if (cant !== Number(d.cantidad)) { ent.cantidad = cant; partes.push(`cantidad ${fmtCant(d.cantidad)} → ${fmtCant(cant)}`) }
    if (costo !== Number(d.costo_unitario)) { ent.costo = costo; partes.push(`costo ${dinero(d.costo_unitario, m)} → ${dinero(costo, m)}`) }
    if (precio !== d.pventa && val(d, 'precio') !== '') { ent.precio_venta = precio; partes.push(`precio ${dinero(d.pventa, m)} → ${dinero(precio, m)}`) }
    if (partes.length) { lineasPayload.push(ent); resumen.push(`✏️ ${d.productos?.nombre}: ${partes.join(', ')}`) }
  }
  const agregarPayload = nuevas.map((n) => ({
    ...(n.producto ? { producto_id: n.producto.id } : { producto: { nombre: n.nuevoNombre } }),
    cantidad: numero(n.cantidad), costo: numero(n.costo), precio_venta: n.precio === '' ? null : numero(n.precio),
  }))
  nuevas.forEach((n, i) => resumen.push(`➕ Agregar ${n.producto?.nombre || n.nuevoNombre} (${fmtCant(agregarPayload[i].cantidad)} u. a ${dinero(agregarPayload[i].costo, m)})`))
  const cabecera = {}
  if (doc.trim() !== (c.numero_documento || '')) { cabecera.numero_documento = doc; resumen.push(`Factura: ${c.numero_documento || '—'} → ${doc.trim() || '—'}`) }
  if (notas.trim() !== (c.notas || '')) { cabecera.notas = notas; resumen.push('Notas cambiadas') }
  const provNuevo = proveedor ? proveedor.id : provTexto.trim() ? `nuevo:${provTexto.trim()}` : null
  if (provNuevo !== (c.proveedor_id || null)) {
    if (proveedor) cabecera.proveedor_id = proveedor.id
    else if (provTexto.trim()) cabecera.proveedor_nombre = provTexto.trim()
    else cabecera.sin_proveedor = true
    resumen.push(`Proveedor: ${c.proveedores?.nombre || '—'} → ${proveedor?.nombre || provTexto.trim() || '—'}`)
  }
  const totalNuevo =
    lineas.filter((d) => !quitar.has(d.id)).reduce((a, d) => a + redondear(numero(val(d, 'cantidad')) * numero(val(d, 'costo')), 2), 0) +
    agregarPayload.reduce((a, n) => a + redondear(n.cantidad * n.costo, 2), 0)
  const invalido = agregarPayload.some((n) => !(n.cantidad > 0) || n.costo < 0) ||
    lineas.some((d) => !quitar.has(d.id) && !(numero(val(d, 'cantidad')) > 0))

  const guardar = async () => {
    setError('')
    setGuardando(true)
    try {
      const r = await rpc('editar_compra', {
        p: { id: c.id, motivo, ...cabecera, lineas: lineasPayload, quitar: [...quitar], agregar: agregarPayload },
      })
      onListo(r)
    } catch (e) {
      setError(e.message)
    } finally {
      setGuardando(false)
    }
  }

  const inp = 'w-24 rounded border px-2 py-1 text-right text-sm disabled:bg-gray-100 disabled:text-gray-400'
  return (
    <div className="space-y-4" data-editar-ingreso>
      <p className="rounded-lg border border-amber-200 bg-amber-50 px-3 py-2 text-sm text-amber-900">
        Corrigiendo el ingreso {c.folio}. Quedan {minutosRestantes} min. Los productos con 🔒 ya tienen ventas o movimientos posteriores y no se pueden cambiar ni quitar.
      </p>
      <div className="grid gap-3 md:grid-cols-3">
        <Campo etiqueta="Proveedor">
          {proveedor ? (
            <div className="flex items-center justify-between rounded-lg border-2 border-green-300 bg-green-50 px-3 py-1.5 text-sm">
              <span>{proveedor.nombre}</span>
              <button className="text-sm text-red-500" onClick={() => { setProveedor(null); setProvTexto('') }} title="Cambiar proveedor">✕</button>
            </div>
          ) : (
            <Autocompletar valor={provTexto} onCambio={setProvTexto} resultados={resultadosProv} onElegir={setProveedor}
              placeholder="Sin proveedor (escribe para elegir o crear)"
              renderItem={(p) => <div><Resaltar texto={p.nombre} q={provTexto} />{p.nit && <span className="text-xs text-gray-500"> · NIT {p.nit}</span>}</div>} />
          )}
        </Campo>
        <Campo etiqueta="No. de factura del proveedor"><Input value={doc} onChange={(e) => setDoc(e.target.value)} /></Campo>
        <Campo etiqueta="Notas"><Input value={notas} onChange={(e) => setNotas(e.target.value)} /></Campo>
      </div>

      <div className="overflow-x-auto rounded-xl border">
        <table className="w-full text-sm">
          <thead className="bg-gray-100">
            <tr>
              <th className={claseTh}>Producto</th>
              <th className={`${claseTh} text-right`}>Cantidad</th>
              <th className={`${claseTh} text-right`}>P. Compra</th>
              <th className={`${claseTh} text-right`}>P. Venta</th>
              <th className={`${claseTh} text-right`}>Total</th>
              <th className={claseTh}></th>
            </tr>
          </thead>
          <tbody>
            {lineas.map((d) => {
              const bloqueo = bloqueos[d.id]
              const fuera = quitar.has(d.id)
              return (
                <tr key={d.id} className={`border-b ${bloqueo ? 'bg-gray-50 text-gray-500' : ''} ${fuera ? 'bg-red-50 text-red-400 line-through' : ''}`} data-linea={d.id}>
                  <td className={claseTd}>
                    <span className="font-medium">{bloqueo && '🔒 '}{d.productos?.nombre}</span>
                    {bloqueo && <span className="block text-xs text-amber-700 no-underline">{bloqueo}</span>}
                  </td>
                  <td className={`${claseTd} text-right`}><input className={inp} inputMode="decimal" disabled={!!bloqueo || fuera} value={val(d, 'cantidad')} onChange={(e) => poner(d.id, 'cantidad', e.target.value)} /></td>
                  <td className={`${claseTd} text-right`}><input className={inp} inputMode="decimal" disabled={!!bloqueo || fuera} value={val(d, 'costo')} onChange={(e) => poner(d.id, 'costo', e.target.value)} /></td>
                  <td className={`${claseTd} text-right`}><input className={inp} inputMode="decimal" disabled={!!bloqueo || !puedePrecio || fuera} title={puedePrecio ? '' : 'Requiere el permiso de cambiar precios'} value={val(d, 'precio')} onChange={(e) => poner(d.id, 'precio', e.target.value)} /></td>
                  <td className={`${claseTd} text-right font-medium`}>{dinero(fuera ? 0 : numero(val(d, 'cantidad')) * numero(val(d, 'costo')), m)}</td>
                  <td className="px-2 py-2 text-right">
                    {!bloqueo && (
                      <button className={`rounded px-2 py-1 text-xs ${fuera ? 'bg-gray-100 text-gray-700' : 'bg-red-100 text-red-700 hover:bg-red-200'}`} onClick={() => alternarQuitar(d.id)}>
                        {fuera ? '↩ Deshacer' : '🗑️ Quitar'}
                      </button>
                    )}
                  </td>
                </tr>
              )
            })}
            {nuevas.map((n) => (
              <tr key={n.clave} className="border-b bg-green-50/50" data-linea-nueva>
                <td className={claseTd}><span className="font-medium">➕ {n.producto?.nombre || n.nuevoNombre}</span>{!n.producto && <span className="block text-xs text-green-700">Producto nuevo</span>}</td>
                <td className={`${claseTd} text-right`}><input className={inp} inputMode="decimal" autoFocus value={n.cantidad} onChange={(e) => ponerNueva(n.clave, 'cantidad', e.target.value)} /></td>
                <td className={`${claseTd} text-right`}><input className={inp} inputMode="decimal" value={n.costo} onChange={(e) => ponerNueva(n.clave, 'costo', e.target.value)} /></td>
                <td className={`${claseTd} text-right`}><input className={inp} inputMode="decimal" disabled={!!n.producto && !puedePrecio} value={n.precio} onChange={(e) => ponerNueva(n.clave, 'precio', e.target.value)} /></td>
                <td className={`${claseTd} text-right font-medium`}>{dinero(numero(n.cantidad) * numero(n.costo), m)}</td>
                <td className="px-2 py-2 text-right"><button className="rounded bg-gray-100 px-2 py-1 text-xs text-gray-700" onClick={() => setNuevas((x) => x.filter((y) => y.clave !== n.clave))}>✕</button></td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <div className="rounded-xl border bg-gray-50 p-3" data-agregar-linea>
        <p className="mb-1 text-xs font-medium text-gray-600">➕ Agregar un producto que faltó</p>
        <BuscadorProducto ref={refBuscador} onElegir={agregar} onCrear={crear} incluirInactivos />
      </div>

      <div className="grid gap-4 md:grid-cols-2">
        <div className="rounded-xl border bg-gray-50 p-3 text-sm" data-resumen-cambios>
          <p className="mb-1 font-semibold text-gray-700">Cambios ({resumen.length})</p>
          {resumen.length ? <ul className="list-inside list-disc space-y-0.5 text-gray-700">{resumen.map((r, i) => <li key={i}>{r}</li>)}</ul> : <p className="text-gray-400">Todavía no hay cambios.</p>}
          <p className="mt-2 border-t pt-2">Total: {dinero(c.total, m)} → <b>{dinero(totalNuevo, m)}</b></p>
        </div>
        <div className="space-y-3">
          <Campo etiqueta="Motivo de la corrección"><Input value={motivo} onChange={(e) => setMotivo(e.target.value)} placeholder="Ej.: error al digitar el costo" /></Campo>
          <Aviso>{error}</Aviso>
          <div className="flex justify-end gap-2">
            <Boton variante="secundario" onClick={onCancelar}>Cancelar</Boton>
            <Boton onClick={guardar} disabled={!resumen.length || !motivo.trim() || invalido || guardando}>{guardando ? 'Guardando…' : '💾 Guardar cambios'}</Boton>
          </div>
        </div>
      </div>
    </div>
  )
}

function AnularIngreso({ fila, onCerrar, onListo }) {
  const [motivo, setMotivo] = useState('')
  const [error, setError] = useState('')
  useEffect(() => { setMotivo(''); setError('') }, [fila])
  if (!fila) return null
  const ok = async () => {
    try {
      await rpc('anular_compra', { p_compra: fila.id, p_motivo: motivo })
      onListo()
    } catch (e) {
      setError(e.message)
    }
  }
  return (
    <Modal abierto titulo={`Anular ingreso ${fila.folio}`} onCerrar={onCerrar} ancho="max-w-sm">
      <div className="space-y-4">
        <p className="text-sm text-gray-600">Se retirará del inventario lo que entró con este ingreso. Si parte de esa mercadería ya se vendió, el sistema no lo permitirá.</p>
        <Campo etiqueta="Motivo"><Input value={motivo} onChange={(e) => setMotivo(e.target.value)} autoFocus /></Campo>
        <Aviso>{error}</Aviso>
        <div className="flex justify-end gap-2">
          <Boton variante="secundario" onClick={onCerrar}>Cancelar</Boton>
          <Boton variante="peligro" onClick={ok} disabled={!motivo.trim()}>Anular</Boton>
        </div>
      </div>
    </Modal>
  )
}

function AnularLinea({ datos, onCerrar, onListo }) {
  const s = useSesion()
  const [motivo, setMotivo] = useState('')
  const [error, setError] = useState('')
  const [enviando, setEnviando] = useState(false)
  useEffect(() => { setMotivo(''); setError('') }, [datos])
  if (!datos) return null
  const { fila, linea } = datos
  const ok = async () => {
    setEnviando(true)
    try {
      onListo(await rpc('anular_linea_compra', { p_detalle: linea.id, p_motivo: motivo }))
    } catch (e) {
      setError(e.message)
    } finally {
      setEnviando(false)
    }
  }
  return (
    <Modal abierto titulo={`Anular línea del ingreso ${fila.folio}`} onCerrar={onCerrar} ancho="max-w-sm">
      <div className="space-y-4">
        <div className="rounded-lg border bg-gray-50 p-3 text-sm">
          <p className="font-medium">{fmtCant(linea.cantidad)} × {linea.productos?.nombre}</p>
          <p className="text-gray-600">{dinero(linea.costo_unitario, s.moneda)} c/u = {dinero(linea.subtotal, s.moneda)}</p>
        </div>
        <p className="text-sm text-gray-600">
          Se retirará del inventario solo este producto y el total del ingreso se recalculará. Si esa mercadería ya se vendió, el sistema no lo permitirá. Si es la única línea, se anula el ingreso completo.
        </p>
        <Campo etiqueta="Motivo"><Input value={motivo} onChange={(e) => setMotivo(e.target.value)} autoFocus /></Campo>
        <Aviso>{error}</Aviso>
        <div className="flex justify-end gap-2">
          <Boton variante="secundario" onClick={onCerrar}>Cancelar</Boton>
          <Boton variante="peligro" onClick={ok} disabled={!motivo.trim() || enviando}>Anular línea</Boton>
        </div>
      </div>
    </Modal>
  )
}
