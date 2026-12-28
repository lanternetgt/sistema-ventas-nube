import { useEffect, useState } from 'react'
import { supabase, rpc, configurado } from '../lib/supabase'
import { aplicarMarca, codigoNegocioActual, correoInterno, instalar, olvidarNegocio, puedeInstalar } from '../lib/negocio'

// Igual al login del sistema anterior: fondo del negocio difuminado, tarjeta blanca, logo grande.
export default function Login() {
  const [codigo, setCodigo] = useState(codigoNegocioActual())
  const [negocio, setNegocio] = useState(null)
  const [buscando, setBuscando] = useState(Boolean(codigo))
  const [usuario, setUsuario] = useState('')
  const [clave, setClave] = useState('')
  const [error, setError] = useState('')
  const [aviso] = useState(() => { const a = sessionStorage.getItem('aviso_entrada') || ''; sessionStorage.removeItem('aviso_entrada'); return a })
  const [entrando, setEntrando] = useState(false)
  const [codigoManual, setCodigoManual] = useState('')

  useEffect(() => {
    if (!codigo || !configurado) return setBuscando(false)
    setBuscando(true)
    rpc('negocio_publico', { p_codigo: codigo })
      .then((r) => {
        const n = r?.[0]
        if (n) {
          setNegocio(n)
          aplicarMarca(n)
        } else {
          setNegocio(null)
          setError('El enlace de este negocio no es válido o el negocio está inactivo.')
        }
      })
      .catch((e) => setError(e.message))
      .finally(() => setBuscando(false))
  }, [codigo])

  const entrar = async (e) => {
    e.preventDefault()
    setEntrando(true)
    setError('')
    const { error: err } = await supabase.auth.signInWithPassword({ email: correoInterno(usuario, codigo), password: clave })
    if (err) {
      setError(/invalid/i.test(err.message) ? 'Usuario o contraseña incorrectos.' : err.message)
      setClave('')
    }
    setEntrando(false)
  }

  const input = 'w-full px-4 py-3 border border-gray-300 rounded-lg focus:ring-2 focus:ring-blue-500 focus:border-transparent outline-none transition-all bg-white/80'

  return (
    <div className="flex min-h-screen items-center justify-center p-4">
      {/* Fondo de imagen con efecto difuminado */}
      <div className="fixed inset-0 z-0 overflow-hidden">
        {negocio?.fondo_url ? (
          <>
            <img src={negocio.fondo_url} alt="" className="h-full w-full scale-105 transform object-cover" />
            <div className="absolute inset-0 bg-black/[0.01] backdrop-blur-md" />
          </>
        ) : (
          <div className="h-full w-full bg-gradient-to-br from-blue-50 to-indigo-100" />
        )}
      </div>

      <div className="relative z-10 w-full max-w-md rounded-xl border border-white/20 bg-white/95 p-8 shadow-xl backdrop-blur-sm">
        {!configurado ? (
          <p className="text-center text-amber-700">
            Falta configurar la conexión con Supabase: copia <code>web/.env.example</code> como <code>web/.env</code> y coloca la URL y la llave.
          </p>
        ) : buscando ? (
          <p className="py-10 text-center text-gray-500">Cargando…</p>
        ) : !negocio ? (
          <div className="space-y-4 text-center">
            <img src="./icono.svg" alt="" className="mx-auto h-20 w-20" />
            <h1 className="text-2xl font-bold text-gray-800">Sistema de Ventas</h1>
            <p className="text-gray-600">Abre el sistema desde el ícono o el enlace de tu negocio.</p>
            {error && <p className="rounded-lg bg-red-50 p-3 text-sm text-red-700">{error}</p>}
            <details className="text-left text-sm">
              <summary className="cursor-pointer text-gray-500">Tengo el código del negocio</summary>
              <form
                className="mt-2 flex gap-2"
                onSubmit={(e) => {
                  e.preventDefault()
                  const c = codigoManual.trim().toLowerCase()
                  if (!c) return
                  localStorage.setItem('negocio_codigo', c)
                  setError('')
                  setCodigo(c)
                }}
              >
                <input className={input} value={codigoManual} onChange={(e) => setCodigoManual(e.target.value)} placeholder="código" />
                <button className="rounded-lg bg-blue-600 px-4 font-semibold text-white hover:bg-blue-700">Ir</button>
              </form>
            </details>
            <a href="#/plataforma" className="block text-xs text-gray-400 hover:text-gray-600">Administración de la plataforma</a>
          </div>
        ) : (
          <>
            <div className="mb-6 flex justify-center">
              <div className="flex h-28 w-28 items-center justify-center">
                {negocio.logo_url ? (
                  <img src={negocio.logo_url} alt="" className="h-full w-full object-contain" />
                ) : (
                  <div className="flex h-24 w-24 items-center justify-center rounded-2xl bg-blue-600 text-4xl font-bold text-white">{negocio.nombre.slice(0, 1)}</div>
                )}
              </div>
            </div>
            <div className="mb-8 text-center">
              <h1 className="mb-2 text-3xl font-bold text-gray-800">{negocio.nombre}</h1>
              <p className="text-gray-600">Inicia sesión para continuar</p>
            </div>
            <form onSubmit={entrar} className="space-y-6">
              <div>
                <label className="mb-2 block text-sm font-medium text-gray-700">Usuario</label>
                <input className={input} value={usuario} onChange={(e) => setUsuario(e.target.value)} placeholder="Ingresa tu usuario" autoFocus autoComplete="username" autoCapitalize="none" required />
              </div>
              <div>
                <label className="mb-2 block text-sm font-medium text-gray-700">Contraseña</label>
                <input className={input} type="password" value={clave} onChange={(e) => setClave(e.target.value)} placeholder="Ingresa tu contraseña" autoComplete="current-password" required />
              </div>
              {aviso && !error && <div className="rounded-lg border border-amber-200 bg-amber-50 p-3 text-sm text-amber-800" data-aviso-entrada>{aviso}</div>}
              {error && <div className="rounded-lg border border-red-200 bg-red-50 p-3 text-sm text-red-700">{error}</div>}
              <button
                type="submit"
                disabled={entrando}
                className="w-full rounded-lg bg-blue-600 py-3 font-semibold text-white shadow-md transition-all hover:bg-blue-700 hover:shadow-lg disabled:opacity-60"
              >
                {entrando ? 'Iniciando…' : 'Iniciar Sesión'}
              </button>
            </form>
            <div className="mt-6 text-center text-sm text-gray-600">
              ¿No tienes cuenta? <span className="text-blue-600">Contacta al administrador</span>
            </div>
            <div className="mt-4 flex justify-between text-xs text-gray-400">
              {puedeInstalar() ? (
                <button type="button" className="hover:text-gray-600" onClick={instalar}>📲 Instalar ícono en este equipo</button>
              ) : (
                <span />
              )}
              <button
                type="button"
                className="hover:text-gray-600"
                onClick={() => {
                  olvidarNegocio()
                  window.location.href = window.location.pathname
                }}
              >
                ¿No es tu negocio?
              </button>
            </div>
          </>
        )}
      </div>
    </div>
  )
}
