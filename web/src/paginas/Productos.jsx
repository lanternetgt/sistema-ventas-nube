import { useEffect, useMemo, useState } from 'react'
import { useSesion } from '../lib/sesion'
import { useCatalogo } from '../lib/catalogo'
import { rpc, supabase, convertirError } from '../lib/supabase'
import { buscar } from '../lib/busqueda'
import { dinero, fechaHora, numero } from '../lib/formato'
import { Aviso, Boton, Campo, Input, Modal, Select, Tarjeta } from '../componentes/ui'
import Tabla from '../componentes/Tabla'

export default function Productos() {
  const s = useSesion()
  const cat = useCatalogo()
  const [q, setQ] = useState('')
  const [verInactivos, setVerInactivos] = useState(false)
  const [editar, setEditar] = useState(null)
  const [masivo, setMasivo] = useState(false)
  const [todos, setTodos] = useState(false) // al ordenar por columna se muestran todos

  const filas = useMemo(() => {
    const base = verInactivos ? cat.productos : cat.productosActivos
    if (q.trim()) return buscar(base, q, (p) => p._texto, { limite: 200, exactos: (p) => [p.codigo, p.codigo_barras], nombre: (p) => p.nombre })
    const orden = [...base].sort((a, b) => a.nombre.localeCompare(b.nombre))
    return todos ? orden : orden.slice(0, 300)
  }, [cat.productos, cat.productosActivos, q, verInactivos, todos])

  return (
    <div className="space-y-4">
      <Tarjeta
        titulo="Productos y precios"
        acciones={
          <div className="flex gap-2">
            {s.puede('productos.precios') && <Boton variante="secundario" onClick={() => setMasivo(true)}>Cambio masivo de precios</Boton>}
            <Boton onClick={() => setEditar({ id: null, codigo: '', nombre: '', marca: '', codigo_barras: '', precio_venta: '', precio_minimo: '', stock_minimo: '0', activo: true })}>
              + Nuevo producto
            </Boton>
          </div>
        }
      >
        <div className="mb-3 flex flex-wrap items-center gap-3">
          <Input className="max-w-md" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Buscar por nombre, código, marca o código de barras" />
          <label className="flex items-center gap-2 text-sm">
            <input type="checkbox" checked={verInactivos} onChange={(e) => setVerInactivos(e.target.checked)} /> Ver inactivos
          </label>
          <span className="text-sm text-gray-500">{cat.productosActivos.length} productos activos</span>
        </div>
        <div className="overflow-x-auto">
          <Tabla className="w-full text-sm" exportar="Productos" prepararExportacion={() => { const antes = todos; setTodos(true); return () => setTodos(antes) }} alOrdenar={(c, dir) => setTodos(dir !== 0)}>
            <thead className="bg-gray-100 text-left text-sm text-gray-600">
              <tr>
                <th className="py-2">Código</th>
                <th>Producto</th>
                <th>Marca</th>
                <th className="text-right">Precio</th>
                <th className="text-right">Mínimo</th>
                <th />
              </tr>
            </thead>
            <tbody>
              {filas.map((p) => (
                <tr key={p.id} className={`border-t ${p.activo ? '' : 'text-gray-400'}`}>
                  <td className="py-1.5 text-gray-500">{p.codigo}</td>
                  <td>{p.nombre}{!p.activo && ' (inactivo)'}</td>
                  <td className="text-gray-500">{p.marca}</td>
                  <td className="text-right font-medium">{dinero(p.precio_venta, s.moneda)}</td>
                  <td className="text-right text-gray-500">{p.precio_minimo != null ? dinero(p.precio_minimo, s.moneda) : '—'}</td>
                  <td className="text-right">
                    <Boton variante="texto" onClick={() => setEditar({ ...p, precio_venta: String(p.precio_venta), precio_minimo: p.precio_minimo ?? '', stock_minimo: String(p.stock_minimo ?? 0) })}>
                      Editar
                    </Boton>
                  </td>
                </tr>
              ))}
            </tbody>
          </Tabla>
        </div>
      </Tarjeta>
      <EditarProducto datos={editar} onCerrar={() => setEditar(null)} onListo={() => { setEditar(null); cat.sincronizar() }} />
      <CambioMasivo abierto={masivo} onCerrar={() => setMasivo(false)} onListo={() => { setMasivo(false); cat.sincronizar() }} />
    </div>
  )
}

function EditarProducto({ datos, onCerrar, onListo }) {
  const s = useSesion()
  const [f, setF] = useState(datos)
  const [error, setError] = useState('')
  const [historial, setHistorial] = useState([])
  const [costos, setCostos] = useState(null)
  useEffect(() => {
    setF(datos)
    setError('')
    setHistorial([])
    setCostos(null)
    if (datos?.id) {
      supabase.from('historial_precios').select('created_at, precio_anterior, precio_nuevo, motivo').eq('producto_id', datos.id).order('created_at', { ascending: false }).limit(10).then(({ data }) => setHistorial(data || []))
      supabase.from('productos').select('costo_promedio, ultimo_costo').eq('id', datos.id).single().then(({ data }) => setCostos(data))
    }
  }, [datos])
  if (!datos || !f) return null
  const c = (k) => (e) => setF({ ...f, [k]: e.target.type === 'checkbox' ? e.target.checked : e.target.value })
  const puedePrecio = s.puede('productos.precios') || !f.id

  const guardar = async () => {
    setError('')
    if (!f.nombre.trim()) return setError('Escribe el nombre')
    const fila = {
      nombre: f.nombre,
      marca: f.marca || null,
      codigo_barras: f.codigo_barras || null,
      precio_minimo: f.precio_minimo === '' ? null : numero(f.precio_minimo),
      stock_minimo: numero(f.stock_minimo),
      activo: f.activo,
    }
    if (puedePrecio) fila.precio_venta = numero(f.precio_venta)
    try {
      const r = f.id
        ? await supabase.from('productos').update(fila).eq('id', f.id)
        : await supabase.from('productos').insert({ ...fila, negocio_id: s.negocio.id, codigo: f.codigo || '' })
      if (r.error) throw convertirError(r.error)
      onListo()
    } catch (e) {
      setError(e.message)
    }
  }

  const margen = costos && numero(f.precio_venta) > 0 && Number(costos.costo_promedio) > 0 ? ((numero(f.precio_venta) - costos.costo_promedio) / numero(f.precio_venta)) * 100 : null

  return (
    <Modal abierto titulo={f.id ? `Editar ${f.codigo}` : 'Nuevo producto'} onCerrar={onCerrar}>
      <div className="space-y-3">
        <Campo etiqueta="Nombre" ayuda="Incluye la unidad cuando aplique: “Metro de cable calibre 18”, “Libra de clavo 3 pulg.”">
          <Input value={f.nombre} onChange={c('nombre')} autoFocus />
        </Campo>
        <div className="grid grid-cols-2 gap-3">
          <Campo etiqueta="Marca"><Input value={f.marca || ''} onChange={c('marca')} /></Campo>
          <Campo etiqueta="Código de barras"><Input value={f.codigo_barras || ''} onChange={c('codigo_barras')} /></Campo>
          {!f.id && <Campo etiqueta="Código (vacío = automático)"><Input value={f.codigo} onChange={c('codigo')} /></Campo>}
          <Campo etiqueta="Precio de venta"><Input inputMode="decimal" value={f.precio_venta} onChange={c('precio_venta')} disabled={!puedePrecio} /></Campo>
          <Campo etiqueta="Precio mínimo" ayuda="Vender por debajo pide autorización"><Input inputMode="decimal" value={f.precio_minimo} onChange={c('precio_minimo')} placeholder="Sin mínimo" /></Campo>
          <Campo etiqueta="Stock mínimo" ayuda="Para alertas de reabastecer"><Input inputMode="decimal" value={f.stock_minimo} onChange={c('stock_minimo')} /></Campo>
        </div>
        {costos && (
          <p className="text-sm text-gray-600">
            Costo promedio {dinero(costos.costo_promedio, s.moneda)} · Último costo {dinero(costos.ultimo_costo, s.moneda)}
            {margen != null && <> · Margen <b className={margen < 0 ? 'text-red-600' : ''}>{margen.toFixed(1)}%</b></>}
          </p>
        )}
        <label className="flex items-center gap-2 text-sm"><input type="checkbox" checked={f.activo} onChange={c('activo')} /> Activo (visible al vender)</label>
        {historial.length > 0 && (
          <details className="text-sm">
            <summary className="cursor-pointer text-gray-500">Historial de precios</summary>
            <ul className="mt-1 space-y-0.5 text-gray-600">
              {historial.map((h, i) => (
                <li key={i}>{fechaHora(h.created_at)}: {dinero(h.precio_anterior, s.moneda)} → <b>{dinero(h.precio_nuevo, s.moneda)}</b> <span className="text-xs">({h.motivo})</span></li>
              ))}
            </ul>
          </details>
        )}
        <Aviso>{error}</Aviso>
        <div className="flex justify-end gap-2">
          <Boton variante="secundario" onClick={onCerrar}>Cancelar</Boton>
          <Boton onClick={guardar}>Guardar</Boton>
        </div>
      </div>
    </Modal>
  )
}

function CambioMasivo({ abierto, onCerrar, onListo }) {
  const s = useSesion()
  const [modo, setModo] = useState('porcentaje')
  const [valor, setValor] = useState('')
  const [marca, setMarca] = useState('')
  const [redondeo, setRedondeo] = useState('0')
  const [vista, setVista] = useState(null)
  const [error, setError] = useState('')
  const params = (aplicar) => ({ p_modo: modo, p_valor: numero(valor), p_marca: marca.trim() || null, p_redondeo: numero(redondeo), p_aplicar: aplicar, p_categoria: null, p_motivo: null })
  const previa = async () => {
    try { setError(''); setVista(await rpc('cambio_masivo_precios', params(false))) } catch (e) { setError(e.message) }
  }
  const aplicar = async () => {
    try { await rpc('cambio_masivo_precios', params(true)); setVista(null); onListo() } catch (e) { setError(e.message) }
  }
  return (
    <Modal abierto={abierto} titulo="Cambio masivo de precios" onCerrar={onCerrar} ancho="max-w-2xl">
      <div className="space-y-3">
        <div className="grid gap-3 sm:grid-cols-4">
          <Campo etiqueta="Tipo">
            <Select value={modo} onChange={(e) => { setModo(e.target.value); setVista(null) }}>
              <option value="porcentaje">Subir/bajar %</option>
              <option value="margen">Margen sobre costo</option>
            </Select>
          </Campo>
          <Campo etiqueta={modo === 'porcentaje' ? '% (negativo baja)' : '% de margen'}><Input inputMode="decimal" value={valor} onChange={(e) => { setValor(e.target.value); setVista(null) }} /></Campo>
          <Campo etiqueta="Solo la marca"><Input value={marca} onChange={(e) => { setMarca(e.target.value); setVista(null) }} placeholder="Todas" /></Campo>
          <Campo etiqueta="Redondear a">
            <Select value={redondeo} onChange={(e) => { setRedondeo(e.target.value); setVista(null) }}>
              <option value="0">Centavos</option><option value="0.25">Q0.25</option><option value="0.5">Q0.50</option><option value="1">Q1.00</option><option value="5">Q5.00</option>
            </Select>
          </Campo>
        </div>
        <Aviso>{error}</Aviso>
        {vista && (
          <div className="max-h-72 overflow-y-auto rounded border">
            <Tabla className="w-full text-sm">
              <thead className="sticky top-0 bg-gray-50 text-left text-xs uppercase text-gray-500"><tr><th className="p-2">Producto</th><th className="text-right">Actual</th><th className="p-2 text-right">Nuevo</th></tr></thead>
              <tbody>{vista.map((v) => <tr key={v.producto_id} className="border-t"><td className="p-2">{v.nombre}</td><td className="text-right">{dinero(v.precio_actual, s.moneda)}</td><td className="p-2 text-right font-semibold">{dinero(v.precio_nuevo, s.moneda)}</td></tr>)}</tbody>
            </Tabla>
          </div>
        )}
        <div className="flex justify-end gap-2">
          <Boton variante="secundario" onClick={previa} disabled={valor === ''}>Vista previa</Boton>
          <Boton onClick={aplicar} disabled={!vista?.length}>Aplicar a {vista?.length || 0} productos</Boton>
        </div>
      </div>
    </Modal>
  )
}
