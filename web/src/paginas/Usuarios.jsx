import { useEffect, useMemo, useState } from 'react'
import { useSesion } from '../lib/sesion'
import { supabase, convertirError } from '../lib/supabase'
import { normalizarUsuario } from '../lib/negocio'
import { Aviso, Boton, Campo, Input, Modal, Select, Tarjeta } from '../componentes/ui'
import { PANTALLAS, REQUISITOS, conRequisitos, sinDependientes } from '../lib/permisos'
import Tabla from '../componentes/Tabla'

// Crear usuarios y cambiar contraseñas requiere la llave de servicio → Edge Function "usuarios"
export async function funcionUsuarios(body) {
  const { data, error } = await supabase.functions.invoke('usuarios', { body })
  if (error) {
    let msg = error.message
    try { msg = (await error.context.json()).error || msg } catch { /* sin detalle */ }
    throw new Error(msg)
  }
  if (data?.error) throw new Error(data.error)
  return data
}

export default function Usuarios() {
  const s = useSesion()
  const [usuarios, setUsuarios] = useState([])
  const [roles, setRoles] = useState([])
  const [editar, setEditar] = useState(null)
  const [rolEditar, setRolEditar] = useState(null)
  const cargar = async () => {
    const [u, r] = await Promise.all([
      supabase.from('usuarios').select('*, roles(nombre), sucursales!usuarios_sucursal_id_fkey(nombre)').order('nombre'),
      supabase.from('roles').select('*, rol_permisos(permiso)').order('nombre'),
    ])
    setUsuarios(u.data || [])
    setRoles(r.data || [])
  }
  useEffect(() => { cargar() }, [])

  return (
    <div className="grid gap-4 lg:grid-cols-3">
      <Tarjeta titulo="Usuarios" className="lg:col-span-2" acciones={<Boton onClick={() => setEditar({ nuevo: true, usuario: '', nombre: '', password: '', rol_id: roles.find((r) => r.nombre === 'Vendedor')?.id || '', sucursal_id: s.sucursalId, todas_sucursales: false, activo: true })}>+ Nuevo usuario</Boton>}>
        <Tabla className="w-full text-sm" exportar="Usuarios">
          <thead className="bg-gray-100 text-left text-sm text-gray-600"><tr><th className="py-2">Usuario</th><th>Nombre</th><th>Rol</th><th>Sucursal</th><th>Estado</th><th /></tr></thead>
          <tbody>
            {usuarios.map((u) => (
              <tr key={u.id} className={`border-t ${u.activo ? '' : 'text-gray-400'}`}>
                <td className="py-1.5 font-medium">{u.usuario}</td>
                <td>{u.nombre}</td>
                <td>{u.roles?.nombre}</td>
                <td>{u.todas_sucursales ? 'Todas' : u.sucursales?.nombre}</td>
                <td>{u.activo ? 'Activo' : 'Inactivo'}</td>
                <td className="text-right"><Boton variante="texto" onClick={() => setEditar({ ...u, password: '' })}>Editar</Boton></td>
              </tr>
            ))}
          </tbody>
        </Tabla>
      </Tarjeta>
      <Tarjeta titulo="Roles y permisos" acciones={<Boton variante="secundario" onClick={() => setRolEditar({ nuevo: true, nombre: '', permisos: [] })}>+ Rol</Boton>}>
        <ul className="space-y-1 text-sm">
          {roles.map((r) => (
            <li key={r.id} className="flex items-center justify-between border-b py-1">
              <span>{r.nombre} {r.es_admin && <span className="text-xs text-gray-500">(todos los permisos)</span>}</span>
              {!r.es_admin && <Boton variante="texto" onClick={() => setRolEditar({ ...r, permisos: r.rol_permisos.map((p) => p.permiso) })}>Permisos</Boton>}
            </li>
          ))}
        </ul>
      </Tarjeta>
      <EditarUsuario datos={editar} roles={roles} onCerrar={() => setEditar(null)} onListo={() => { setEditar(null); cargar() }} />
      <EditarRol datos={rolEditar} onCerrar={() => setRolEditar(null)} onListo={() => { setRolEditar(null); cargar() }} />
    </div>
  )
}

function EditarUsuario({ datos, roles, onCerrar, onListo }) {
  const s = useSesion()
  const [f, setF] = useState(datos)
  const [error, setError] = useState('')
  const [trabajando, setTrabajando] = useState(false)
  useEffect(() => { setF(datos); setError('') }, [datos])
  if (!datos || !f) return null
  const c = (k) => (e) => setF({ ...f, [k]: e.target.type === 'checkbox' ? e.target.checked : e.target.value })

  const guardar = async () => {
    setError('')
    setTrabajando(true)
    try {
      if (f.nuevo) {
        if (f.password.length < 6) throw new Error('La contraseña debe tener al menos 6 caracteres')
        await funcionUsuarios({ accion: 'crear', usuario: normalizarUsuario(f.usuario), nombre: f.nombre, password: f.password, rol_id: f.rol_id, sucursal_id: f.sucursal_id, todas_sucursales: f.todas_sucursales })
      } else {
        const { error } = await supabase.from('usuarios').update({ nombre: f.nombre, rol_id: f.rol_id, sucursal_id: f.sucursal_id, todas_sucursales: f.todas_sucursales, activo: f.activo }).eq('id', f.id)
        if (error) throw convertirError(error)
        if (f.password) {
          if (f.password.length < 6) throw new Error('La contraseña debe tener al menos 6 caracteres')
          await funcionUsuarios({ accion: 'password', usuario_id: f.id, password: f.password })
        }
        if (f.activo !== datos.activo) await funcionUsuarios({ accion: f.activo ? 'activar' : 'desactivar', usuario_id: f.id })
      }
      onListo()
    } catch (e) {
      setError(e.message)
    } finally {
      setTrabajando(false)
    }
  }

  return (
    <Modal abierto titulo={f.nuevo ? 'Nuevo usuario' : `Editar ${f.usuario}`} onCerrar={onCerrar}>
      <div className="space-y-3">
        <div className="grid grid-cols-2 gap-3">
          <Campo etiqueta="Usuario" ayuda={f.nuevo && f.usuario ? `Entrará como: ${normalizarUsuario(f.usuario)}` : 'Sin espacios ni tildes'}>
            <Input value={f.usuario} onChange={c('usuario')} disabled={!f.nuevo} autoFocus={f.nuevo} />
          </Campo>
          <Campo etiqueta="Nombre completo"><Input value={f.nombre} onChange={c('nombre')} /></Campo>
          <Campo etiqueta="Rol">
            <Select value={f.rol_id} onChange={c('rol_id')}>
              <option value="">Selecciona…</option>
              {roles.map((r) => <option key={r.id} value={r.id}>{r.nombre}</option>)}
            </Select>
          </Campo>
          <Campo etiqueta="Sucursal">
            <Select value={f.sucursal_id || ''} onChange={c('sucursal_id')}>
              {s.sucursales.map((x) => <option key={x.id} value={x.id}>{x.nombre}</option>)}
            </Select>
          </Campo>
          <Campo etiqueta={f.nuevo ? 'Contraseña' : 'Nueva contraseña (opcional)'}><Input type="text" value={f.password} onChange={c('password')} autoComplete="off" /></Campo>
        </div>
        <label className="flex items-center gap-2 text-sm"><input type="checkbox" checked={f.todas_sucursales} onChange={c('todas_sucursales')} /> Puede trabajar en todas las sucursales</label>
        {!f.nuevo && <label className="flex items-center gap-2 text-sm"><input type="checkbox" checked={f.activo} onChange={c('activo')} disabled={f.id === s.usuario.id} /> Activo</label>}
        <Aviso>{error}</Aviso>
        <div className="flex justify-end gap-2">
          <Boton variante="secundario" onClick={onCerrar}>Cancelar</Boton>
          <Boton onClick={guardar} disabled={trabajando || !f.usuario || !f.nombre || !f.rol_id}>{trabajando ? 'Guardando…' : 'Guardar'}</Boton>
        </div>
      </div>
    </Modal>
  )
}

// Permisos con los que nace cada rol en un negocio nuevo (mismas listas que crear_negocio en el servidor)
const PERMISOS_BASE = {
  Vendedor: ['ventas.ver', 'ventas.crear', 'cotizaciones.ver', 'cotizaciones.crear', 'cotizaciones.convertir',
    'productos.ver', 'clientes.ver', 'clientes.editar', 'inventario.ver', 'credito.ver', 'envios.ver', 'envios.gestionar'],
  Cajero: ['ventas.ver', 'ventas.crear', 'productos.ver', 'clientes.ver', 'clientes.editar', 'inventario.ver',
    'credito.ver', 'credito.abonar', 'cotizaciones.ver', 'cotizaciones.convertir'],
  Bodega: ['compras.ver', 'compras.crear', 'inventario.ver', 'inventario.ajustar', 'inventario.trasladar',
    'productos.ver', 'productos.editar', 'proveedores.ver', 'proveedores.editar'],
  Repartidor: ['envios.ver', 'envios.entregar'],
}
const SIN_GERENTE = ['usuarios.gestionar', 'config.editar', 'config.respaldo']
function permisosBase(nombre, catalogo) {
  if (nombre === 'Gerente') return catalogo.map((p) => p.clave).filter((c) => !SIN_GERENTE.includes(c))
  return PERMISOS_BASE[nombre] || null
}

function EditarRol({ datos, onCerrar, onListo }) {
  const s = useSesion()
  const [catalogo, setCatalogo] = useState([])
  const [f, setF] = useState(datos)
  const [error, setError] = useState('')
  const [nota, setNota] = useState('')
  useEffect(() => { setF(datos); setError(''); setNota('') }, [datos])
  useEffect(() => { supabase.from('permisos_catalogo').select('*').order('orden').then(({ data }) => setCatalogo(data || [])) }, [])
  const porModulo = useMemo(() => catalogo.reduce((a, p) => ({ ...a, [p.modulo]: [...(a[p.modulo] || []), p] }), {}), [catalogo])
  if (!datos || !f) return null
  const nombrePermiso = (c) => catalogo.find((p) => p.clave === c)?.descripcion || c
  // Al marcar un permiso se marca lo que necesita; al quitarlo se quita lo que dependía de él
  const aplicar = (nuevos) => {
    const antes = new Set(f.permisos)
    const despues = new Set(nuevos)
    const extraPuestos = [...despues].filter((c) => !antes.has(c))
    const extraQuitados = [...antes].filter((c) => !despues.has(c))
    setF({ ...f, permisos: nuevos })
    return { extraPuestos, extraQuitados }
  }
  const alternar = (clave) => {
    const marcar = !f.permisos.includes(clave)
    const { extraPuestos, extraQuitados } = aplicar(marcar ? conRequisitos(clave, f.permisos) : sinDependientes(clave, f.permisos))
    const otros = (marcar ? extraPuestos : extraQuitados).filter((c) => c !== clave)
    setNota(otros.length ? `${marcar ? 'También se marcó' : 'También se quitó'}: ${otros.map(nombrePermiso).join(', ')}` : '')
  }
  const alternarModulo = (ps, marcar) => {
    let lista = f.permisos
    for (const p of ps) lista = marcar ? conRequisitos(p.clave, lista) : sinDependientes(p.clave, lista)
    const { extraPuestos, extraQuitados } = aplicar(lista)
    const claves = ps.map((p) => p.clave)
    const otros = (marcar ? extraPuestos : extraQuitados).filter((c) => !claves.includes(c))
    setNota(otros.length ? `${marcar ? 'También se marcó' : 'También se quitó'}: ${otros.map(nombrePermiso).join(', ')}` : '')
  }
  const base = permisosBase(f.nombre, catalogo)
  const restablecer = () => {
    if (!base) return
    if (!window.confirm(`¿Restablecer los permisos de "${f.nombre}" a los valores iniciales? Los cambios se aplican al pulsar Guardar.`)) return
    setF({ ...f, permisos: base.filter((c) => catalogo.some((p) => p.clave === c)) })
  }

  const guardar = async () => {
    setError('')
    try {
      let rolId = f.id
      if (f.nuevo) {
        const { data, error } = await supabase.from('roles').insert({ negocio_id: s.negocio.id, nombre: f.nombre }).select('id').single()
        if (error) throw convertirError(error)
        rolId = data.id
      }
      const antes = new Set(datos.permisos)
      const ahora = new Set(f.permisos)
      const quitar = [...antes].filter((p) => !ahora.has(p))
      const poner = [...ahora].filter((p) => !antes.has(p))
      if (quitar.length) {
        const { error } = await supabase.from('rol_permisos').delete().eq('rol_id', rolId).in('permiso', quitar)
        if (error) throw convertirError(error)
      }
      if (poner.length) {
        const { error } = await supabase.from('rol_permisos').insert(poner.map((p) => ({ rol_id: rolId, permiso: p, negocio_id: s.negocio.id })))
        if (error) throw convertirError(error)
      }
      onListo()
    } catch (e) {
      setError(e.message)
    }
  }

  return (
    <Modal abierto titulo={f.nuevo ? 'Nuevo rol' : `Permisos de ${f.nombre}`} onCerrar={onCerrar} ancho="max-w-2xl">
      <div className="space-y-3">
        {f.nuevo && <Campo etiqueta="Nombre del rol"><Input value={f.nombre} onChange={(e) => setF({ ...f, nombre: e.target.value })} autoFocus /></Campo>}
        <p className="rounded-lg bg-blue-50 px-3 py-2 text-xs text-blue-800">
          Los permisos con 🖥️ muestran esa pantalla en el menú, y cada pantalla ya trae lo que necesita para trabajar.
          Por ejemplo, "Registrar ventas" permite buscar productos, ver el stock y elegir clientes, sin ver costos.
          Al marcar un permiso se marca lo que necesita, y al quitarlo se quita lo que dependía de él.
        </p>
        {nota && <p className="rounded-lg bg-amber-50 px-3 py-2 text-xs text-amber-800" data-nota-permisos>ℹ️ {nota}</p>}
        <div className="grid max-h-[55vh] gap-3 overflow-y-auto sm:grid-cols-2">
          {Object.entries(porModulo).map(([m, ps]) => (
            <fieldset key={m} className="rounded-lg border p-2" data-modulo={m}>
              <legend className="px-1 text-sm font-semibold text-gray-600">
                <label className="flex items-center gap-2" title="Marcar o desmarcar todo el módulo">
                  <input
                    type="checkbox"
                    checked={ps.every((p) => f.permisos.includes(p.clave))}
                    ref={(el) => { if (el) el.indeterminate = ps.some((p) => f.permisos.includes(p.clave)) && !ps.every((p) => f.permisos.includes(p.clave)) }}
                    onChange={(e) => alternarModulo(ps, e.target.checked)}
                  />
                  {m}
                </label>
              </legend>
              {ps.map((p) => (
                <label key={p.clave} className="flex items-start gap-2 py-0.5 text-sm" data-permiso={p.clave}>
                  <input type="checkbox" className="mt-1" checked={f.permisos.includes(p.clave)} onChange={() => alternar(p.clave)} />
                  <span>
                    {p.descripcion}
                    {PANTALLAS[p.clave] && <span className="ml-1 whitespace-nowrap rounded bg-blue-50 px-1.5 py-0.5 text-[0.7rem] font-medium text-blue-700" title="Este permiso muestra la pantalla en el menú">🖥️ {PANTALLAS[p.clave]}</span>}
                    {REQUISITOS[p.clave] && <span className="block text-[0.7rem] text-gray-400">Necesita: {REQUISITOS[p.clave].map(nombrePermiso).join(', ')}</span>}
                  </span>
                </label>
              ))}
            </fieldset>
          ))}
        </div>
        <Aviso>{error}</Aviso>
        <div className="flex flex-wrap items-center justify-end gap-2">
          {base && !f.nuevo && (
            <Boton variante="secundario" className="mr-auto" onClick={restablecer} title="Volver a los permisos con los que se creó este rol">↺ Restablecer valores</Boton>
          )}
          <span className="text-xs text-gray-500">{f.permisos.length} de {catalogo.length} permisos</span>
          <Boton variante="secundario" onClick={onCerrar}>Cancelar</Boton>
          <Boton onClick={guardar} disabled={f.nuevo && !f.nombre.trim()}>Guardar</Boton>
        </div>
      </div>
    </Modal>
  )
}
