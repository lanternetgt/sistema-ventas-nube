import { useEffect, useState } from 'react'
import { useSesion } from '../lib/sesion'
import { rpc, supabase, convertirError } from '../lib/supabase'
import { enlaceNegocio } from '../lib/negocio'
import { numero } from '../lib/formato'
import { Aviso, Boton, Campo, Input, Modal, Tarjeta } from '../componentes/ui'
import Tabla from '../componentes/Tabla'
import { avisar } from '../componentes/Avisos'

const MODULOS = [
  ['credito', 'Ventas al crédito y abonos'],
  ['cuotas', 'Pago en cuotas con recargo'],
  ['cotizaciones', 'Cotizaciones'],
  ['envios', 'Envíos a domicilio'],
  ['gastos', 'Gastos'],
]

export default function Configuracion() {
  const s = useSesion()
  return (
    <div className="grid gap-4 lg:grid-cols-2">
      <DatosNegocio />
      <div className="space-y-4">
        <PlanesCuotas />
        <Sucursales />
        {s.puede('config.respaldo') && <Respaldo />}
      </div>
    </div>
  )
}

function DatosNegocio() {
  const s = useSesion()
  const n = s.negocio
  const [f, setF] = useState(null)
  const [msg, setMsg] = useState({})
  useEffect(() => {
    if (!n) return
    const r = n.recibo || {}
    setF({
      nombre: n.nombre || '', nombre_comercial: n.nombre_comercial || '', nit: n.nit || '', direccion: n.direccion || '',
      telefono: n.telefono || '',
      permite_stock_negativo: n.permite_stock_negativo, credito_limite_default: n.credito_limite_default, credito_dias_default: n.credito_dias_default,
      modulos: { ...n.modulos },
      titulo_venta: r.titulo_venta || 'Recibo de Venta - Nota de Envío',
      lineas_extra: (r.lineas_extra || []).join('\n'),
      notas_venta: (r.notas_venta || ['Sujeto a cambios sin previo aviso.']).join('\n'),
      notas_cotizacion: (r.notas_cotizacion || ['Sujeto a cambios sin previo aviso.', 'Esta cotización no constituye una orden de compra.', 'Entrega sujeta a disponibilidad de stock al momento de la confirmación.']).join('\n'),
      gracias: r.gracias ?? '¡Gracias por su compra!',
      tamano_termica: r.tamano_termica ?? 2,
      inactividad_min: n.inactividad_min ?? 30,
      edicion_ingreso_min: n.edicion_ingreso_min ?? 60,
    })
  }, [n])
  if (!f) return null
  const c = (k) => (e) => setF({ ...f, [k]: e.target.type === 'checkbox' ? e.target.checked : e.target.value })
  const lineas = (t) => t.split('\n').map((x) => x.trim()).filter(Boolean)

  const guardar = async () => {
    setMsg({})
    const { error } = await supabase
      .from('negocios')
      .update({
        nombre: f.nombre, nombre_comercial: f.nombre_comercial || null, nit: f.nit || null, direccion: f.direccion || null,
        telefono: f.telefono || null,
        permite_stock_negativo: f.permite_stock_negativo, credito_limite_default: numero(f.credito_limite_default),
        credito_dias_default: Math.round(numero(f.credito_dias_default)) || 30, modulos: f.modulos,
        inactividad_min: Math.min(480, Math.max(0, Math.round(numero(f.inactividad_min)))),
        edicion_ingreso_min: Math.min(1440, Math.max(0, Math.round(numero(f.edicion_ingreso_min)))),
        recibo: {
          titulo_venta: f.titulo_venta, lineas_extra: lineas(f.lineas_extra), notas_venta: lineas(f.notas_venta),
          notas_cotizacion: lineas(f.notas_cotizacion), gracias: f.gracias, tamano_termica: Math.round(numero(f.tamano_termica)),
        },
      })
      .eq('id', n.id)
    if (error) return setMsg({ error: convertirError(error).message })
    setMsg({})
    avisar('Cambios guardados.')
    s.recargar()
  }

  return (
    <Tarjeta titulo="Datos del negocio y recibos">
      <div className="space-y-3">
        <div className="rounded-lg bg-gray-50 p-3 text-sm">
          <div className="text-gray-500">Enlace del negocio (para el ícono de acceso directo):</div>
          <div className="flex items-center gap-2">
            <code className="truncate">{enlaceNegocio(n.codigo)}</code>
            <Boton variante="texto" onClick={() => navigator.clipboard.writeText(enlaceNegocio(n.codigo))}>Copiar</Boton>
          </div>
        </div>
        <div className="grid gap-3 sm:grid-cols-2">
          <Campo etiqueta="Nombre"><Input value={f.nombre} onChange={c('nombre')} /></Campo>
          <Campo etiqueta="Nombre en recibos (opcional)"><Input value={f.nombre_comercial} onChange={c('nombre_comercial')} /></Campo>
          <Campo etiqueta="NIT"><Input value={f.nit} onChange={c('nit')} /></Campo>
          <Campo etiqueta="Teléfonos"><Input value={f.telefono} onChange={c('telefono')} /></Campo>
          <Campo etiqueta="Dirección" className="sm:col-span-2"><Input value={f.direccion} onChange={c('direccion')} /></Campo>
          <p className="text-xs text-gray-500 sm:col-span-2">El logo, el fondo y el eslogan los cambia el administrador de la plataforma.</p>
        </div>
        <fieldset className="space-y-1 rounded-lg border p-3">
          <legend className="px-1 text-sm font-medium text-gray-600">Módulos activos</legend>
          {MODULOS.map(([k, t]) => (
            <label key={k} className="flex items-center gap-2 text-sm">
              <input type="checkbox" checked={Boolean(f.modulos[k])} onChange={(e) => setF({ ...f, modulos: { ...f.modulos, [k]: e.target.checked } })} /> {t}
            </label>
          ))}
          <label className="flex items-center gap-2 pt-2 text-sm">
            <input type="checkbox" checked={f.permite_stock_negativo} onChange={c('permite_stock_negativo')} /> Permitir vender sin existencia (stock negativo)
          </label>
        </fieldset>
        {f.modulos.credito && (
          <div className="grid gap-3 sm:grid-cols-2">
            <Campo etiqueta="Límite de crédito por defecto" ayuda="Se propone al abrir una cuenta en Cuentas Crédito. 0 = sin límite"><Input inputMode="decimal" value={f.credito_limite_default} onChange={c('credito_limite_default')} /></Campo>
            <Campo etiqueta="Días de crédito por defecto"><Input inputMode="numeric" value={f.credito_dias_default} onChange={c('credito_dias_default')} /></Campo>
          </div>
        )}
        <div className="grid gap-3 sm:grid-cols-2">
          <Campo etiqueta="Cerrar sesión por inactividad (minutos)" ayuda="Por seguridad en computadoras compartidas. 0 = nunca. Máximo 480.">
            <Input type="number" min="0" max="480" value={f.inactividad_min} onChange={c('inactividad_min')} />
          </Campo>
          <Campo etiqueta="Tiempo para corregir un ingreso (minutos)" ayuda="Desde que se registra. Solo se corrigen productos sin ventas ni movimientos posteriores. 0 = no se permite. Máximo 1440 (un día).">
            <Input type="number" min="0" max="1440" value={f.edicion_ingreso_min} onChange={c('edicion_ingreso_min')} />
          </Campo>
        </div>
        <fieldset className="space-y-3 rounded-lg border p-3">
          <legend className="px-1 text-sm font-medium text-gray-600">Recibos (normal y térmica)</legend>
          <Campo etiqueta="Título del recibo de venta"><Input value={f.titulo_venta} onChange={c('titulo_venta')} /></Campo>
          <Campo etiqueta="Líneas extra del encabezado (una por línea)" ayuda="Ej.: municipio y departamento"><textarea className="w-full rounded-lg border p-2 text-sm" rows={2} value={f.lineas_extra} onChange={c('lineas_extra')} /></Campo>
          <Campo etiqueta="Notas al pie de las ventas (una por línea)"><textarea className="w-full rounded-lg border p-2 text-sm" rows={3} value={f.notas_venta} onChange={c('notas_venta')} /></Campo>
          <Campo etiqueta="Notas al pie de las cotizaciones (una por línea)"><textarea className="w-full rounded-lg border p-2 text-sm" rows={3} value={f.notas_cotizacion} onChange={c('notas_cotizacion')} /></Campo>
          <div className="grid gap-3 sm:grid-cols-2">
            <Campo etiqueta="Agradecimiento"><Input value={f.gracias} onChange={c('gracias')} /></Campo>
            <Campo etiqueta="Tamaño de letra en térmica" ayuda="0 a 4 (actual: 2)"><Input type="number" min="0" max="4" value={f.tamano_termica} onChange={c('tamano_termica')} /></Campo>
          </div>
        </fieldset>
        <Aviso>{msg.error}</Aviso>
        <div className="flex justify-end"><Boton onClick={guardar}>Guardar cambios</Boton></div>
      </div>
    </Tarjeta>
  )
}

function PlanesCuotas() {
  const s = useSesion()
  const [planes, setPlanes] = useState([])
  const [nuevo, setNuevo] = useState({ cuotas: '', recargo_pct: '', descripcion: '' })
  const [error, setError] = useState('')
  const cargar = () => supabase.from('planes_cuotas').select('*').order('cuotas').then(({ data }) => setPlanes(data || []))
  useEffect(() => { cargar() }, [])
  const agregar = async () => {
    setError('')
    const { error } = await supabase.from('planes_cuotas').insert({ negocio_id: s.negocio.id, cuotas: Math.round(numero(nuevo.cuotas)), recargo_pct: numero(nuevo.recargo_pct), descripcion: nuevo.descripcion || null })
    if (error) return setError(convertirError(error).message)
    setNuevo({ cuotas: '', recargo_pct: '', descripcion: '' })
    cargar()
  }
  const actualizar = async (id, cambios) => {
    const { error } = await supabase.from('planes_cuotas').update(cambios).eq('id', id)
    if (error) setError(convertirError(error).message)
    cargar()
  }
  return (
    <Tarjeta titulo="Pago en cuotas">
      <p className="mb-2 text-sm text-gray-500">El recargo se suma al precio público al vender o cotizar en cuotas.</p>
      <Tabla className="mb-3 w-full text-sm">
        <thead className="text-left text-xs uppercase text-gray-500"><tr><th>Cuotas</th><th>Recargo</th><th>Descripción</th><th>Activo</th></tr></thead>
        <tbody>
          {planes.map((p) => (
            <tr key={p.id} className="border-t">
              <td className="py-1.5 font-medium">{p.cuotas}</td>
              <td><input className="w-20 rounded border px-2 py-1" defaultValue={p.recargo_pct} onBlur={(e) => numero(e.target.value) !== Number(p.recargo_pct) && actualizar(p.id, { recargo_pct: numero(e.target.value) })} /> %</td>
              <td>{p.descripcion}</td>
              <td><input type="checkbox" checked={p.activo} onChange={(e) => actualizar(p.id, { activo: e.target.checked })} /></td>
            </tr>
          ))}
          {!planes.length && <tr><td colSpan={4} className="py-3 text-center text-gray-400">Sin planes. Agrega uno abajo.</td></tr>}
        </tbody>
      </Tabla>
      <div className="flex flex-wrap items-end gap-2">
        <Campo etiqueta="Cuotas" className="w-20"><Input inputMode="numeric" value={nuevo.cuotas} onChange={(e) => setNuevo({ ...nuevo, cuotas: e.target.value })} /></Campo>
        <Campo etiqueta="Recargo %" className="w-24"><Input inputMode="decimal" value={nuevo.recargo_pct} onChange={(e) => setNuevo({ ...nuevo, recargo_pct: e.target.value })} /></Campo>
        <Campo etiqueta="Descripción" className="flex-1"><Input value={nuevo.descripcion} onChange={(e) => setNuevo({ ...nuevo, descripcion: e.target.value })} placeholder="Ej. Visacuotas" /></Campo>
        <Boton onClick={agregar} disabled={!nuevo.cuotas || nuevo.recargo_pct === ''}>Agregar</Boton>
      </div>
      <div className="mt-2"><Aviso>{error}</Aviso></div>
    </Tarjeta>
  )
}

function Sucursales() {
  const s = useSesion()
  const [lista, setLista] = useState([])
  const [uso, setUso] = useState({}) // id → { eliminable, uso }
  const [nombre, setNombre] = useState('')
  const [error, setError] = useState('')
  const [ok, setOk] = useState('')
  const [plan, setPlan] = useState(null)
  const [editar, setEditar] = useState(null)
  const [eliminar, setEliminar] = useState(null)
  const cargar = () => {
    supabase.rpc('mi_plan').then(({ data }) => setPlan(data || null))
    supabase.rpc('uso_sucursales').then(({ data }) => setUso(Object.fromEntries((data || []).map((x) => [x.sucursal_id, x]))))
    supabase.from('sucursales').select('*').order('created_at').then(({ data }) => setLista(data || []))
  }
  useEffect(() => { cargar() }, [])
  const activas = lista.filter((x) => x.activo).length
  const lleno = Boolean(plan?.max_sucursales) && activas >= plan.max_sucursales
  const listo = (mensaje) => {
    setOk(mensaje)
    cargar()
    s.recargar()
  }
  const agregar = async () => {
    setError('')
    setOk('')
    const { error } = await supabase.from('sucursales').insert({ negocio_id: s.negocio.id, nombre: nombre.trim() })
    if (error) return setError(/duplicate|unique/i.test(error.message) ? 'Ya existe una sucursal con ese nombre' : convertirError(error).message)
    setNombre('')
    listo('Sucursal agregada. Completa su dirección y teléfono con ✏️ para que salgan en sus recibos.')
  }
  const alternar = async (x, activo) => {
    setError('')
    setOk('')
    const { error } = await supabase.from('sucursales').update({ activo }).eq('id', x.id)
    if (error) return setError(convertirError(error).message)
    listo(`${x.nombre} ${activo ? 'activada' : 'inactivada'}.`)
  }
  return (
    <Tarjeta titulo="Sucursales / bodegas">
      {plan?.max_sucursales && (
        <p className={`mb-3 rounded-lg px-3 py-2 text-sm ${lleno ? 'bg-amber-50 text-amber-800' : 'bg-gray-50 text-gray-600'}`} data-uso-sucursales>
          Sucursales activas: <b>{activas} de {plan.max_sucursales}</b> (plan {plan.plan}).
          {lleno && ' Para agregar otra, inactiva una o solicita un plan mayor al administrador de la plataforma.'}
        </p>
      )}
      <ul className="mb-3 divide-y text-sm" data-lista-sucursales>
        {lista.map((x) => (
          <li key={x.id} className={`flex flex-wrap items-center justify-between gap-2 py-2 ${x.activo ? '' : 'text-gray-400'}`} data-sucursal={x.nombre}>
            <div className="min-w-0">
              <div className="font-medium">
                {x.nombre} {x.es_principal && <span className="text-xs font-normal text-gray-500">(principal)</span>}
                {!x.activo && <span className="ml-1 rounded bg-gray-100 px-1.5 text-xs font-normal text-gray-500">inactiva</span>}
                {x.nombre_comercial && <span className="ml-1 text-xs font-normal text-blue-600">se presenta como «{x.nombre_comercial}»</span>}
              </div>
              <div className="text-xs text-gray-500">
                {[x.direccion, x.telefono && `Tel. ${x.telefono}`].filter(Boolean).join(' · ') || 'Sin dirección ni teléfono: sus recibos usan los del negocio'}
              </div>
            </div>
            <div className="flex items-center gap-2">
              <Boton variante="texto" onClick={() => { setEditar({ ...x }); setError(''); setOk('') }}>✏️ Datos</Boton>
              {!x.es_principal && (
                <label className="flex items-center gap-1 text-xs">
                  <input type="checkbox" checked={x.activo} onChange={(e) => alternar(x, e.target.checked)} /> activa
                </label>
              )}
              {!x.es_principal && (
                <Boton
                  variante="texto"
                  disabled={!uso[x.id]?.eliminable}
                  title={uso[x.id]?.eliminable ? 'Eliminar (nunca se ha usado)' : `No se puede eliminar: tiene ${uso[x.id]?.uso || 'registros'}. Solo se puede inactivar.`}
                  onClick={() => { setEliminar(x); setError(''); setOk('') }}
                >
                  🗑️
                </Boton>
              )}
            </div>
          </li>
        ))}
      </ul>
      <div className="flex gap-2">
        <Input value={nombre} onChange={(e) => setNombre(e.target.value)} placeholder="Nombre de la nueva sucursal o bodega" />
        <Boton onClick={agregar} disabled={!nombre.trim() || lleno}>Agregar</Boton>
      </div>
      <p className="mt-2 text-xs text-gray-400">Solo se puede eliminar una sucursal que nunca se usó (sin ventas, ingresos, movimientos ni usuarios asignados). Si tiene historial, inactívala: sus registros y reportes se conservan.</p>
      <div className="mt-2"><Aviso>{error}</Aviso><Aviso tipo="ok">{ok}</Aviso></div>
      <EditarSucursal datos={editar} onCerrar={() => setEditar(null)} onListo={(n) => { setEditar(null); listo(`Datos de ${n} guardados.`) }} />
      <EliminarSucursal datos={eliminar} onCerrar={() => setEliminar(null)} onListo={(n) => { setEliminar(null); listo(`Sucursal ${n} eliminada.`) }} />
    </Tarjeta>
  )
}

// Nombre, dirección y teléfono: salen en pantalla y en los encabezados de los documentos de esa sucursal
function EditarSucursal({ datos, onCerrar, onListo }) {
  const [f, setF] = useState(null)
  const [error, setError] = useState('')
  useEffect(() => { setF(datos); setError('') }, [datos])
  if (!datos || !f) return null
  const c = (k) => (e) => setF({ ...f, [k]: e.target.value })
  const guardar = async () => {
    setError('')
    const nombre = f.nombre.trim()
    if (!nombre) return setError('Escribe el nombre de la sucursal')
    const { error } = await supabase.from('sucursales')
      .update({ nombre, nombre_comercial: f.nombre_comercial?.trim() || null, direccion: f.direccion?.trim() || null, telefono: f.telefono?.trim() || null })
      .eq('id', f.id)
    if (error) return setError(/duplicate|unique/i.test(error.message) ? 'Ya existe una sucursal con ese nombre' : convertirError(error).message)
    onListo(nombre)
  }
  return (
    <Modal abierto titulo={`Datos de ${datos.nombre}`} onCerrar={onCerrar} ancho="max-w-lg">
      <div className="space-y-3" data-editar-sucursal>
        <Campo etiqueta="Nombre" ayuda="Para identificarla dentro del sistema (selector, reportes, traslados)."><Input value={f.nombre} onChange={c('nombre')} autoFocus /></Campo>
        <Campo etiqueta="Nombre comercial (opcional)" ayuda="Si lo llenas, la sucursal se presenta con este nombre en el banner y en sus recibos, como si fuera otro negocio. Vacío: se usa el nombre del negocio.">
          <Input value={f.nombre_comercial || ''} onChange={c('nombre_comercial')} maxLength={80} placeholder={'Ej.: Lanternet'} />
        </Campo>
        <Campo etiqueta="Dirección" ayuda="Sale en los recibos, cotizaciones, envíos y abonos de esta sucursal (carta y térmica). Vacía: se usa la del negocio.">
          <Input value={f.direccion || ''} onChange={c('direccion')} />
        </Campo>
        <Campo etiqueta="Teléfonos" ayuda="Vacío: se usan los del negocio.">
          <Input value={f.telefono || ''} onChange={c('telefono')} />
        </Campo>
        <Aviso>{error}</Aviso>
        <div className="flex justify-end gap-2">
          <Boton variante="secundario" onClick={onCerrar}>Cancelar</Boton>
          <Boton onClick={guardar}>Guardar</Boton>
        </div>
      </div>
    </Modal>
  )
}

function EliminarSucursal({ datos, onCerrar, onListo }) {
  const [error, setError] = useState('')
  const [trabajando, setTrabajando] = useState(false)
  useEffect(() => setError(''), [datos])
  if (!datos) return null
  const confirmar = async () => {
    setTrabajando(true)
    setError('')
    try {
      await rpc('eliminar_sucursal', { p_sucursal: datos.id })
      onListo(datos.nombre)
    } catch (e) {
      setError(e.message)
    } finally {
      setTrabajando(false)
    }
  }
  return (
    <Modal abierto titulo={`Eliminar ${datos.nombre}`} onCerrar={onCerrar} ancho="max-w-md">
      <div className="space-y-3">
        <p className="text-sm text-gray-700">Esta sucursal nunca se ha usado. Se eliminará definitivamente; el cambio queda en la auditoría.</p>
        <Aviso>{error}</Aviso>
        <div className="flex justify-end gap-2">
          <Boton variante="secundario" onClick={onCerrar}>Cancelar</Boton>
          <Boton variante="peligro" onClick={confirmar} disabled={trabajando}>{trabajando ? 'Eliminando…' : '🗑️ Eliminar'}</Boton>
        </div>
      </div>
    </Modal>
  )
}

function Respaldo() {
  const s = useSesion()
  const [estado, setEstado] = useState('')
  const descargar = async () => {
    setEstado('Generando respaldo…')
    try {
      const datos = await rpc('exportar_negocio')
      const blob = new Blob([JSON.stringify(datos)], { type: 'application/json' })
      const a = document.createElement('a')
      a.href = URL.createObjectURL(blob)
      a.download = `respaldo-${s.negocio.codigo}-${new Date().toISOString().slice(0, 10)}.json`
      a.click()
      URL.revokeObjectURL(a.href)
      setEstado('Respaldo descargado.')
    } catch (e) {
      setEstado(e.message)
    }
  }
  // El superadmin decide si este negocio puede descargar respaldos (se verifica también en el servidor)
  if (!s.negocio?.respaldo_habilitado) {
    return (
      <Tarjeta titulo="Respaldo">
        <p className="text-sm text-gray-600">
          🔒 La descarga de respaldos está <b>desactivada</b> para este negocio, para proteger la información. Si necesitas un respaldo, solicítalo al
          administrador de la plataforma.
        </p>
      </Tarjeta>
    )
  }
  return (
    <Tarjeta titulo="Respaldo">
      <p className="mb-3 text-sm text-gray-600">Descarga todos los datos de este negocio (y solo de este negocio) en un archivo. Guárdalo en un lugar seguro.</p>
      <Boton onClick={descargar}>⬇️ Descargar respaldo</Boton>
      {estado && <p className="mt-2 text-sm text-gray-600">{estado}</p>}
      <p className="mt-3 text-xs text-gray-400">Cada descarga queda registrada. Máximo 3 respaldos por hora.</p>
    </Tarjeta>
  )
}
