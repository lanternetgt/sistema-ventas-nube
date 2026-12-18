import { Fragment, useCallback, useEffect, useMemo, useState } from 'react'
import { useSesion } from '../lib/sesion'
import { useCatalogo } from '../lib/catalogo'
import { rpc } from '../lib/supabase'
import { buscar } from '../lib/busqueda'
import { cantidad as fmtCant, dinero, fecha, fechaHora, numero } from '../lib/formato'
import { Aviso, Boton, Campo, Input, Modal, Select, Tarjeta } from '../componentes/ui'
import Tabla from '../componentes/Tabla'

const TIPOS = {
  INICIAL: 'Inventario inicial', COMPRA: 'Ingreso', ANULA_COMPRA: 'Anulación de ingreso', CORRIGE_COMPRA: 'Corrección de ingreso', VENTA: 'Venta',
  ANULA_VENTA: 'Anulación de venta', DEVOLUCION: 'Devolución', AJUSTE: 'Ajuste', TRASLADO_SALIDA: 'Traslado (salida)',
  TRASLADO_ENTRADA: 'Traslado (entrada)',
}

const PREF = 'inventario_pref'
function leerPref() {
  try {
    const p = JSON.parse(localStorage.getItem(PREF) || '{}')
    return { ocultarSinStock: Boolean(p.ocultarSinStock), soloBajo: Boolean(p.soloBajo) }
  } catch {
    return { ocultarSinStock: false, soloBajo: false }
  }
}

// Interruptor del sistema anterior (toggle-switch)
function Interruptor({ activo, onCambio }) {
  return (
    <button type="button" onClick={() => onCambio(!activo)} className="flex items-center gap-3">
      <span className={`relative inline-block h-[30px] w-[60px] rounded-full transition ${activo ? 'bg-blue-500' : 'bg-gray-300'}`}>
        <span className={`absolute bottom-1 left-1 h-[22px] w-[22px] rounded-full bg-white transition ${activo ? 'translate-x-[30px]' : ''}`} />
      </span>
      <span className="font-medium text-gray-700">{activo ? 'Activado' : 'Desactivado'}</span>
    </button>
  )
}

const POR_PAGINA = 200

export default function Inventario() {
  const s = useSesion()
  const cat = useCatalogo()
  const m = s.moneda
  const verCostos = s.puede('inventario.ver_costos')
  const puedeMinimo = s.puede('inventario.ajustar') || s.puede('config.editar')
  const general = Number(s.negocio?.stock_minimo_general ?? 5)
  const [q, setQ] = useState('')
  const [pref, setPrefState] = useState(leerPref)
  const [config, setConfig] = useState(false)
  const [costos, setCostos] = useState({})
  const [errorCostos, setErrorCostos] = useState('')
  const [abiertos, setAbiertos] = useState(() => new Set())
  const [limite, setLimite] = useState(POR_PAGINA)
  const [ordenado, setOrdenado] = useState(false) // con orden por columna se muestran todos, para ordenar la lista completa
  const [kardex, setKardex] = useState(null)
  const [ajuste, setAjuste] = useState(null)
  const [traslado, setTraslado] = useState(null)
  const [minimo, setMinimo] = useState(null)
  const [verif, setVerif] = useState(null)

  const setPref = (n) => {
    localStorage.setItem(PREF, JSON.stringify(n))
    setPrefState(n)
  }
  const cargarCostos = useCallback(async () => {
    if (!verCostos) return
    try {
      const r = await rpc('costos_inventario', { p_sucursal: s.sucursalId })
      setCostos(Object.fromEntries(r.map((x) => [x.producto_id, Number(x.inversion || 0)])))
      setErrorCostos('')
    } catch (e) {
      setCostos({})
      setErrorCostos(e.message)
    }
  }, [verCostos, s.sucursalId])
  useEffect(() => {
    cargarCostos()
  }, [cargarCostos, cat.stock])
  useEffect(() => setLimite(POR_PAGINA), [q, pref])

  // Bajo stock: por debajo del mínimo propio del producto o, si no tiene, del umbral general
  const minimoDe = (p) => (Number(p.stock_minimo) > 0 ? Number(p.stock_minimo) : general)

  const filas = useMemo(() => {
    let base = cat.productosActivos.map((p) => {
      const stock = Number(cat.stock[p.id] ?? 0)
      const min = Number(p.stock_minimo) > 0 ? Number(p.stock_minimo) : general
      return { ...p, stock, min, propio: Number(p.stock_minimo) > 0, bajo: stock < min, inversion: costos[p.id] || 0 }
    })
    if (pref.ocultarSinStock) base = base.filter((p) => p.stock > 0)
    if (pref.soloBajo) base = base.filter((p) => p.bajo)
    if (q.trim()) return buscar(base, q, (p) => p._texto, { limite: 100000, exactos: (p) => [p.codigo, p.codigo_barras], nombre: (p) => p.nombre })
    return base.sort((a, b) => a.nombre.localeCompare(b.nombre))
  }, [cat.productosActivos, cat.stock, q, pref, costos, general])

  const totalInversion = filas.reduce((a, p) => a + p.inversion, 0)
  const nBajo = filas.filter((p) => p.bajo).length
  const alternar = (id) =>
    setAbiertos((a) => {
      const n = new Set(a)
      n.has(id) ? n.delete(id) : n.add(id)
      return n
    })
  const columnas = 9 + (verCostos ? 1 : 0)

  return (
    <div className="space-y-6">
      {config && (
        <ConfigInventario
          general={general}
          puedeMinimo={puedeMinimo}
          pref={pref}
          setPref={setPref}
          onCerrar={() => setConfig(false)}
        />
      )}

      <Tarjeta
        titulo={`Inventario en Bodega${s.sucursales.length > 1 ? ` — ${s.sucursal?.nombre || ''}` : ''}`}
        acciones={
          <div className="flex flex-wrap gap-2">
            <button onClick={() => setConfig(!config)} className="relative flex items-center gap-2 rounded-lg bg-gray-100 px-4 py-2 transition-colors hover:bg-gray-200">
              <span>⚙️</span>
              <span>Configurar</span>
              {(pref.ocultarSinStock || pref.soloBajo) && <span className="absolute -right-1 -top-1 h-3 w-3 rounded-full bg-blue-500" />}
            </button>
            <Input className="!w-64" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Buscar producto..." />
            <Boton variante="secundario" title="Comprueba que el stock coincida con el kardex" onClick={async () => setVerif(await rpc('verificar_stock'))}>
              Verificar
            </Boton>
            <Boton variante="secundario" title="Actualizar" onClick={() => { cat.refrescarTodo(); cargarCostos() }}>↻</Boton>
          </div>
        }
      >
        {errorCostos && <div className="mb-3"><Aviso tipo="alerta">No se pudo calcular la inversión: {errorCostos}</Aviso></div>}
        {verif && (
          <div className="mb-3">
            {verif.length === 0 ? (
              <Aviso tipo="ok">✔ El stock coincide con el kardex en todos los productos.</Aviso>
            ) : (
              <Aviso>Hay {verif.length} diferencias: {verif.map((v) => `${v.producto} (${v.sucursal}: ${v.diferencia})`).join(', ')}</Aviso>
            )}
          </div>
        )}

        {filas.length > 0 ? (
          <div className="overflow-x-auto">
            <Tabla className="w-full" exportar="Inventario" prepararExportacion={() => { const antes = ordenado; setOrdenado(true); return () => setOrdenado(antes) }} alOrdenar={(c, dir) => setOrdenado(dir !== 0)}>
              <thead className="bg-gray-100">
                <tr>
                  <th className="px-4 py-3 text-left">Código</th>
                  <th className="px-4 py-3 text-left">Producto</th>
                  <th className="px-4 py-3 text-left">Marca</th>
                  <th className="px-4 py-3 text-left">Stock</th>
                  <th className="px-4 py-3 text-left">Mínimo</th>
                  {verCostos && <th className="px-4 py-3 text-left">Inversión</th>}
                  <th className="px-4 py-3 text-left">P. Venta</th>
                  <th className="px-4 py-3 text-left">Estado</th>
                  <th className="px-4 py-3 text-left">Acciones</th>
                  <th className="px-4 py-3 text-left">Detalle</th>
                </tr>
              </thead>
              <tbody>
                {(ordenado ? filas : filas.slice(0, limite)).map((p) => (
                  <Fragment key={p.id}>
                    <tr className={`border-b transition hover:bg-gray-50 ${p.bajo ? 'border-l-4 border-l-red-400 bg-red-100/70 hover:!bg-red-100' : ''}`}>
                      <td className="px-4 py-3 font-medium">{p.codigo}</td>
                      <td className="px-4 py-3 font-medium">{p.nombre}</td>
                      <td className="px-4 py-3">{p.marca || 'N/A'}</td>
                      <td className={`px-4 py-3 font-semibold ${p.stock < 0 ? 'text-red-600' : 'text-blue-600'}`}>{fmtCant(p.stock)}</td>
                      <td className="px-4 py-3 text-sm">
                        <button
                          disabled={!s.puede('inventario.ajustar') && !s.puede('productos.editar')}
                          onClick={() => setMinimo(p)}
                          title={p.propio ? 'Mínimo propio de este producto' : 'Usa el umbral general'}
                          className="rounded px-1 hover:bg-blue-50 disabled:hover:bg-transparent"
                        >
                          {fmtCant(p.min)} {!p.propio && <span className="text-xs text-gray-400">(general)</span>}
                        </button>
                      </td>
                      {verCostos && <td className="px-4 py-3 text-blue-600">{dinero(p.inversion, m)}</td>}
                      <td className="px-4 py-3 text-green-600">{dinero(p.precio_venta, m)}</td>
                      <td className="px-4 py-3">
                        {p.bajo && (
                          <span className="inline-flex items-center gap-1 whitespace-nowrap rounded-full bg-gradient-to-br from-red-400 to-red-500 px-2.5 py-1 text-xs font-semibold text-white shadow-sm">
                            ⚠️ {p.stock <= 0 ? 'Sin Stock' : 'Bajo Stock'}
                          </span>
                        )}
                      </td>
                      <td className="whitespace-nowrap px-4 py-3">
                        <Boton variante="texto" onClick={() => setKardex(p)}>Kardex</Boton>
                        {s.puede('inventario.ajustar') && <Boton variante="texto" onClick={() => setAjuste(p)}>Ajustar</Boton>}
                        {s.puede('inventario.trasladar') && s.sucursales.length > 1 && <Boton variante="texto" onClick={() => setTraslado(p)}>Trasladar</Boton>}
                      </td>
                      <td className="px-4 py-3">
                        <button onClick={() => alternar(p.id)} className="text-blue-500 hover:text-blue-700">{abiertos.has(p.id) ? '▲' : '▼'}</button>
                      </td>
                    </tr>
                    {abiertos.has(p.id) && (
                      <tr>
                        <td colSpan={columnas} className="bg-gray-50 p-4">
                          <Lotes producto={p} verCostos={verCostos} />
                        </td>
                      </tr>
                    )}
                  </Fragment>
                ))}
              </tbody>
            </Tabla>
            {!ordenado && filas.length > limite && (
              <div className="mt-4 text-center">
                <Boton variante="secundario" onClick={() => setLimite(limite + POR_PAGINA)}>
                  Mostrar más ({filas.length - limite} restantes)
                </Boton>
              </div>
            )}
          </div>
        ) : (
          <div className="py-10 text-center text-gray-500">
            {pref.soloBajo ? '📉 No hay productos con bajo stock' : pref.ocultarSinStock ? '📭 No hay productos con stock disponible' : '📦 No hay productos en inventario'}
          </div>
        )}

        <div className={`mt-8 grid grid-cols-1 gap-4 ${verCostos ? 'md:grid-cols-4' : 'md:grid-cols-3'}`}>
          <div className="rounded-xl bg-blue-500 p-6 text-white">
            <p className="text-blue-100">Productos mostrados</p>
            <h2 className="text-3xl font-bold">{filas.length}</h2>
          </div>
          {verCostos && (
            <div className="rounded-xl bg-purple-500 p-6 text-white">
              <p className="text-purple-100">Inversión total</p>
              <h2 className="text-3xl font-bold">{dinero(totalInversion, m)}</h2>
            </div>
          )}
          <button className="rounded-xl bg-orange-500 p-6 text-left text-white hover:bg-orange-600" title="Ver solo los de bajo stock" onClick={() => setPref({ ...pref, soloBajo: !pref.soloBajo })}>
            <p className="text-orange-100">Bajo stock</p>
            <h2 className="text-3xl font-bold">{nBajo}</h2>
          </button>
          <div className="rounded-xl bg-gray-500 p-6 text-white">
            <p className="text-gray-100">Umbral general</p>
            <h2 className="text-3xl font-bold">{fmtCant(general)}</h2>
          </div>
        </div>
      </Tarjeta>

      <Kardex producto={kardex} onCerrar={() => setKardex(null)} />
      <Ajuste producto={ajuste} onCerrar={() => setAjuste(null)} />
      <Traslado producto={traslado} onCerrar={() => setTraslado(null)} />
      <MinimoProducto producto={minimo} general={general} onCerrar={() => setMinimo(null)} />
    </div>
  )
}

function ConfigInventario({ general, puedeMinimo, pref, setPref, onCerrar }) {
  const s = useSesion()
  const [valor, setValor] = useState(String(general))
  const [estado, setEstado] = useState('')
  useEffect(() => setValor(String(general)), [general])
  const guardar = async () => {
    const n = numero(valor)
    if (!(n >= 0)) return setEstado('Escribe un número válido')
    try {
      await rpc('configurar_stock_minimo', { p_general: n })
      await s.recargar()
      setEstado('ok')
    } catch (e) {
      setEstado(e.message)
    }
  }
  return (
    <div className="rounded-2xl bg-white p-6 shadow-lg">
      <div className="mb-4 flex items-center justify-between">
        <h3 className="text-xl font-bold text-gray-800">Configuración de Inventario</h3>
        <button onClick={onCerrar} className="text-gray-500 hover:text-gray-700">✕</button>
      </div>
      <div className="space-y-6">
        <div className="flex flex-wrap items-center justify-between gap-4">
          <div>
            <label className="font-medium text-gray-700">Umbral mínimo de stock para alertas:</label>
            <p className="mt-1 text-sm text-gray-500">Los productos con stock por debajo de este valor se mostrarán como "Bajo Stock".</p>
            <p className="mt-1 text-xs text-gray-400">
              Se aplica a todo el negocio. Si un producto tiene su propio mínimo (columna Mínimo), se usa ese. Puedes usar decimales (ej: 0.5, 1.25).
            </p>
          </div>
          <div className="flex items-center gap-3">
            <input
              type="number"
              step="0.01"
              min="0"
              value={valor}
              disabled={!puedeMinimo}
              onChange={(e) => { setValor(e.target.value); setEstado('') }}
              onKeyDown={(e) => e.key === 'Enter' && guardar()}
              className="w-24 rounded-lg border px-3 py-2 text-center disabled:bg-gray-100"
            />
            <span className="whitespace-nowrap text-gray-500">unidades</span>
            {puedeMinimo && (
              <Boton onClick={guardar} disabled={numero(valor) === general}>
                Guardar
              </Boton>
            )}
          </div>
        </div>
        {estado === 'ok' ? <Aviso tipo="ok">Umbral guardado para todos los usuarios del negocio.</Aviso> : <Aviso>{estado}</Aviso>}
        {!puedeMinimo && <p className="text-xs text-gray-500">Solo un usuario con permiso de ajustar inventario puede cambiar el umbral.</p>}

        <div className="flex flex-wrap items-center justify-between gap-4 border-t pt-4">
          <div>
            <label className="font-medium text-gray-700">Ocultar productos sin stock</label>
            <p className="mt-1 text-sm text-gray-500">Cuando está activado, no se mostrarán productos con stock 0 o negativo</p>
          </div>
          <Interruptor activo={pref.ocultarSinStock} onCambio={(v) => setPref({ ...pref, ocultarSinStock: v })} />
        </div>
        <div className="flex flex-wrap items-center justify-between gap-4 border-t pt-4">
          <div>
            <label className="font-medium text-gray-700">Mostrar solo productos con bajo stock</label>
            <p className="mt-1 text-sm text-gray-500">Cuando está activado, solo se mostrarán productos con stock por debajo del mínimo</p>
          </div>
          <Interruptor activo={pref.soloBajo} onCambio={(v) => setPref({ ...pref, soloBajo: v })} />
        </div>
      </div>
    </div>
  )
}

// "Lotes disponibles": de qué ingresos viene la existencia actual (PEPS)
function Lotes({ producto, verCostos }) {
  const s = useSesion()
  const [lotes, setLotes] = useState(null)
  const [error, setError] = useState('')
  useEffect(() => {
    let vivo = true
    rpc('lotes_disponibles', { p_producto: producto.id, p_sucursal: s.sucursalId })
      .then((r) => vivo && setLotes(r))
      .catch((e) => vivo && (setError(e.message), setLotes([])))
    return () => {
      vivo = false
    }
  }, [producto.id, producto.stock, s.sucursalId])
  return (
    <div>
      <h4 className="mb-3 font-medium">Lotes disponibles</h4>
      <Aviso>{error}</Aviso>
      {!lotes ? (
        <p className="text-sm text-gray-500">Cargando…</p>
      ) : lotes.length === 0 ? (
        <p className="mt-2 text-sm text-gray-500">Sin stock disponible en este producto</p>
      ) : (
        <Tabla className="w-full rounded-lg border border-gray-300 bg-white">
          <thead className="bg-gray-200">
            <tr>
              <th className="px-4 py-2 text-left text-sm">Fecha</th>
              <th className="px-4 py-2 text-left text-sm">Ingreso</th>
              <th className="px-4 py-2 text-left text-sm">Proveedor</th>
              <th className="px-4 py-2 text-left text-sm">Marca</th>
              <th className="px-4 py-2 text-left text-sm">Ingresado</th>
              {verCostos && <th className="px-4 py-2 text-left text-sm">P. Compra</th>}
              <th className="px-4 py-2 text-left text-sm">Stock</th>
              {verCostos && <th className="px-4 py-2 text-left text-sm">Inversión</th>}
            </tr>
          </thead>
          <tbody>
            {lotes.map((l, i) => (
              <tr key={i} className="border-b hover:bg-gray-100">
                <td className="px-4 py-2 text-sm">{l.fecha ? fecha(l.fecha) : '—'}</td>
                <td className="px-4 py-2 text-sm">{l.documento}</td>
                <td className="px-4 py-2 text-sm font-medium">{l.proveedor || 'N/A'}</td>
                <td className="px-4 py-2 text-sm">{producto.marca || 'N/A'}</td>
                <td className="px-4 py-2 text-sm">{l.cantidad_ingresada == null ? '—' : fmtCant(l.cantidad_ingresada)}</td>
                {verCostos && <td className="px-4 py-2 text-sm">{dinero(l.costo_unitario, s.moneda)}</td>}
                <td className="px-4 py-2 text-sm font-semibold">{fmtCant(l.restante)}</td>
                {verCostos && <td className="px-4 py-2 text-sm text-blue-600">{dinero(l.inversion, s.moneda)}</td>}
              </tr>
            ))}
          </tbody>
        </Tabla>
      )}
      <p className="mt-2 text-xs text-gray-400">Se asume que sale primero lo que entró primero (PEPS), igual que en el sistema anterior.</p>
    </div>
  )
}

function MinimoProducto({ producto, general, onCerrar }) {
  const cat = useCatalogo()
  const [valor, setValor] = useState('')
  const [error, setError] = useState('')
  useEffect(() => {
    setValor(producto && producto.propio ? String(producto.min) : '')
    setError('')
  }, [producto])
  if (!producto) return null
  const guardar = async (v) => {
    try {
      await rpc('definir_stock_minimo', { p_producto: producto.id, p_minimo: v })
      await cat.refrescarTodo()
      onCerrar()
    } catch (e) {
      setError(e.message)
    }
  }
  return (
    <Modal abierto titulo={`Stock mínimo — ${producto.nombre}`} onCerrar={onCerrar} ancho="max-w-sm">
      <div className="space-y-3">
        <p className="text-sm text-gray-600">
          Stock actual: <b>{fmtCant(producto.stock)}</b>. Umbral general del negocio: <b>{fmtCant(general)}</b>.
        </p>
        <Campo etiqueta="Mínimo propio de este producto" ayuda="Déjalo vacío o en 0 para usar el umbral general.">
          <Input type="number" min="0" step="any" value={valor} onChange={(e) => setValor(e.target.value)} autoFocus onKeyDown={(e) => e.key === 'Enter' && guardar(numero(valor) || 0)} />
        </Campo>
        <Aviso>{error}</Aviso>
        <div className="flex justify-end gap-2">
          {producto.propio && <Boton variante="secundario" onClick={() => guardar(0)}>Usar el general</Boton>}
          <Boton onClick={() => guardar(numero(valor) || 0)}>Guardar</Boton>
        </div>
      </div>
    </Modal>
  )
}

function Kardex({ producto, onCerrar }) {
  const s = useSesion()
  const [filas, setFilas] = useState(null)
  const [todas, setTodas] = useState(false)
  useEffect(() => {
    if (!producto) return
    let vigente = true
    setFilas(null)
    rpc('kardex', { p_producto: producto.id, p_sucursal: todas ? null : s.sucursalId })
      .then((r) => vigente && setFilas(r))
      .catch(() => vigente && setFilas([]))
    return () => { vigente = false }
  }, [producto, todas, s.sucursalId])
  if (!producto) return null
  return (
    <Modal abierto titulo={`Kardex — ${producto.nombre}`} onCerrar={onCerrar} ancho="max-w-4xl">
      <label className="mb-2 flex items-center gap-2 text-sm">
        <input type="checkbox" checked={todas} onChange={(e) => setTodas(e.target.checked)} /> Todas las sucursales
      </label>
      {!filas ? (
        <p className="text-gray-500">Cargando…</p>
      ) : (
        <div className="max-h-[60vh] overflow-y-auto">
          <Tabla className="w-full text-sm" exportar="Kardex">
            <thead className="sticky top-0 bg-white text-left text-xs uppercase text-gray-500">
              <tr>
                <th className="py-2">Fecha</th>
                {todas && <th>Sucursal</th>}
                <th>Movimiento</th>
                <th>Doc.</th>
                <th className="text-right">Cantidad</th>
                <th className="text-right">Saldo</th>
                <th>Usuario / motivo</th>
              </tr>
            </thead>
            <tbody>
              {filas.map((f) => (
                <tr key={f.id} className="border-t">
                  <td className="py-1.5 whitespace-nowrap">{fechaHora(f.fecha)}</td>
                  {todas && <td>{f.sucursal}</td>}
                  <td>{TIPOS[f.tipo] || f.tipo}</td>
                  <td>{f.folio}</td>
                  <td className={`text-right font-medium ${f.cantidad < 0 ? 'text-red-600' : 'text-green-700'}`}>{f.cantidad > 0 ? '+' : ''}{fmtCant(f.cantidad)}</td>
                  <td className="text-right">{fmtCant(f.saldo)}</td>
                  <td className="text-gray-500">{f.usuario}{f.motivo ? ` — ${f.motivo}` : ''}</td>
                </tr>
              ))}
            </tbody>
          </Tabla>
        </div>
      )}
    </Modal>
  )
}

function Ajuste({ producto, onCerrar }) {
  const s = useSesion()
  const cat = useCatalogo()
  const [contado, setContado] = useState('')
  const [motivo, setMotivo] = useState('')
  const [error, setError] = useState('')
  if (!producto) return null
  const actual = cat.stock[producto.id] ?? 0
  const dif = contado === '' ? 0 : numero(contado) - actual
  const ok = async () => {
    try {
      await rpc('ajustar_stock', { p_sucursal: s.sucursalId, p_producto: producto.id, p_cantidad_contada: numero(contado), p_motivo: motivo })
      await cat.refrescarStock()
      setContado(''); setMotivo(''); setError('')
      onCerrar()
    } catch (e) {
      setError(e.message)
    }
  }
  return (
    <Modal abierto titulo={`Ajustar existencia — ${producto.nombre}`} onCerrar={onCerrar} ancho="max-w-sm">
      <div className="space-y-3">
        <p className="text-sm">Stock en sistema: <b>{fmtCant(actual)}</b></p>
        <Campo etiqueta="Cantidad contada físicamente"><Input inputMode="decimal" value={contado} onChange={(e) => setContado(e.target.value)} autoFocus /></Campo>
        {contado !== '' && <p className={`text-sm ${dif < 0 ? 'text-red-600' : 'text-green-700'}`}>Diferencia: {dif > 0 ? '+' : ''}{fmtCant(dif)}</p>}
        <Campo etiqueta="Motivo"><Input value={motivo} onChange={(e) => setMotivo(e.target.value)} placeholder="Conteo físico, merma, producto dañado…" /></Campo>
        <Aviso>{error}</Aviso>
        <div className="flex justify-end gap-2">
          <Boton variante="secundario" onClick={onCerrar}>Cancelar</Boton>
          <Boton onClick={ok} disabled={contado === '' || !motivo.trim() || dif === 0}>Registrar ajuste</Boton>
        </div>
      </div>
    </Modal>
  )
}

function Traslado({ producto, onCerrar }) {
  const s = useSesion()
  const cat = useCatalogo()
  const [destino, setDestino] = useState('')
  const [cant, setCant] = useState('')
  const [error, setError] = useState('')
  if (!producto) return null
  const ok = async () => {
    try {
      const r = await rpc('registrar_traslado', {
        p_origen: s.sucursalId, p_destino: destino,
        p_items: [{ producto_id: producto.id, cantidad: numero(cant) }],
      })
      await cat.refrescarStock()
      alert(`Traslado ${r.folio} registrado.`)
      setCant(''); setDestino(''); setError('')
      onCerrar()
    } catch (e) {
      setError(e.message)
    }
  }
  return (
    <Modal abierto titulo={`Trasladar — ${producto.nombre}`} onCerrar={onCerrar} ancho="max-w-sm">
      <div className="space-y-3">
        <p className="text-sm">Desde <b>{s.sucursal?.nombre}</b> (stock {fmtCant(cat.stock[producto.id] ?? 0)})</p>
        <Campo etiqueta="Hacia">
          <Select value={destino} onChange={(e) => setDestino(e.target.value)}>
            <option value="">Selecciona…</option>
            {s.sucursales.filter((x) => x.id !== s.sucursalId).map((x) => <option key={x.id} value={x.id}>{x.nombre}</option>)}
          </Select>
        </Campo>
        <Campo etiqueta="Cantidad"><Input inputMode="decimal" value={cant} onChange={(e) => setCant(e.target.value)} /></Campo>
        <Aviso>{error}</Aviso>
        <div className="flex justify-end gap-2">
          <Boton variante="secundario" onClick={onCerrar}>Cancelar</Boton>
          <Boton onClick={ok} disabled={!destino || numero(cant) <= 0}>Trasladar</Boton>
        </div>
      </div>
    </Modal>
  )
}
