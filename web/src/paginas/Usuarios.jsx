import { useEffect, useMemo, useState } from 'react'
import { useSesion } from '../lib/sesion'
import { supabase, convertirError } from '../lib/supabase'
import { normalizarUsuario } from '../lib/negocio'
import { Aviso, Boton, Campo, Input, Modal, Select, Tarjeta } from '../componentes/ui'
import { GRUPOS, REQUISITOS, disponible, gruposDe, marcarOpcion, normalizar, quitarOpcion } from '../lib/permisos'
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
  const [plan, setPlan] = useState(null) // { plan, max_usuarios, activos } — sin plan: sin límite
  const cargar = async () => {
    supabase.rpc('mi_plan').then(({ data }) => setPlan(data || null))
    // El usuario de entrada de cada quien lo da aparte la base, y solo a quien gestiona usuarios
    const [u, r, cuentas] = await Promise.all([
      supabase.from('usuarios').select('id, negocio_id, nombre, rol_id, sucursal_id, todas_sucursales, activo, created_at, roles(nombre, es_admin), sucursales!usuarios_sucursal_id_fkey(nombre)').order('nombre'),
      supabase.from('roles').select('*, rol_permisos(permiso)').order('nombre'),
      supabase.rpc('lista_usuarios'),
    ])
    const entrada = new Map((cuentas.data || []).map((x) => [x.id, x.usuario]))
    setUsuarios((u.data || []).map((x) => ({ ...x, usuario: entrada.get(x.id) || '' })))
    setRoles(r.data || [])
  }
  useEffect(() => { cargar() }, [])
  const lleno = Boolean(plan?.max_usuarios) && plan.activos >= plan.max_usuarios

  return (
    <div className="grid gap-4 lg:grid-cols-3">
      <Tarjeta titulo="Usuarios" className="lg:col-span-2" acciones={<Boton disabled={lleno} title={lleno ? `El plan ${plan.plan} permite ${plan.max_usuarios} usuarios activos` : ''} onClick={() => setEditar({ nuevo: true, usuario: '', nombre: '', password: '', rol_id: roles.find((r) => r.nombre === 'Vendedor')?.id || '', sucursal_id: s.sucursalId, todas_sucursales: false, activo: true })}>+ Nuevo usuario</Boton>}>
        {plan?.max_usuarios && (
          <p className={`mb-3 rounded-lg px-3 py-2 text-sm ${lleno ? 'bg-amber-50 text-amber-800' : 'bg-gray-50 text-gray-600'}`} data-uso-plan>
            Usuarios activos: <b>{plan.activos} de {plan.max_usuarios}</b> (plan {plan.plan}).
            {lleno && ' Para agregar otro, desactiva a alguien o solicita un plan mayor al administrador de la plataforma.'}
          </p>
        )}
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
                <td className="text-right"><Boton variante="texto" onClick={() => setEditar({ ...u, password: '', actual: '' })}>Editar</Boton></td>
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
          const propia = f.id === s.usuario.id
          if (propia && !f.actual) throw new Error('Escribe también tu contraseña actual')
          await funcionUsuarios({ accion: 'password', usuario_id: f.id, password: f.password, ...(propia ? { actual: f.actual } : {}) })
          // Cambiar la contraseña cierra todas las sesiones de esa cuenta; la tuya se abre de nuevo con la nueva
          if (propia) await supabase.auth.signInWithPassword({ email: s.authSesion.user.email, password: f.password })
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
          <Campo etiqueta="Usuario" ayuda={f.nuevo ? (f.usuario ? `Entrará como: ${normalizarUsuario(f.usuario)}` : 'Sin espacios ni tildes') : 'Solo lo cambia el administrador de la plataforma'}>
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
          {!f.nuevo && datos.roles?.es_admin && f.id !== s.usuario.id ? (
            <Campo etiqueta="Contraseña" ayuda="La de un administrador solo se restablece desde la plataforma">
              <Input value="🔒 Protegida" disabled />
            </Campo>
          ) : (
            <Campo etiqueta={f.nuevo ? 'Contraseña' : 'Nueva contraseña (opcional)'}><Input type="text" value={f.password} onChange={c('password')} autoComplete="off" /></Campo>
          )}
          {!f.nuevo && f.id === s.usuario.id && f.password && (
            <Campo etiqueta="Tu contraseña actual" ayuda="Para cambiar la tuya: así nadie la cambia si dejaste la sesión abierta">
              <Input type="password" value={f.actual || ''} onChange={c('actual')} autoComplete="current-password" />
            </Campo>
          )}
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
  useEffect(() => { setF(datos); setError('') }, [datos])
  useEffect(() => { supabase.from('permisos_catalogo').select('*').order('orden').then(({ data }) => setCatalogo(data || [])) }, [])
  if (!datos || !f) return null
  const tiene = (c) => f.permisos.includes(c)
  const poner = (lista) => setF({ ...f, permisos: lista })

  // Cheque principal: muestra la pestaña. Al quitarlo se quitan sus opciones (si no están en otra pestaña marcada).
  const alternarPestana = (g) => poner(tiene(g.principal) ? normalizar(f.permisos.filter((c) => c !== g.principal)) : [...f.permisos, g.principal])
  const alternarOpcion = (c) => poner(tiene(c) ? quitarOpcion(c, f.permisos) : marcarOpcion(c, f.permisos))
  const todoGrupo = (g) => poner([...new Set([...f.permisos, g.principal, ...g.extras.filter(([, , m]) => !m || s.modulo(m)).map(([c]) => c)])])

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
      const ahora = new Set(normalizar(f.permisos))
      const quitar = [...antes].filter((p) => !ahora.has(p))
      const nuevos = [...ahora].filter((p) => !antes.has(p))
      if (quitar.length) {
        const { error } = await supabase.from('rol_permisos').delete().eq('rol_id', rolId).in('permiso', quitar)
        if (error) throw convertirError(error)
      }
      if (nuevos.length) {
        const { error } = await supabase.from('rol_permisos').insert(nuevos.map((p) => ({ rol_id: rolId, permiso: p, negocio_id: s.negocio.id })))
        if (error) throw convertirError(error)
      }
      onListo()
    } catch (e) {
      setError(e.message)
    }
  }

  const pestanas = GRUPOS.filter((g) => !g.sinPestana && tiene(g.principal)).length
  return (
    <Modal abierto titulo={f.nuevo ? 'Nuevo rol' : `Permisos de ${f.nombre}`} onCerrar={onCerrar} ancho="max-w-4xl">
      <div className="space-y-3">
        {f.nuevo && <Campo etiqueta="Nombre del rol"><Input value={f.nombre} onChange={(e) => setF({ ...f, nombre: e.target.value })} autoFocus /></Campo>}
        <p className="rounded-lg bg-blue-50 px-3 py-2 text-xs text-blue-800">
          Marca las <b>pestañas</b> que verá este rol: cada pestaña ya trae lo que necesita para funcionar.
          Debajo de cada una, elige las <b>opciones adicionales</b> (acciones o información sensible, como los costos).
        </p>
        <div className="grid max-h-[60vh] gap-3 overflow-y-auto pr-1 md:grid-cols-2" data-editor-permisos>
          {GRUPOS.map((g) => {
            const activa = tiene(g.principal)
            const apagado = g.modulo && !s.modulo(g.modulo)
            return (
              <section key={g.principal} data-pestana={g.principal} className={`rounded-xl border p-3 transition-colors ${activa ? 'border-blue-300 bg-blue-50/40' : 'border-gray-200'}`}>
                <div className="flex items-start gap-3">
                  <input type="checkbox" className="mt-1 h-5 w-5 accent-blue-600" checked={activa} onChange={() => alternarPestana(g)} aria-label={g.pantalla} />
                  <div className="min-w-0 flex-1 cursor-pointer" onClick={() => alternarPestana(g)}>
                    <p className="font-semibold text-gray-800">
                      <span className="mr-1">{g.icono}</span>{g.pantalla}
                      {apagado && <span className="ml-2 rounded bg-gray-100 px-1.5 py-0.5 text-[0.7rem] font-normal text-gray-500">módulo desactivado</span>}
                    </p>
                    <p className="text-xs text-gray-500">{g.desc}</p>
                  </div>
                  {g.extras.length > 0 && (
                    <button type="button" className="shrink-0 rounded px-1.5 py-0.5 text-xs text-blue-600 hover:bg-blue-100" onClick={() => todoGrupo(g)} title="Marcar la pestaña con todas sus opciones">
                      todo
                    </button>
                  )}
                </div>
                {g.extras.length > 0 && (
                  <div className={`mt-2 space-y-1 border-l-2 pl-4 ml-2.5 ${activa ? 'border-blue-200' : 'border-gray-100'}`}>
                    {g.extras.map(([c, texto, modulo]) => {
                      const habilitada = disponible(c, f.permisos) && (!modulo || s.modulo(modulo))
                      const otras = gruposDe(c).filter((x) => x !== g.pantalla)
                      return (
                        <label key={c} data-permiso={c} className={`flex items-start gap-2 text-sm ${habilitada ? 'text-gray-700' : 'text-gray-400'}`}>
                          <input type="checkbox" className="mt-0.5" disabled={!habilitada} checked={habilitada && tiene(c)} onChange={() => alternarOpcion(c)} />
                          <span>
                            {texto}
                            {REQUISITOS[c] && <span className="text-[0.7rem] text-gray-400"> · requiere “{g.extras.find(([x]) => x === REQUISITOS[c][0])?.[1]}”</span>}
                            {otras.length > 0 && <span className="text-[0.7rem] text-gray-400"> · también en {otras.join(', ')}</span>}
                            {modulo && !s.modulo(modulo) && <span className="text-[0.7rem]"> · módulo desactivado</span>}
                          </span>
                        </label>
                      )
                    })}
                  </div>
                )}
              </section>
            )
          })}
        </div>
        <Aviso>{error}</Aviso>
        <div className="flex flex-wrap items-center justify-end gap-2">
          {base && !f.nuevo && (
            <Boton variante="secundario" className="mr-auto" onClick={restablecer} title="Volver a los permisos con los que se creó este rol">↺ Restablecer valores</Boton>
          )}
          <span className="text-xs text-gray-500">{pestanas} pestaña(s)</span>
          <Boton variante="secundario" onClick={onCerrar}>Cancelar</Boton>
          <Boton onClick={guardar} disabled={f.nuevo && !f.nombre.trim()}>Guardar</Boton>
        </div>
      </div>
    </Modal>
  )
}
