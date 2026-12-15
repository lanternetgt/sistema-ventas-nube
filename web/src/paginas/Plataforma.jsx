import { useEffect, useState } from 'react'
import { supabase, rpc, convertirError } from '../lib/supabase'
import { useSesion } from '../lib/sesion'
import { enlaceNegocio, normalizarUsuario } from '../lib/negocio'
import { funcionUsuarios } from './Usuarios'
import { Aviso, Boton, Campo, Input, Modal, Tarjeta } from '../componentes/ui'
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
  const cargar = () => {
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
  const alternarRespaldo = async (n) => {
    const { error } = await supabase.from('negocios').update({ respaldo_habilitado: !n.respaldo_habilitado }).eq('id', n.id)
    if (error) setErrorLista(`No se pudo cambiar el respaldo: ${error.message}`)
    cargar()
  }

  return (
    <div className="mx-auto max-w-5xl space-y-4 p-4">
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
          <thead className="bg-gray-100 text-left text-sm text-gray-600"><tr><th className="px-2 py-2">Logo</th><th className="py-2">Código</th><th>Nombre</th><th>Imagen</th><th>Usuarios</th><th>Enlace</th><th>Respaldo</th><th>Estado</th></tr></thead>
          <tbody>
            {negocios.map((n) => (
              <tr key={n.id} className="border-t">
                <td className="px-2 py-1.5"><img src={n.logo_url || './icono.svg'} alt="" className="h-8 w-8 object-contain" /></td>
                <td className="py-1.5 font-medium">{n.codigo}</td>
                <td>{n.nombre}</td>
                <td><Boton variante="texto" onClick={() => setMarca(n)}>🎨 Logo y fondo</Boton></td>
                <td><Boton variante="texto" onClick={() => setNuevoAdmin(n)}>👤 Crear administrador</Boton></td>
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
              <tr><td colSpan={8} className="py-6 text-center text-gray-500">Todavía no hay negocios registrados.</td></tr>
            )}
          </tbody>
        </Tabla>
      </Tarjeta>
      <CrearAdmin negocio={nuevoAdmin} onCerrar={() => setNuevoAdmin(null)} />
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
      const ext = archivo.type === 'image/svg+xml' ? 'svg' : esLogo ? 'png' : 'jpg'
      const ruta = `${negocio.id}/${tipo}-${Date.now()}.${ext}`
      const { error: e } = await supabase.storage.from('marcas').upload(ruta, blob, { contentType: blob.type || archivo.type, cacheControl: '31536000' })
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
          <Campo etiqueta="Logo" ayuda="PNG con fondo transparente, cuadrado. Se reduce a 512 px.">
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
