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

  useEffect(() => {
    supabase.auth.getSession().then(({ data }) => setAuthSesion(data.session))
    const { data } = supabase.auth.onAuthStateChange((_e, s) => setAuthSesion(s))
    return () => data.subscription.unsubscribe()
  }, [])

  const cargar = useCallback(async () => {
    if (!authSesion) {
      setDatos(null)
      setEsSuper(false)
      setListoPara('anon')
      return
    }
    try {
      const [d, sup] = await Promise.all([rpc('mi_sesion'), rpc('es_superadmin')])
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
    const negocio = datos?.negocio || null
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
      error,
      puede: (p) => permisos.has(p),
      modulo: (m) => Boolean(negocio?.modulos?.[m]),
      moneda: negocio?.moneda || 'Q',
      recargar: cargar,
      salir: async () => {
        await supabase.auth.signOut()
        setDatos(null)
      },
    }
  }, [authSesion, datos, esSuper, error, sucursalId, cargar, listoPara])

  return <Ctx.Provider value={valor}>{children}</Ctx.Provider>
}

export const useSesion = () => useContext(Ctx)
