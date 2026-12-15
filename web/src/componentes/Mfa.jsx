import { useEffect, useState } from 'react'
import { supabase } from '../lib/supabase'
import { useSesion } from '../lib/sesion'
import { Aviso, Boton, Campo, Input, Tarjeta } from './ui'

// Verificación en dos pasos (código de 6 dígitos de una app como Google Authenticator,
// Microsoft Authenticator o Authy). La base de datos exige este paso al superadmin que la activó.

const soloDigitos = (t) => t.replace(/\D/g, '').slice(0, 6)

// Pantalla que se muestra después de la contraseña cuando la cuenta tiene la verificación activa
export function VerificarMfa() {
  const s = useSesion()
  const [codigo, setCodigo] = useState('')
  const [error, setError] = useState('')
  const [enviando, setEnviando] = useState(false)

  const verificar = async (e) => {
    e.preventDefault()
    setEnviando(true)
    setError('')
    try {
      const { data, error: e1 } = await supabase.auth.mfa.listFactors()
      if (e1) throw e1
      const factor = data?.totp?.[0]
      if (!factor) throw new Error('No se encontró el factor de verificación de esta cuenta.')
      const { error: e2 } = await supabase.auth.mfa.challengeAndVerify({ factorId: factor.id, code: codigo })
      if (e2) throw e2
      await s.recargar()
    } catch (err) {
      setError(/invalid|expired/i.test(err.message) ? 'Código incorrecto o vencido. Escribe el código que muestra tu app en este momento.' : err.message)
      setCodigo('')
    } finally {
      setEnviando(false)
    }
  }

  return (
    <div className="flex min-h-screen items-center justify-center bg-gradient-to-br from-blue-50 to-indigo-100 p-4">
      <form onSubmit={verificar} className="w-full max-w-sm space-y-4 rounded-2xl bg-white p-8 shadow-xl">
        <div className="text-center">
          <div className="text-4xl">🔐</div>
          <h1 className="mt-2 text-xl font-bold text-gray-800">Verificación en dos pasos</h1>
          <p className="mt-1 text-sm text-gray-500">Escribe el código de 6 dígitos de tu app de autenticación.</p>
        </div>
        <Input
          autoFocus
          inputMode="numeric"
          autoComplete="one-time-code"
          value={codigo}
          onChange={(e) => setCodigo(soloDigitos(e.target.value))}
          className="text-center text-2xl tracking-[0.5em]"
          placeholder="000000"
        />
        <Aviso>{error}</Aviso>
        <Boton type="submit" className="w-full" disabled={enviando || codigo.length !== 6}>{enviando ? 'Verificando…' : 'Verificar'}</Boton>
        <button type="button" onClick={s.salir} className="w-full text-sm text-gray-500 hover:text-gray-700">Cancelar y salir</button>
      </form>
    </div>
  )
}

// Tarjeta para activar o desactivar la verificación (panel de Plataforma)
export function SeguridadCuenta() {
  const [factores, setFactores] = useState(null)
  const [alta, setAlta] = useState(null) // { id, qr, secreto }
  const [codigo, setCodigo] = useState('')
  const [msg, setMsg] = useState({})
  const [trabajando, setTrabajando] = useState(false)

  const cargar = async () => {
    const { data } = await supabase.auth.mfa.listFactors()
    setFactores(data?.totp || [])
  }
  useEffect(() => {
    cargar()
  }, [])

  const empezar = async () => {
    setMsg({})
    setTrabajando(true)
    try {
      // Quita intentos anteriores que no se terminaron de verificar
      const { data: todos } = await supabase.auth.mfa.listFactors()
      for (const f of (todos?.all || []).filter((x) => x.status !== 'verified')) await supabase.auth.mfa.unenroll({ factorId: f.id })
      const { data, error } = await supabase.auth.mfa.enroll({ factorType: 'totp', friendlyName: `Plataforma ${new Date().toISOString().slice(0, 10)}` })
      if (error) throw error
      setAlta({ id: data.id, qr: data.totp.qr_code, secreto: data.totp.secret })
    } catch (e) {
      setMsg({ error: e.message })
    } finally {
      setTrabajando(false)
    }
  }

  const confirmar = async () => {
    setTrabajando(true)
    setMsg({})
    const { error } = await supabase.auth.mfa.challengeAndVerify({ factorId: alta.id, code: codigo })
    setTrabajando(false)
    if (error) return setMsg({ error: 'Código incorrecto. Revisa que la hora del teléfono sea la correcta y escribe el código actual.' })
    setAlta(null)
    setCodigo('')
    setMsg({ ok: '✔ Verificación en dos pasos activada. Desde ahora se pedirá el código al entrar.' })
    cargar()
  }

  const desactivar = async (f) => {
    if (!window.confirm('¿Desactivar la verificación en dos pasos? Tu cuenta quedará protegida solo con la contraseña.')) return
    const { error } = await supabase.auth.mfa.unenroll({ factorId: f.id })
    if (error) return setMsg({ error: error.message })
    setMsg({ ok: 'Verificación en dos pasos desactivada.' })
    cargar()
  }

  const activa = factores?.find((f) => f.status === 'verified')

  return (
    <Tarjeta titulo="🔐 Seguridad de tu cuenta">
      {factores === null ? (
        <p className="text-sm text-gray-500">Cargando…</p>
      ) : activa ? (
        <div className="flex flex-wrap items-center justify-between gap-3">
          <p className="text-sm text-green-700">✅ Verificación en dos pasos <b>activa</b>. Al entrar se pide el código de tu app.</p>
          <Boton variante="secundario" onClick={() => desactivar(activa)}>Desactivar</Boton>
        </div>
      ) : alta ? (
        <div className="grid gap-4 sm:grid-cols-[auto,1fr]">
          <img src={alta.qr} alt="Código QR para la app de autenticación" className="h-44 w-44 rounded-lg border bg-white p-2" />
          <div className="space-y-3 text-sm">
            <p>1. Abre tu app de autenticación (Google Authenticator, Microsoft Authenticator o Authy) y escanea el código QR.</p>
            <p className="text-gray-500">
              ¿No puedes escanear? Escribe esta clave en la app: <code className="break-all rounded bg-gray-100 px-1">{alta.secreto}</code>
            </p>
            <Campo etiqueta="2. Escribe el código de 6 dígitos que muestra la app">
              <Input inputMode="numeric" value={codigo} onChange={(e) => setCodigo(soloDigitos(e.target.value))} className="max-w-[10rem] text-center tracking-widest" />
            </Campo>
            <div className="flex gap-2">
              <Boton onClick={confirmar} disabled={trabajando || codigo.length !== 6}>Activar</Boton>
              <Boton variante="secundario" onClick={() => setAlta(null)}>Cancelar</Boton>
            </div>
          </div>
        </div>
      ) : (
        <div className="flex flex-wrap items-center justify-between gap-3">
          <p className="text-sm text-gray-600">
            ⚠️ Tu cuenta de superadmin está protegida solo con contraseña. Activa la verificación en dos pasos: aunque alguien obtenga tu contraseña, sin tu
            teléfono no podrá entrar.
          </p>
          <Boton onClick={empezar} disabled={trabajando}>Activar verificación en dos pasos</Boton>
        </div>
      )}
      <div className="mt-3">
        <Aviso>{msg.error}</Aviso>
        <Aviso tipo="ok">{msg.ok}</Aviso>
      </div>
    </Tarjeta>
  )
}
