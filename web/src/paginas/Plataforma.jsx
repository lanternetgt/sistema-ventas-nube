import { useEffect, useState } from 'react'
import { supabase, rpc, convertirError } from '../lib/supabase'
import { useSesion } from '../lib/sesion'
import { enlaceNegocio, normalizarUsuario } from '../lib/negocio'
import { funcionUsuarios } from './Usuarios'
import { Aviso, Boton, Campo, Input, Modal, Select, Tarjeta } from '../componentes/ui'
import { Fondo } from '../componentes/Layout'
import { prepararImagen } from '../lib/imagenes'
import Tabla from '../componentes/Tabla'
import { fechaHora } from '../lib/formato'
import { SeguridadCuenta } from '../componentes/Mfa'

// Panel del dueño de la plataforma: alta de negocios y su primer administrador.
export default function Plataforma() {
  const s = useSesion()
  if (s.cargando) return null
  if (!s.autenticado) return <LoginPlataforma />
  if (!s.esSuper)
    return (
      <div className="mx-auto max-w-md p-6">
        <Aviso>Esta sección es solo para el administrador de la plataforma.</Aviso>
        <Boton variante="texto" onClick={s.salir}>Salir</Boton>
      </div>
    )
  return <Panel />
}

function LoginPlataforma() {
  const [correo, setCorreo] = useState('')
  const [clave, setClave] = useState('')
  const [error, setError] = useState('')
  const entrar = async (e) => {
    e.preventDefault()
    const { error } = await supabase.auth.signInWithPassword({ email: correo, password: clave })
    if (error) setError('Correo o contraseña incorrectos.')
  }
  return (
    <div className="flex min-h-screen items-center justify-center p-4">
      <form onSubmit={entrar} className="w-full max-w-sm space-y-3 rounded-2xl bg-white p-6 shadow-lg">
        <h1 className="text-lg font-semibold">Administración de la plataforma</h1>
        <Campo etiqueta="Correo"><Input type="email" value={correo} onChange={(e) => setCorreo(e.target.value)} autoFocus /></Campo>
        <Campo etiqueta="Contraseña"><Input type="password" value={clave} onChange={(e) => setClave(e.target.value)} /></Campo>
        <Aviso>{error}</Aviso>
        <Boton type="submit" className="w-full">Entrar</Boton>
        <a href="./" className="block text-center text-xs text-gray-400">Volver</a>
      </form>
    </div>
  )
}

function Panel() {
  const s = useSesion()
  const [negocios, setNegocios] = useState([])
  const [f, setF] = useState({ codigo: '', nombre: '', telefono: '', direccion: '', color_primario: '#2563eb', admin_usuario: 'admin', admin_nombre: '', admin_password: '' })
  const [msg, setMsg] = useState({})
  const [trabajando, setTrabajando] = useState(false)
  const [marca, setMarca] = useState(null)
  const [nuevoAdmin, setNuevoAdmin] = useState(null)
  const [errorLista, setErrorLista] = useState('')
  const [respaldos, setRespaldos] = useState({}) // negocio_id → { ultimo, total }
  const [planes, setPlanes] = useState([])
  const [conteo, setConteo] = useState({}) // negocio_id → { activos, total }
  const [verUsuarios, setVerUsuarios] = useState(null)
  const [verSucursales, setVerSucursales] = useState(null)
  const cargar = () => {
    supabase.from('planes').select('*').order('max_usuarios').then(({ data }) => setPlanes(data || []))
    supabase.rpc('sa_conteo_usuarios').then(({ data }) => setConteo(Object.fromEntries((data || []).map((r) => [r.negocio_id, r]))))
    supabase
      .from('negocios')
      .select('*')
      .order('created_at', { ascending: false })
      .then(({ data, error }) => {
        setNegocios(data || [])
        setErrorLista(error ? `No se pudo leer la lista de negocios: ${error.message}` : '')
      })
    supabase.rpc('ultimos_respaldos').then(({ data }) => setRespaldos(Object.fromEntries((data || []).map((r) => [r.negocio_id, r]))))
  }
  useEffect(() => { cargar() }, [])
  const c = (k) => (e) => setF({ ...f, [k]: e.target.value })

  const crear = async () => {
    setMsg({})
    setTrabajando(true)
    try {
      if (!/^[a-z0-9][a-z0-9-]{1,30}$/.test(f.codigo)) throw new Error('El código solo admite minúsculas, números y guiones (ej. ferreteria-bethesda)')
      if (f.admin_password.length < 6) throw new Error('La contraseña del administrador debe tener al menos 6 caracteres')
      const r = await rpc('crear_negocio', { p: { codigo: f.codigo, nombre: f.nombre, telefono: f.telefono, direccion: f.direccion, color_primario: f.color_primario } })
      try {
        await funcionUsuarios({ accion: 'crear', negocio_id: r.negocio_id, usuario: normalizarUsuario(f.admin_usuario), nombre: f.admin_nombre || 'Administrador', password: f.admin_password, rol_id: r.rol_admin_id, sucursal_id: r.sucursal_id, todas_sucursales: true })
      } catch (e) {
        cargar()
        throw new Error(`El negocio se creó, pero no su administrador: ${e.message}. Cuando lo corrijas, usa "👤 Crear administrador" en la lista.`)
      }
      setMsg({ ok: `Negocio creado. Enlace: ${enlaceNegocio(f.codigo)} — usuario: ${normalizarUsuario(f.admin_usuario)}` })
      setF({ ...f, codigo: '', nombre: '', telefono: '', direccion: '', admin_password: '' })
      cargar()
    } catch (e) {
      setMsg({ error: convertirError(e).message })
    } finally {
      setTrabajando(false)
    }
  }

  const alternar = async (n) => {
    await supabase.from('negocios').update({ activo: !n.activo }).eq('id', n.id)
    cargar()
  }
  const cambiarPlan = async (n, planId) => {
    const { error } = await supabase.from('negocios').update({ plan_id: planId || null }).eq('id', n.id)
    if (error) setErrorLista(`No se pudo cambiar el plan: ${error.message}`)
    cargar()
  }
  const alternarRespaldo = async (n) => {
    const { error } = await supabase.from('negocios').update({ respaldo_habilitado: !n.respaldo_habilitado }).eq('id', n.id)
    if (error) setErrorLista(`No se pudo cambiar el respaldo: ${error.message}`)
    cargar()
  }

  return (
    <div className="mx-auto max-w-6xl space-y-4 p-4">
      <Fondo />
      <div className="flex items-center justify-between">
        <h1 className="text-xl font-semibold">Plataforma — negocios</h1>
        <Boton variante="secundario" onClick={s.salir}>Salir</Boton>
      </div>
      <SeguridadCuenta />
      <Tarjeta titulo="Nuevo negocio">
        <div className="grid gap-3 sm:grid-cols-3">
          <Campo etiqueta="Código (va en el enlace)" ayuda="ej. ferreteria-bethesda"><Input value={f.codigo} onChange={(e) => setF({ ...f, codigo: e.target.value.toLowerCase().replace(/[^a-z0-9-]/g, '') })} /></Campo>
          <Campo etiqueta="Nombre"><Input value={f.nombre} onChange={c('nombre')} /></Campo>
          <Campo etiqueta="Color"><Input type="color" value={f.color_primario} onChange={c('color_primario')} className="h-10 p-1" /></Campo>
          <Campo etiqueta="Teléfono"><Input value={f.telefono} onChange={c('telefono')} /></Campo>
          <Campo etiqueta="Dirección" className="sm:col-span-2"><Input value={f.direccion} onChange={c('direccion')} /></Campo>
          <Campo etiqueta="Usuario administrador"><Input value={f.admin_usuario} onChange={c('admin_usuario')} /></Campo>
          <Campo etiqueta="Nombre del administrador"><Input value={f.admin_nombre} onChange={c('admin_nombre')} /></Campo>
          <Campo etiqueta="Contraseña inicial"><Input value={f.admin_password} onChange={c('admin_password')} /></Campo>
        </div>
        <div className="mt-3 flex items-center justify-between gap-3">
          <div className="flex-1"><Aviso>{msg.error}</Aviso><Aviso tipo="ok">{msg.ok}</Aviso></div>
          <Boton onClick={crear} disabled={trabajando || !f.codigo || !f.nombre}>{trabajando ? 'Creando…' : 'Crear negocio'}</Boton>
        </div>
      </Tarjeta>
      <Tarjeta titulo="Negocios" acciones={<Boton variante="secundario" onClick={cargar}>↻ Actualizar</Boton>}>
        {errorLista && <div className="mb-3"><Aviso>{errorLista}</Aviso></div>}
        <Tabla className="w-full text-sm">
          <thead className="bg-gray-100 text-left text-sm text-gray-600"><tr><th className="px-2 py-2">Logo</th><th className="py-2">Código</th><th>Nombre</th><th>Imagen</th><th>Plan</th><th>Usuarios</th><th>Enlace</th><th>Respaldo</th><th>Estado</th></tr></thead>
          <tbody>
            {negocios.map((n) => (
              <tr key={n.id} className="border-t">
                <td className="px-2 py-1.5"><img src={n.logo_url || './icono.svg'} alt="" className="h-8 w-8 object-contain" /></td>
                <td className="py-1.5 font-medium">{n.codigo}</td>
                <td>{n.nombre}</td>
                <td><Boton variante="texto" onClick={() => setMarca(n)}>🎨 Logo y fondo</Boton></td>
                <td>
                  <Select value={n.plan_id || ''} onChange={(e) => cambiarPlan(n, e.target.value)} className="py-1 text-sm" data-plan={n.codigo}>
                    <option value="">Sin límite</option>
                    {planes.filter((p) => p.activo || p.id === n.plan_id).map((p) => <option key={p.id} value={p.id}>{p.nombre} ({p.max_usuarios} u{p.max_sucursales ? ` · ${p.max_sucursales} suc` : ''})</option>)}
                  </Select>
                </td>
                <td className="whitespace-nowrap">
                  {(() => {
                    const pl = planes.find((p) => p.id === n.plan_id)
                    const max = pl?.max_usuarios
                    const act = Number(conteo[n.id]?.activos || 0)
                    const maxS = pl?.max_sucursales
                    const actS = Number(conteo[n.id]?.sucursales_activas || 0)
                    return (
                      <>
                        <Boton variante="texto" onClick={() => setVerUsuarios(n)} title="Ver y gestionar los usuarios de este negocio">
                          👥 <span className={max && act >= max ? 'font-semibold text-amber-700' : ''}>{act}{max ? ` de ${max}` : ''}</span> activos
                        </Boton>
                        <div>
                          <Boton variante="texto" onClick={() => setVerSucursales(n)} title="Ver y gestionar las sucursales de este negocio" data-sucursales={n.codigo}>
                            🏪 <span className={maxS && actS >= maxS ? 'font-semibold text-amber-700' : ''}>{actS}{maxS ? ` de ${maxS}` : ''}</span> sucursal{actS === 1 ? '' : 'es'}
                          </Boton>
                        </div>
                      </>
                    )
                  })()}
                  <div><Boton variante="texto" onClick={() => setNuevoAdmin(n)}>👤 Crear administrador</Boton></div>
                </td>
                <td><Boton variante="texto" onClick={() => navigator.clipboard.writeText(enlaceNegocio(n.codigo))}>Copiar enlace</Boton></td>
                <td>
                  <Boton
                    variante="texto"
                    onClick={() => alternarRespaldo(n)}
                    title={n.respaldo_habilitado ? 'Clic para bloquear la descarga de respaldos' : 'Clic para permitir la descarga de respaldos'}
                  >
                    {n.respaldo_habilitado ? '✅ Permitido' : '🔒 Bloqueado'}
                  </Boton>
                  {respaldos[n.id] && (
                    <div className="text-xs text-gray-400" title={`${respaldos[n.id].total} descarga(s) en total`}>
                      último: {fechaHora(respaldos[n.id].ultimo)}
                    </div>
                  )}
                </td>
                <td><Boton variante="texto" onClick={() => alternar(n)}>{n.activo ? 'Activo' : 'Inactivo'}</Boton></td>
              </tr>
            ))}
            {!negocios.length && !errorLista && (
              <tr><td colSpan={9} className="py-6 text-center text-gray-500">Todavía no hay negocios registrados.</td></tr>
            )}
          </tbody>
        </Tabla>
      </Tarjeta>
      <Planes planes={planes} negocios={negocios} onCambio={cargar} />
      <CrearAdmin negocio={nuevoAdmin} onCerrar={() => { setNuevoAdmin(null); cargar() }} />
      <SucursalesNegocio negocio={verSucursales} plan={planes.find((p) => p.id === verSucursales?.plan_id)} onCerrar={() => { setVerSucursales(null); cargar() }} />
      <UsuariosNegocio negocio={verUsuarios} plan={planes.find((p) => p.id === verUsuarios?.plan_id)} onCerrar={() => { setVerUsuarios(null); cargar() }} />
      <EditarMarca negocio={marca} onCerrar={() => setMarca(null)} onListo={() => { setMarca(null); cargar() }} />
    </div>
  )
}

// Logo, fondo, color y eslogan de un negocio (solo el superadmin)
function EditarMarca({ negocio, onCerrar, onListo }) {
  const [f, setF] = useState(null)
  const [subiendo, setSubiendo] = useState('')
  const [error, setError] = useState('')
  useEffect(() => {
    setError('')
    setF(negocio ? { logo_url: negocio.logo_url || '', fondo_url: negocio.fondo_url || '', color_primario: negocio.color_primario || '#2563eb', eslogan: negocio.eslogan || '' } : null)
  }, [negocio])
  if (!negocio || !f) return null

  const subir = async (tipo, archivo) => {
    if (!archivo) return
    setError('')
    setSubiendo(tipo)
    try {
      const esLogo = tipo === 'logo'
      const blob = await prepararImagen(archivo, esLogo ? { maxLado: 512, tipo: 'image/png' } : { maxLado: 1920, tipo: 'image/jpeg', calidad: 0.8 })
      // Siempre se sube la imagen redibujada (PNG o JPG), nunca el archivo original
      const ext = esLogo ? 'png' : 'jpg'
      const ruta = `${negocio.id}/${tipo}-${Date.now()}.${ext}`
      const { error: e } = await supabase.storage.from('marcas').upload(ruta, blob, { contentType: esLogo ? 'image/png' : 'image/jpeg', cacheControl: '31536000' })
      if (e) throw e
      const { data } = supabase.storage.from('marcas').getPublicUrl(ruta)
      setF((x) => ({ ...x, [esLogo ? 'logo_url' : 'fondo_url']: data.publicUrl }))
    } catch (e) {
      setError(convertirError(e).message)
    } finally {
      setSubiendo('')
    }
  }

  const guardar = async () => {
    const { error: e } = await supabase
      .from('negocios')
      .update({ logo_url: f.logo_url || null, fondo_url: f.fondo_url || null, color_primario: f.color_primario, eslogan: f.eslogan || null })
      .eq('id', negocio.id)
    if (e) return setError(convertirError(e).message)
    onListo()
  }

  return (
    <Modal abierto titulo={`Imagen de ${negocio.nombre}`} onCerrar={onCerrar} ancho="max-w-2xl">
      <div className="space-y-4">
        <div className="relative h-40 overflow-hidden rounded-xl border">
          {f.fondo_url ? (
            <div className="absolute inset-0 bg-cover bg-center opacity-50 blur-sm" style={{ backgroundImage: `url('${f.fondo_url}')` }} />
          ) : (
            <div className="absolute inset-0 bg-gradient-to-br from-blue-50 to-indigo-100" />
          )}
          <div className="relative m-4 flex items-center gap-3 rounded-lg bg-white/90 p-3 shadow">
            <img src={f.logo_url || './icono.svg'} alt="" className="h-12 w-12 object-contain" />
            <div>
              <div className="text-lg font-bold text-gray-800">{negocio.nombre}</div>
              <div className="text-sm italic text-gray-500">{f.eslogan || 'Sistema de Ventas'}</div>
            </div>
          </div>
        </div>
        <div className="grid gap-4 sm:grid-cols-2">
          <Campo etiqueta="Logo" ayuda="PNG con fondo transparente, cuadrado. Se reduce a 512 px; los SVG se convierten a PNG por seguridad.">
            <input type="file" accept="image/png,image/jpeg,image/webp,image/svg+xml" onChange={(e) => subir('logo', e.target.files[0])} className="text-sm" />
          </Campo>
          <Campo etiqueta="Fondo" ayuda="Foto horizontal. Se reduce a 1920 px y se muestra difuminada.">
            <input type="file" accept="image/png,image/jpeg,image/webp" onChange={(e) => subir('fondo', e.target.files[0])} className="text-sm" />
          </Campo>
          <Campo etiqueta="Eslogan" ayuda="Aparece al pie del Panel de Control">
            <Input value={f.eslogan} onChange={(e) => setF({ ...f, eslogan: e.target.value })} placeholder="Productos y Servicios de Calidad" />
          </Campo>
          <Campo etiqueta="Color (detalles y botón de instalar)">
            <Input type="color" value={f.color_primario} onChange={(e) => setF({ ...f, color_primario: e.target.value })} className="h-10 p-1" />
          </Campo>
        </div>
        <div className="flex gap-4 text-sm">
          {f.logo_url && <Boton variante="texto" onClick={() => setF({ ...f, logo_url: '' })}>Quitar logo</Boton>}
          {f.fondo_url && <Boton variante="texto" onClick={() => setF({ ...f, fondo_url: '' })}>Quitar fondo</Boton>}
        </div>
        {subiendo && <p className="text-sm text-gray-500">Subiendo {subiendo}…</p>}
        <Aviso>{error}</Aviso>
        <div className="flex justify-end gap-2">
          <Boton variante="secundario" onClick={onCerrar}>Cancelar</Boton>
          <Boton onClick={guardar} disabled={Boolean(subiendo)}>Guardar</Boton>
        </div>
      </div>
    </Modal>
  )
}

// Crea un usuario Administrador para un negocio que ya existe
function CrearAdmin({ negocio, onCerrar }) {
  const [f, setF] = useState({ usuario: 'admin', nombre: '', password: '' })
  const [msg, setMsg] = useState({})
  const [trabajando, setTrabajando] = useState(false)
  useEffect(() => { setF({ usuario: 'admin', nombre: '', password: '' }); setMsg({}) }, [negocio])
  if (!negocio) return null
  const crear = async () => {
    setMsg({})
    setTrabajando(true)
    try {
      if (f.password.length < 6) throw new Error('La contraseña debe tener al menos 6 caracteres')
      const u = normalizarUsuario(f.usuario)
      await funcionUsuarios({ accion: 'crear', negocio_id: negocio.id, usuario: u, nombre: f.nombre || 'Administrador', password: f.password, rol_nombre: 'Administrador', todas_sucursales: true })
      setMsg({ ok: `Listo. Enlace: ${enlaceNegocio(negocio.codigo)} — usuario: ${u}` })
    } catch (e) {
      setMsg({ error: e.message })
    } finally {
      setTrabajando(false)
    }
  }
  return (
    <Modal abierto titulo={`Administrador de ${negocio.nombre}`} onCerrar={onCerrar} ancho="max-w-md">
      <div className="space-y-4">
        <Campo etiqueta="Usuario" ayuda={f.usuario ? `Entrará como: ${normalizarUsuario(f.usuario)}` : ''}><Input value={f.usuario} onChange={(e) => setF({ ...f, usuario: e.target.value })} /></Campo>
        <Campo etiqueta="Nombre completo"><Input value={f.nombre} onChange={(e) => setF({ ...f, nombre: e.target.value })} /></Campo>
        <Campo etiqueta="Contraseña inicial"><Input value={f.password} onChange={(e) => setF({ ...f, password: e.target.value })} /></Campo>
        <Aviso>{msg.error}</Aviso>
        <Aviso tipo="ok">{msg.ok}</Aviso>
        <div className="flex justify-end gap-2">
          <Boton variante="secundario" onClick={onCerrar}>Cerrar</Boton>
          <Boton onClick={crear} disabled={trabajando || !f.usuario}>{trabajando ? 'Creando…' : 'Crear administrador'}</Boton>
        </div>
      </div>
    </Modal>
  )
}

// Catálogo de planes: nombre y máximo de usuarios activos
function Planes({ planes, negocios, onCambio }) {
  const vacio = { nombre: '', max_usuarios: '', max_sucursales: '', notas: '' }
  const [f, setF] = useState(vacio)
  const [editando, setEditando] = useState(null) // id del plan que se edita
  const [error, setError] = useState('')
  const usoDe = (id) => negocios.filter((n) => n.plan_id === id).length
  const guardar = async () => {
    setError('')
    const max = Math.round(Number(f.max_usuarios))
    if (!f.nombre.trim()) return setError('Escribe el nombre del plan')
    if (!(max >= 1 && max <= 10000)) return setError('El máximo de usuarios debe estar entre 1 y 10000')
    const maxS = String(f.max_sucursales).trim() === '' ? null : Math.round(Number(f.max_sucursales))
    if (maxS !== null && !(maxS >= 1 && maxS <= 1000)) return setError('El máximo de sucursales debe estar entre 1 y 1000, o vacío para no limitar')
    const datos = { nombre: f.nombre.trim(), max_usuarios: max, max_sucursales: maxS, notas: f.notas || null }
    const { error } = editando
      ? await supabase.from('planes').update(datos).eq('id', editando)
      : await supabase.from('planes').insert(datos)
    if (error) return setError(/duplicate|unique/i.test(error.message) ? 'Ya existe un plan con ese nombre' : error.message)
    setF(vacio)
    setEditando(null)
    onCambio()
  }
  const alternar = async (p) => {
    const { error } = await supabase.from('planes').update({ activo: !p.activo }).eq('id', p.id)
    if (error) setError(error.message)
    onCambio()
  }
  return (
    <Tarjeta titulo="Planes">
      <p className="mb-3 text-sm text-gray-500">Cada plan limita los usuarios y las sucursales <b>activos</b> de un negocio (desactivar uno libera su lugar). Un negocio sin plan no tiene límite, y un plan sin máximo de sucursales no las limita. Si bajas el límite, nadie se desactiva: solo no se podrán crear ni activar más usuarios hasta quedar dentro.</p>
      <Tabla className="w-full text-sm">
        <thead className="bg-gray-100 text-left text-sm text-gray-600"><tr><th className="px-2 py-2">Plan</th><th>Usuarios activos</th><th>Sucursales activas</th><th>Negocios</th><th>Notas</th><th>Estado</th><th /></tr></thead>
        <tbody>
          {planes.map((p) => (
            <tr key={p.id} className={`border-t ${p.activo ? '' : 'text-gray-400'}`}>
              <td className="px-2 py-1.5 font-medium">{p.nombre}</td>
              <td>hasta {p.max_usuarios}</td>
              <td>{p.max_sucursales ? `hasta ${p.max_sucursales}` : 'sin límite'}</td>
              <td>{usoDe(p.id)}</td>
              <td className="text-gray-500">{p.notas || ''}</td>
              <td><Boton variante="texto" onClick={() => alternar(p)} title={p.activo ? 'Clic para dejar de ofrecerlo (los negocios que lo tienen lo conservan)' : 'Clic para volver a ofrecerlo'}>{p.activo ? 'Disponible' : 'Retirado'}</Boton></td>
              <td className="text-right"><Boton variante="texto" onClick={() => { setEditando(p.id); setF({ nombre: p.nombre, max_usuarios: String(p.max_usuarios), max_sucursales: p.max_sucursales ? String(p.max_sucursales) : '', notas: p.notas || '' }); setError('') }}>Editar</Boton></td>
            </tr>
          ))}
          {!planes.length && <tr><td colSpan={7} className="py-4 text-center text-gray-500">Sin planes: todos los negocios trabajan sin límite de usuarios ni sucursales.</td></tr>}
        </tbody>
      </Tabla>
      <div className="mt-3 grid items-end gap-3 sm:grid-cols-[1fr_9rem_9rem_1fr_auto]" data-form-plan>
        <Campo etiqueta={editando ? 'Nombre del plan (editando)' : 'Nuevo plan'}><Input value={f.nombre} onChange={(e) => setF({ ...f, nombre: e.target.value })} placeholder="Ej.: Básico" /></Campo>
        <Campo etiqueta="Máx. usuarios activos"><Input type="number" min="1" max="10000" value={f.max_usuarios} onChange={(e) => setF({ ...f, max_usuarios: e.target.value })} /></Campo>
        <Campo etiqueta="Máx. sucursales activas"><Input type="number" min="1" max="1000" value={f.max_sucursales} onChange={(e) => setF({ ...f, max_sucursales: e.target.value })} placeholder="Sin límite" /></Campo>
        <Campo etiqueta="Notas"><Input value={f.notas} onChange={(e) => setF({ ...f, notas: e.target.value })} placeholder="Precio, condiciones…" /></Campo>
        <div className="flex gap-2">
          {editando && <Boton variante="secundario" onClick={() => { setEditando(null); setF(vacio); setError('') }}>Cancelar</Boton>}
          <Boton onClick={guardar}>{editando ? 'Guardar' : '+ Crear plan'}</Boton>
        </div>
      </div>
      <div className="mt-2"><Aviso>{error}</Aviso></div>
    </Tarjeta>
  )
}

// Usuarios de un negocio: cambiar nombre de usuario, restablecer contraseña, activar o desactivar
function UsuariosNegocio({ negocio, plan, onCerrar }) {
  const [lista, setLista] = useState(null)
  const [error, setError] = useState('')
  const [ok, setOk] = useState('')
  const [accion, setAccion] = useState(null) // { tipo: 'usuario' | 'password', u, valor }
  const [trabajando, setTrabajando] = useState(false)
  const cargar = () => {
    if (!negocio) return
    rpc('sa_usuarios', { p_negocio: negocio.id }).then(setLista).catch((e) => setError(e.message))
  }
  useEffect(() => { setLista(null); setError(''); setOk(''); setAccion(null); cargar() }, [negocio?.id])
  if (!negocio) return null
  const activos = (lista || []).filter((u) => u.activo).length
  const adminsActivos = (lista || []).filter((u) => u.activo && u.es_admin).length

  const ejecutar = async (fn, mensaje) => {
    setError('')
    setOk('')
    setTrabajando(true)
    try {
      await fn()
      setOk(mensaje)
      setAccion(null)
      cargar()
    } catch (e) {
      setError(convertirError(e).message)
    } finally {
      setTrabajando(false)
    }
  }
  const guardarAccion = () => {
    const { tipo, u, valor } = accion
    if (tipo === 'usuario') {
      const nuevo = normalizarUsuario(valor)
      return ejecutar(() => rpc('sa_cambiar_usuario', { p_usuario: u.id, p_nuevo: nuevo }), `${u.nombre} ahora entra como "${nuevo}" (misma contraseña).`)
    }
    if (valor.length < 6) return setError('La contraseña debe tener al menos 6 caracteres')
    return ejecutar(() => funcionUsuarios({ accion: 'password', usuario_id: u.id, password: valor }), `Contraseña de ${u.usuario} restablecida. Compártela por un medio seguro.`)
  }
  const alternar = (u) =>
    ejecutar(() => funcionUsuarios({ accion: u.activo ? 'desactivar' : 'activar', usuario_id: u.id }), `${u.usuario} ${u.activo ? 'desactivado' : 'activado'}.`)

  return (
    <Modal abierto titulo={`Usuarios de ${negocio.nombre}`} onCerrar={onCerrar} ancho="max-w-4xl">
      <div className="space-y-4" data-usuarios-negocio>
        <p className="text-sm text-gray-600">
          Activos: <b>{lista ? activos : '…'}{plan ? ` de ${plan.max_usuarios}` : ''}</b>{plan ? ` (plan ${plan.nombre})` : ' (sin límite)'}.
          Aquí se cambia el nombre de usuario y la contraseña de los administradores; las demás contraseñas también las puede cambiar el negocio.
        </p>
        <Aviso>{error}</Aviso>
        <Aviso tipo="ok">{ok}</Aviso>
        <div className="overflow-x-auto rounded-xl border">
          <Tabla className="w-full text-sm" exportar={`Usuarios ${negocio.codigo}`}>
            <thead className="bg-gray-100 text-left text-sm text-gray-600">
              <tr><th className="px-3 py-2">Usuario</th><th>Nombre</th><th>Rol</th><th>Estado</th><th>Último acceso</th><th className="text-right">Acciones</th></tr>
            </thead>
            <tbody>
              {(lista || []).map((u) => {
                const ultimoAdmin = u.es_admin && u.activo && adminsActivos <= 1
                return (
                  <tr key={u.id} className={`border-t ${u.activo ? '' : 'text-gray-400'}`}>
                    <td className="px-3 py-1.5 font-medium">{u.usuario}</td>
                    <td>{u.nombre}</td>
                    <td>{u.rol || '—'}{u.es_admin && ' 👑'}</td>
                    <td>{u.activo ? 'Activo' : 'Inactivo'}</td>
                    <td className="whitespace-nowrap">{u.ultimo_acceso ? fechaHora(u.ultimo_acceso) : 'Nunca'}</td>
                    <td className="whitespace-nowrap text-right">
                      <Boton variante="texto" onClick={() => { setAccion({ tipo: 'usuario', u, valor: u.usuario }); setError(''); setOk('') }}>✏️ Usuario</Boton>
                      <Boton variante="texto" onClick={() => { setAccion({ tipo: 'password', u, valor: '' }); setError(''); setOk('') }}>🔑 Contraseña</Boton>
                      <Boton variante="texto" disabled={trabajando || ultimoAdmin} title={ultimoAdmin ? 'Es el único administrador activo del negocio' : ''} onClick={() => alternar(u)}>
                        {u.activo ? 'Desactivar' : 'Activar'}
                      </Boton>
                    </td>
                  </tr>
                )
              })}
              {lista && !lista.length && <tr><td colSpan={6} className="py-6 text-center text-gray-500">Este negocio no tiene usuarios.</td></tr>}
              {!lista && !error && <tr><td colSpan={6} className="py-6 text-center text-gray-500">Cargando…</td></tr>}
            </tbody>
          </Tabla>
        </div>

        {accion && (
          <div className="rounded-xl border border-blue-200 bg-blue-50 p-3" data-accion-usuario>
            <p className="mb-2 text-sm font-medium text-blue-900">
              {accion.tipo === 'usuario'
                ? `Nuevo nombre de usuario para ${accion.u.nombre} (con él inicia sesión; la contraseña no cambia)`
                : `Nueva contraseña para ${accion.u.usuario}${accion.u.es_admin ? ' (administrador)' : ''}`}
            </p>
            <div className="flex flex-wrap items-end gap-2">
              <Input
                autoFocus
                className="max-w-xs"
                value={accion.valor}
                onChange={(e) => setAccion({ ...accion, valor: e.target.value })}
                onKeyDown={(e) => e.key === 'Enter' && guardarAccion()}
                autoComplete="off"
              />
              {accion.tipo === 'usuario' && accion.valor && normalizarUsuario(accion.valor) !== accion.valor && (
                <span className="text-xs text-gray-500">Entrará como: {normalizarUsuario(accion.valor)}</span>
              )}
              <Boton variante="secundario" onClick={() => setAccion(null)}>Cancelar</Boton>
              <Boton onClick={guardarAccion} disabled={trabajando || !accion.valor.trim()}>{trabajando ? 'Guardando…' : 'Guardar'}</Boton>
            </div>
          </div>
        )}
        <div className="flex justify-end"><Boton variante="secundario" onClick={onCerrar}>Cerrar</Boton></div>
      </div>
    </Modal>
  )
}

// Sucursales de un negocio: activar, inactivar y eliminar (solo si nunca se usó)
function SucursalesNegocio({ negocio, plan, onCerrar }) {
  const [lista, setLista] = useState(null)
  const [error, setError] = useState('')
  const [ok, setOk] = useState('')
  const [borrar, setBorrar] = useState(null)
  const [trabajando, setTrabajando] = useState(false)
  const cargar = () => {
    if (!negocio) return
    rpc('sa_sucursales', { p_negocio: negocio.id }).then(setLista).catch((e) => setError(e.message))
  }
  useEffect(() => { setLista(null); setError(''); setOk(''); setBorrar(null); cargar() }, [negocio?.id])
  if (!negocio) return null
  const activas = (lista || []).filter((x) => x.activo).length
  const ejecutar = async (fn, mensaje) => {
    setError('')
    setOk('')
    setTrabajando(true)
    try {
      await fn()
      setOk(mensaje)
      setBorrar(null)
      cargar()
    } catch (e) {
      setError(convertirError(e).message)
    } finally {
      setTrabajando(false)
    }
  }
  return (
    <Modal abierto titulo={`Sucursales de ${negocio.nombre}`} onCerrar={onCerrar} ancho="max-w-4xl">
      <div className="space-y-4" data-sucursales-negocio>
        <p className="text-sm text-gray-600">
          Activas: <b>{lista ? activas : '…'}{plan?.max_sucursales ? ` de ${plan.max_sucursales}` : ''}</b>
          {plan ? ` (plan ${plan.nombre}${plan.max_sucursales ? '' : ', sin límite de sucursales'})` : ' (sin límite)'}.
          Solo se elimina una sucursal que nunca se usó; si tiene historial, inactívala.
        </p>
        <Aviso>{error}</Aviso>
        <Aviso tipo="ok">{ok}</Aviso>
        <div className="overflow-x-auto rounded-xl border">
          <Tabla className="w-full text-sm" exportar={`Sucursales ${negocio.codigo}`}>
            <thead className="bg-gray-100 text-left text-sm text-gray-600">
              <tr><th className="px-3 py-2">Sucursal</th><th>Dirección</th><th>Teléfonos</th><th>Estado</th><th>Uso</th><th className="text-right">Acciones</th></tr>
            </thead>
            <tbody>
              {(lista || []).map((x) => (
                <tr key={x.id} className={`border-t ${x.activo ? '' : 'text-gray-400'}`}>
                  <td className="px-3 py-1.5 font-medium">{x.nombre}{x.es_principal && <span className="text-xs font-normal text-gray-500"> (principal)</span>}{x.nombre_comercial && <div className="text-xs font-normal text-blue-600">como «{x.nombre_comercial}»</div>}</td>
                  <td>{x.direccion || '—'}</td>
                  <td>{x.telefono || '—'}</td>
                  <td>{x.activo ? 'Activa' : 'Inactiva'}</td>
                  <td className="max-w-xs text-xs text-gray-500">{x.es_principal ? '—' : x.uso || 'Sin uso'}</td>
                  <td className="whitespace-nowrap text-right">
                    {!x.es_principal && (
                      <Boton variante="texto" disabled={trabajando} onClick={() => ejecutar(() => rpc('sa_activar_sucursal', { p_sucursal: x.id, p_activo: !x.activo }), `${x.nombre} ${x.activo ? 'inactivada' : 'activada'}.`)}>
                        {x.activo ? 'Inactivar' : 'Activar'}
                      </Boton>
                    )}
                    {x.eliminable && <Boton variante="texto" disabled={trabajando} onClick={() => setBorrar(x)}>🗑️ Eliminar</Boton>}
                  </td>
                </tr>
              ))}
              {!lista && !error && <tr><td colSpan={6} className="py-6 text-center text-gray-500">Cargando…</td></tr>}
            </tbody>
          </Tabla>
        </div>
        {borrar && (
          <div className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-red-200 bg-red-50 p-3 text-sm text-red-800" data-confirmar-eliminar>
            <span>¿Eliminar definitivamente <b>{borrar.nombre}</b>? Nunca se ha usado; queda registrado en la auditoría del negocio.</span>
            <span className="flex gap-2">
              <Boton variante="secundario" onClick={() => setBorrar(null)}>Cancelar</Boton>
              <Boton variante="peligro" disabled={trabajando} onClick={() => ejecutar(() => rpc('eliminar_sucursal', { p_sucursal: borrar.id }), `Sucursal ${borrar.nombre} eliminada.`)}>🗑️ Eliminar</Boton>
            </span>
          </div>
        )}
        <div className="flex justify-end"><Boton variante="secundario" onClick={onCerrar}>Cerrar</Boton></div>
      </div>
    </Modal>
  )
}
