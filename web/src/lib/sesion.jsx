import { createContext, useCallback, useContext, useEffect, useMemo, useState } from 'react'
import { supabase, rpc } from './supabase'
import { aplicarMarca } from './negocio'

const Ctx = createContext(null)

export function ProveedorSesion({ children }) {
  const [authSesion, setAuthSesion] = useState(undefined) // undefined = cargando
  const [datos, setDatos] = useState(null) // resultado de mi_sesion()
  const [esSuper, setEsSuper] = useState(false)
  const [error, setError] = useState('')
  const [sucursalId, setSucursalIdState] = useState(null)
  const [listoPara, setListoPara] = useState(null) // id de la sesión cuya información ya se cargó
  const [requiereMfa, setRequiereMfa] = useState(false) // cuenta con verificación en dos pasos aún sin el código

  useEffect(() => {
    supabase.auth.getSession().then(({ data }) => setAuthSesion(data.session))
    const { data } = supabase.auth.onAuthStateChange((_e, s) => setAuthSesion(s))
    // La base dijo que esta sesión ya no vale (alguien salió, cambió la contraseña o desactivó la cuenta): de vuelta a la entrada
    let cerrando = false
    const cerrada = async () => {
      if (cerrando) return
      cerrando = true
      const { data: d } = await supabase.auth.getSession()
      if (d.session?.user?.id) localStorage.removeItem(`sesion_guardada_${d.session.user.id}`)
      sessionStorage.setItem('aviso_entrada', 'Tu sesión se cerró: se salió desde otro equipo, se cambió la contraseña o se desactivó la cuenta. Entra de nuevo.')
      await supabase.auth.signOut({ scope: 'local' }).catch(() => {})
      cerrando = false
    }
    window.addEventListener('sesion-cerrada', cerrada)
    return () => { data.subscription.unsubscribe(); window.removeEventListener('sesion-cerrada', cerrada) }
  }, [])

  const cargar = useCallback(async () => {
    if (!authSesion) {
      setDatos(null)
      setEsSuper(false)
      setListoPara('anon')
      return
    }
    try {
      // Si la cuenta tiene verificación en dos pasos y esta sesión aún no puso el código, se pide primero
      // (si esta consulta falla, se sigue normal: la base de datos igual exige el código al superadmin)
      const aal = await supabase.auth.mfa
        .getAuthenticatorAssuranceLevel()
        .then((r) => r.data)
        .catch(() => null)
      if (aal?.nextLevel === 'aal2' && aal?.currentLevel !== 'aal2') {
        setRequiereMfa(true)
        setDatos(null)
        setEsSuper(false)
        return
      }
      setRequiereMfa(false)
      const clave = `sesion_guardada_${authSesion.user.id}`
      let d, sup
      try {
        ;[d, sup] = await Promise.all([rpc('mi_sesion'), rpc('es_superadmin')])
        // Copia local para poder abrir el sistema sin internet (solo en este equipo y para este usuario)
        if (d) localStorage.setItem(clave, JSON.stringify({ d, sup: Boolean(sup) }))
      } catch (e) {
        const guardada = e.sinConexion && JSON.parse(localStorage.getItem(clave) || 'null')
        if (!guardada) throw e
        ;({ d, sup } = guardada)
      }
      setEsSuper(Boolean(sup))
      setDatos(d)
      if (d?.negocio) aplicarMarca(d.negocio)
      if (d) {
        const guardada = localStorage.getItem(`sucursal_${d.usuario.id}`)
        const validas = d.sucursales.map((s) => s.id)
        setSucursalIdState(
          validas.includes(guardada) ? guardada : validas.includes(d.usuario.sucursal_id) ? d.usuario.sucursal_id : validas[0] || null,
        )
      }
      setError('')
    } catch (e) {
      setError(e.message)
    } finally {
      setListoPara(authSesion.user.id)
    }
  }, [authSesion?.user?.id])

  useEffect(() => {
    cargar()
  }, [cargar])

  const setSucursalId = (id) => {
    setSucursalIdState(id)
    if (datos) localStorage.setItem(`sucursal_${datos.usuario.id}`, id)
  }

  const valor = useMemo(() => {
    const permisos = new Set(datos?.permisos || [])
    // El negocio lleva los datos de sus sucursales para los encabezados de recibos,
    // cotizaciones, envíos y abonos (cada documento usa la de su sucursal).
    const negocio = datos?.negocio
      ? { ...datos.negocio, sucursales_datos: datos.sucursales_negocio || datos.sucursales || [], sucursal_actual: sucursalId }
      : null
    return {
      cargando: authSesion === undefined || listoPara !== (authSesion?.user?.id ?? 'anon'),
      autenticado: Boolean(authSesion),
      authSesion,
      usuario: datos?.usuario || null,
      negocio,
      sucursales: datos?.sucursales || [],
      sucursalId,
      sucursal: datos?.sucursales?.find((s) => s.id === sucursalId) || null,
      setSucursalId,
      esSuper,
      requiereMfa,
      error,
      puede: (p) => permisos.has(p),
      modulo: (m) => Boolean(negocio?.modulos?.[m]),
      moneda: negocio?.moneda || 'Q',
      recargar: cargar,
      salir: async () => {
        if (authSesion?.user?.id) localStorage.removeItem(`sesion_guardada_${authSesion.user.id}`)
        await supabase.auth.signOut().catch(() => supabase.auth.signOut({ scope: 'local' }))
        setDatos(null)
      },
    }
  }, [authSesion, datos, esSuper, error, sucursalId, cargar, listoPara, requiereMfa])

  return <Ctx.Provider value={valor}>{children}</Ctx.Provider>
}

export const useSesion = () => useContext(Ctx)
