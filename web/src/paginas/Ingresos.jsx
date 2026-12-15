import { Fragment, useCallback, useEffect, useMemo, useRef, useState } from 'react'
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
  const [abierto, setAbierto] = useState(null)
  const [detalle, setDetalle] = useState({})
  const [anular, setAnular] = useState(null)
  const [anularLinea, setAnularLinea] = useState(null) // { fila, linea }

  const cargar = useCallback(async () => {
    const fin = new Date(`${f.fin}T00:00:00`)
    fin.setDate(fin.getDate() + 1)
    const { data } = await supabase
      .from('compras')
      .select('id, folio, fecha, total, estado, numero_documento, motivo_anulacion, proveedores(nombre), sucursales(nombre)')
      .gte('fecha', new Date(`${f.inicio}T00:00:00`).toISOString())
      .lt('fecha', fin.toISOString())
      .order('fecha', { ascending: false })
      .limit(300)
    setFilas(data || [])
  }, [f.inicio, f.fin])
  useEffect(() => { cargar() }, [cargar, recarga])

  const ver = async (id) => {
    if (abierto === id) return setAbierto(null)
    setAbierto(id)
    if (!detalle[id]) {
      const { data } = await supabase.from('compra_detalle').select('id, cantidad, costo_unitario, subtotal, precio_venta_nuevo, productos(nombre)').eq('compra_id', id)
      setDetalle((d) => ({ ...d, [id]: data || [] }))
    }
  }

  const visibles = f.texto.trim()
    ? filas.filter((x) => `${x.folio} ${x.proveedores?.nombre || ''} ${x.numero_documento || ''}`.toLowerCase().includes(f.texto.trim().toLowerCase()))
    : filas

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
        <p className="mt-3 text-sm text-gray-600">Mostrando {visibles.length} lotes</p>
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
              <th className={claseTh}>Total</th>
              <th className={claseTh}>Acciones</th>
            </tr>
          </thead>
          <tbody>
            {visibles.map((r) => (
              <Fragment key={r.id}>
                <tr className={`border-b hover:bg-gray-50 ${r.estado === 'ANULADA' ? 'text-gray-400' : ''}`}>
                  <td className={`${claseTd} font-medium`}>
                    <button className="hover:underline" onClick={() => ver(r.id)}>{abierto === r.id ? '▼' : '▶'} {r.folio}</button>
                    {r.estado === 'ANULADA' && <span className="ml-1 rounded bg-red-100 px-1 text-xs text-red-600" title={r.motivo_anulacion}>ANULADO</span>}
                  </td>
                  <td className={claseTd}>{fechaHora(r.fecha)}</td>
                  <td className={claseTd}>{r.proveedores?.nombre || '—'}</td>
                  <td className={claseTd}>{r.numero_documento || '—'}</td>
                  <td className={claseTd}>{r.sucursales?.nombre}</td>
                  <td className={`${claseTd} font-medium`}>{dinero(r.total, s.moneda)}</td>
                  <td className="px-4 py-2">
                    {r.estado !== 'ANULADA' && s.puede('compras.anular') && (
                      <button className="rounded bg-red-500 px-2 py-1 text-white hover:bg-red-600" onClick={() => setAnular(r)} title="Anular lote">🗑️</button>
                    )}
                  </td>
                </tr>
                {abierto === r.id && (
                  <tr className="bg-blue-50">
                    <td colSpan={7} className="px-8 py-2 text-sm">
                      {(detalle[r.id] || []).map((d, i) => (
                        <div key={i} className="flex justify-between border-b border-blue-100 py-1">
                          <span>{fmtCant(d.cantidad)} × {d.productos?.nombre}</span>
                          <span className="flex items-center gap-2">
                            {dinero(d.costo_unitario, s.moneda)} = {dinero(d.subtotal, s.moneda)}
                            {d.precio_venta_nuevo != null && <span className="text-amber-700">(nuevo precio {dinero(d.precio_venta_nuevo, s.moneda)})</span>}
                            {r.estado !== 'ANULADA' && s.puede('compras.anular') && (
                              <button className="rounded bg-red-100 px-1.5 py-0.5 text-xs text-red-700 hover:bg-red-200" title="Anular solo esta línea" onClick={() => setAnularLinea({ fila: r, linea: d })}>🗑️</button>
                            )}
                          </span>
                        </div>
                      ))}
                    </td>
                  </tr>
                )}
              </Fragment>
            ))}
            {!visibles.length && <tr><td colSpan={7} className="py-6 text-center text-gray-500">No hay ingresos en este rango de fechas</td></tr>}
          </tbody>
        </Tabla>
      </div>
      <AnularIngreso fila={anular} onCerrar={() => setAnular(null)} onListo={() => { setAnular(null); onCambio() }} />
      <AnularLinea
        datos={anularLinea}
        onCerrar={() => setAnularLinea(null)}
        onListo={(r) => {
          const id = anularLinea.fila.id
          setAnularLinea(null)
          setDetalle((x) => ({ ...x, [id]: undefined }))
          if (abierto === id && !r.ingreso_anulado) {
            supabase.from('compra_detalle').select('id, cantidad, costo_unitario, subtotal, precio_venta_nuevo, productos(nombre)').eq('compra_id', id)
              .then(({ data }) => setDetalle((x) => ({ ...x, [id]: data || [] })))
          }
          avisar(r.ingreso_anulado ? `Era la última línea: el ingreso ${r.folio} quedó anulado` : `Línea de ${r.producto} anulada. Nuevo total de ${r.folio}: ${dinero(r.total, s.moneda)}`)
          cargar()
          onCambio()
        }}
      />
    </Seccion>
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
